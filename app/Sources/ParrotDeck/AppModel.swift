import DeckCore
import DeckTor
import SwiftUI
import WebKit

@MainActor
final class AppModel: ObservableObject {
    @Published var machines: [Machine] = MachineStore.load()
    @Published var hasToken = Keychain.token() != nil
    @Published var regions: [Region] = []
    @Published var sizes: [Size] = []
    @Published var catalogError: String?
    @Published var logs: [UUID: String] = [:]
    @Published var power: [UUID: String] = [:]
    @Published var tools: [UUID: String] = [:]
    @Published var alert: String?

    @Published var tor = Tor.State.off
    @Published var routes: [UUID: Router.Route] = [:]
    @Published var shareStates: [UUID: Shares.State] = [:]
    @Published var disks: [UUID: Bool] = [:] // true when mounted, false while mounting
    @Published var invitation: URL? // a pairing link waiting for the user's consent
    @Published var resumed = 0
    var slept = false

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var joining: Set<UUID> = []

    init() {
        #if DEBUG
        if let d = ProcessInfo.processInfo.environment["PARROTDECK_DEMO"] { demo(d); return }
        #endif
        Task {
            for await s in await Tor.shared.states() { tor = s }
        }
        Task {
            await Shares.shared.observe { id, s in Task { @MainActor [weak self] in self?.shareStates[id] = s } }
            await Router.shared.setMachines(machines)
            for m in machines { syncShares(m) }
            #if os(macOS)
            await FinderDisk.shared.cleanUp()
            #endif
        }
        for m in machines where m.phase != .ready && m.phase != .failed {
            if m.dropletID == nil {
                // Never create a billed server just because the app was reopened.
                var f = m
                f.phase = .failed
                f.message = L("Setup was interrupted. Press Continue setup to go on.", "Создание прервалось. Нажмите «Продолжить установку».")
                store(f)
            } else {
                deploy(m)
            }
        }
    }

    func machine(_ id: UUID) -> Machine? { machines.first { $0.id == id } }
    func isBusy(_ id: UUID) -> Bool { tasks[id] != nil }
    func api() throws -> DigitalOcean {
        guard let t = Keychain.token() else { throw DeckError(L("There is no DigitalOcean token. Add it in Settings.", "Нет токена DigitalOcean. Добавьте его в настройках.")) }
        return DigitalOcean(token: t)
    }

    func store(_ m: Machine) {
        guard let i = machines.firstIndex(where: { $0.id == m.id }) else { return }
        let old = machines[i]
        machines[i] = m
        save()
        if (old.onion, old.host, old.phase) != (m.onion, m.host, m.phase) { let l = machines; Task { await Router.shared.setMachines(l) } }
        if (old.shares, old.phase) != (m.shares, m.phase) { syncShares(m) }
    }
    private func save() {
        do { try MachineStore.save(machines) } catch { alert = L("Could not save the server list: \(error.localizedDescription)", "Не удалось сохранить список серверов: \(error.localizedDescription)") }
    }

    // MARK: DigitalOcean account

    func saveToken(_ t: String) async throws {
        let c = try await DigitalOcean(token: t).catalog()
        try Keychain.setToken(t)
        (regions, sizes, catalogError, hasToken) = (c.regions, c.sizes, nil, true)
    }

    func forgetToken() {
        try? Keychain.setToken(nil)
        hasToken = false
        regions = []; sizes = []
    }

    func loadCatalog() async {
        do {
            let c = try await api().catalog()
            (regions, sizes, catalogError) = (c.regions, c.sizes, nil)
        } catch { catalogError = error.localizedDescription }
    }

    // MARK: deployment

    func add(_ m: Machine) {
        machines.append(m)
        save()
        deploy(m)
    }

    func deploy(_ m: Machine, reinstall: Bool = false) {
        guard tasks[m.id] == nil else { return }
        let api: DigitalOcean
        do { api = try self.api() } catch { alert = error.localizedDescription; return }
        logs[m.id] = ""
        let d = Deployer(api: api, update: { [weak self] m in await self?.store(m) }, log: { [weak self] s in await self?.append(m.id, s) })
        tasks[m.id] = Task { [weak self] in
            _ = await d.run(m, reinstall: reinstall)
            self?.tasks[m.id] = nil
        }
    }

    func retry(_ m: Machine) {
        var n = m
        // Keeps the finished steps: the server remembers them and continues from the failed one.
        let onServer = m.ip != nil && !["droplet", "ssh", ""].contains(m.step)
        n.message = ""
        n.phase = onServer ? .installing : .creating
        store(n)
        deploy(n, reinstall: onServer)
    }

    private func append(_ id: UUID, _ s: String) {
        logs[id] = String(((logs[id] ?? "") + s.replacingOccurrences(of: "\r", with: "\n")).suffix(120_000))
    }

    // MARK: a finished machine

    func admin(_ m: Machine) throws -> MachineAdmin {
        guard let a = MachineAdmin(m) else { throw DeckError(L("The server has no address or key", "У сервера нет адреса или ключа")) }
        return a
    }

    func refresh(_ m: Machine) async {
        if hasToken, m.guest != true, let id = m.dropletID, let d = try? await api().droplet(id) { power[m.id] = d.status }
        guard power[m.id] != "off" else { routes[m.id] = nil; return }
        if let t = try? await admin(m).toolsState() {
            tools[m.id] = t
            // The invitation to the onion service is taken while the server can still be reached the usual way.
            if m.onion == nil, joining.insert(m.id).inserted, let a = try? await admin(m).joinOnion(), var n = machine(m.id) { n.onion = a; store(n) }
        }
        routes[m.id] = try? await Router.shared.route(m)
    }

    func perform(_ work: () async throws -> Void) async {
        do { try await work() } catch { alert = error.localizedDescription }
    }

    func setPower(_ m: Machine, on: Bool) async {
        await perform {
            guard let id = m.dropletID else { return }
            try await api().action(id, on ? "power_on" : "shutdown")
            power[m.id] = on ? "starting" : "stopping"
            let want = on ? "active" : "off"
            for _ in 0..<30 {
                try await Task.sleep(for: .seconds(4))
                if try await api().droplet(id).status == want { power[m.id] = want; return }
            }
            await refresh(m)
        }
    }

    /// Deletes the server itself, or, for a server made on another device, only its entry here.
    func delete(_ m: Machine) async {
        tasks[m.id]?.cancel()
        await perform {
            if m.guest != true {
                // The droplet may exist even if its number never reached us.
                var id = m.dropletID
                if id == nil, m.hostKey != nil { id = try await api().find(name: m.name)?.id }
                if let id { try await api().delete(id) }
            }
            await Shares.shared.sync(m, on: false)
            #if os(macOS)
            await FinderDisk.shared.unmount(m.id)
            #endif
            machines.removeAll { $0.id == m.id }
            save()
            await Router.shared.setMachines(machines)
            Paths.forget(m)
            Preview.forget(m.id)
            // WebKit crashes here if nothing has started it yet, as when a server is deleted before its desktop was ever opened.
            _ = WKWebsiteDataStore.default()
            try? await WKWebsiteDataStore.remove(forIdentifier: m.id)
        }
    }

    // MARK: connection

    func setMode(_ m: Router.Mode) {
        Task {
            await Router.shared.set(m)
            routes = [:]
            resumed += 1
            for m in machines where m.phase == .ready { await refresh(m) }
        }
    }

    func woke() {
        Task {
            await Router.shared.woke()
            resumed += 1
        }
    }

    // MARK: folders and disk

    var sharing: Bool {
        get { UserDefaults.standard.object(forKey: "sharing") as? Bool ?? true }
        set { objectWillChange.send(); UserDefaults.standard.set(newValue, forKey: "sharing"); machines.forEach(syncShares) }
    }
    private func syncShares(_ m: Machine) { let on = sharing; Task { await Shares.shared.sync(m, on: on) } }

    func share(_ u: URL, with m: Machine) {
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        do {
            var n = machine(m.id) ?? m
            n.shares = (n.shares ?? []) + [Share(name: Shares.name(u.lastPathComponent, in: n), bookmark: try u.bookmarkData())]
            store(n)
        } catch { alert = L("The folder could not be added: \(error.localizedDescription)", "Папку не удалось добавить: \(error.localizedDescription)") }
    }

    func update(_ s: Share, of m: Machine, remove: Bool = false) {
        guard var n = machine(m.id), let i = n.shares?.firstIndex(where: { $0.id == s.id }) else { return }
        if remove { n.shares?.remove(at: i) } else { n.shares?[i] = s }
        store(n)
    }

    #if os(macOS)
    func toggleDisk(_ m: Machine) async {
        if disks[m.id] == true {
            await FinderDisk.shared.unmount(m.id)
            disks[m.id] = nil
            return
        }
        disks[m.id] = false
        await perform {
            defer { if disks[m.id] == false { disks[m.id] = nil } }
            let u = try await FinderDisk.shared.mount(m)
            disks[m.id] = true
            if Platform.board === NSPasteboard.general { NSWorkspace.shared.open(u) } // not from the lab
        }
    }
    #endif

    // MARK: pairing

    func accept(_ link: URL) {
        do {
            let m = try Pairing.accept(link)
            if let old = machines.first(where: { $0.ip == m.ip && $0.host == m.host }) {
                Paths.forget(m)
                throw DeckError(L("This server is already in the list: \(old.name)", "Этот сервер уже есть в списке: \(old.name)"))
            }
            machines.append(m)
            save()
            let l = machines
            Task { await Router.shared.setMachines(l) }
        } catch { alert = error.localizedDescription }
    }

    #if DEBUG
    /// Invented data for screenshots in the simulator.
    private func demo(_ what: String) {
        guard what != "empty" else { hasToken = false; machines = []; return }
        var a = Machine(name: "parrot-demo", region: "fra1", size: "s-4vcpu-8gb", priceMonthly: 48, priceHourly: 0.071, edition: .hyprland, customDomain: nil, timezone: "Europe/Moscow")
        a.ip = "203.0.113.7"; a.host = "203-0-113-7.sslip.io"; a.phase = .ready; a.onion = "demo"; a.hostKey = "x"
        a.shares = [Share(name: Platform.isMac ? L("Projects", "Проекты") : L("Documents", "Документы"), bookmark: Data())]
        var b = a
        b.id = UUID(); b.name = "parrot-new"; b.phase = .installing; b.step = "desktop"; b.shares = nil
        machines = what == "progress" ? [b, a] : [a, b]
        hasToken = true
        tor = .ready
        power[a.id] = "active"; tools[a.id] = "ready"; routes[a.id] = .tor(9050)
        if let s = a.shares?.first { shareStates[s.id] = .mounted }
        let plan = { (slug: String, cpu: Int, gb: Int, disk: Int, usd: Double) in
            #"{"slug":"\#(slug)","memory":\#(gb * 1024),"vcpus":\#(cpu),"disk":\#(disk),"transfer":4,"price_monthly":\#(usd),"price_hourly":\#(usd / 672),"regions":["fra1"],"available":true,"description":"Basic"}"#
        }
        let plans = [plan("a", 2, 4, 80, 24), plan("b", 4, 8, 160, 48), plan("c", 8, 16, 320, 96)].joined(separator: ",")
        sizes = (try? JSONDecoder().decode([Size].self, from: Data("[\(plans)]".utf8))) ?? []
        regions = (try? JSONDecoder().decode([Region].self, from: Data(#"[{"slug":"fra1","name":"Frankfurt 1","available":true}]"#.utf8))) ?? []
        if let f = ProcessInfo.processInfo.environment["PARROTDECK_DEMO_PREVIEW"], let d = FileManager.default.contents(atPath: f) { Preview.save(d, a.id) }
        logs[b.id] = "Setting up hyprland (0.55.0) ...\nSetting up waybar ...\n"
    }
    #endif
}
