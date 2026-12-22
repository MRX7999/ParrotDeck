import CoreImage.CIFilterBuiltins
import DeckCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: installation

struct ProgressPane: View {
    @EnvironmentObject var model: AppModel
    let machine: Machine
    @State private var showLog = false

    private var steps: [(id: String, title: String)] { Machine.steps }
    private var current: Int { steps.firstIndex { $0.id == machine.step } ?? 0 }
    private var failed: Bool { machine.phase == .failed }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 14) {
                    Spacer(minLength: 60)
                    Text(machine.name).font(.headline).opacity(0.75)
                    Text(failed ? L("Setup stopped", "Установка остановилась") : steps[current].title).font(.system(size: 34, weight: .bold)).contentTransition(.opacity)
                    HStack(spacing: 5) {
                        ForEach(steps.indices, id: \.self) { i in
                            Capsule().fill(i < current ? Color.white : i == current ? (failed ? .orange : .white.opacity(0.65)) : .white.opacity(0.2)).frame(height: 5)
                        }
                    }
                    HStack {
                        Text(L("Step \(current + 1) of \(steps.count)", "Шаг \(current + 1) из \(steps.count)")).monospacedDigit()
                        Spacer()
                        if !failed { Text(L("Usually 15–30 minutes", "Обычно 15–30 минут")) }
                    }
                    .font(.callout).opacity(0.8)
                }
                .foregroundStyle(.white)
                .padding(28)
                .frame(minHeight: 250)
                .background(Backdrop())
                .clipShape(.rect(cornerRadius: 28, style: .continuous))
                .animation(.smooth, value: current)

                if failed, !machine.message.isEmpty {
                    Label { Text(machine.message).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 20, style: .continuous))
                } else {
                    Text(L("You can close the app: setup runs on the server and continues without it.", "Приложение можно закрыть: установка идёт на сервере и продолжится без него.")).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    if failed { Button(L("Continue setup", "Продолжить установку")) { model.retry(machine) }.mainButton().disabled(model.isBusy(machine.id)) }
                    Button(showLog ? L("Hide log", "Скрыть журнал") : L("Show log", "Показать журнал")) { withAnimation(.smooth) { showLog.toggle() } }.sideButton()
                    if let ip = machine.ip { Text(ip).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled) }
                    Spacer()
                    DeleteButton(machine: machine)
                }
                if showLog { LogView(text: model.logs[machine.id] ?? "").frame(height: 300) }
            }
            .padding(24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: failed, initial: true) { _, f in if f { showLog = true } }
    }
}

struct LogView: View {
    let text: String
    var body: some View {
        ScrollViewReader { p in
            ScrollView {
                Text(text.isEmpty ? L("The log appears when the server answers.", "Журнал появится, когда сервер ответит.") : text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                Color.clear.frame(height: 1).id("end")
            }
            .background(Color.logBackground, in: .rect(cornerRadius: 20, style: .continuous))
            .onChange(of: text, initial: true) { p.scrollTo("end", anchor: .bottom) }
        }
    }
}

struct DeleteButton: View {
    @EnvironmentObject var model: AppModel
    let machine: Machine
    @State private var asking = false
    @State private var busy = false
    private var guest: Bool { machine.guest == true }
    var body: some View {
        Button(guest ? L("Remove from this device", "Убрать с этого устройства") : L("Delete server", "Удалить сервер"), role: .destructive) { asking = true }
            .foregroundStyle(.red)
            .sideButton()
            .disabled(busy)
            .confirmationDialog(guest ? L("Remove \(machine.name)?", "Убрать \(machine.name)?") : L("Delete \(machine.name)?", "Удалить \(machine.name)?"), isPresented: $asking, titleVisibility: .visible) {
                Button(guest ? L("Remove", "Убрать") : L("Delete permanently", "Удалить навсегда"), role: .destructive) { busy = true; Task { await model.delete(machine); busy = false } }
            } message: {
                Text(guest ? L("The server keeps running. To bring it back here you will need a new code.", "Сервер продолжит работать. Чтобы вернуть его сюда, понадобится новый код.") : L("The server and every file on it are deleted and cannot be recovered. Billing for it stops.", "Сервер и все файлы на нём исчезнут без возможности восстановления. Списания за него прекратятся."))
            }
    }
}

// MARK: a finished machine

struct ReadyView: View {
    @EnvironmentObject var model: AppModel
    let machine: Machine
    let open: () -> Void
    @State private var password: String?
    @State private var busy = false
    @State private var pairing = false
    @State private var folder = false
    @State private var preview: PlatformImage?

    private var power: String? { model.power[machine.id] }
    private var off: Bool { ["off", "stopping", "starting"].contains(power) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                hero
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 16, alignment: .top)], spacing: 16) {
                    folders
                    access
                    if machine.guest != true { server }
                    tools
                }
                HStack {
                    if machine.guest != true {
                        Button(L("Update setup", "Обновить установку")) { model.retryReady(machine) }.sideButton().disabled(off)
                            .help(L("Reinstalls the gateway and settings from this version of the app. Files on the server are kept, the session restarts.", "Заново раскладывает шлюз и настройки из этой версии приложения. Файлы на сервере сохраняются, сеанс перезапустится."))
                    }
                    Spacer()
                    DeleteButton(machine: machine)
                }
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .onAppear { preview = Preview.load(machine.id) }
        .onReceive(NotificationCenter.default.publisher(for: Preview.changed).receive(on: RunLoop.main)) { _ in preview = Preview.load(machine.id) }
        .task {
            while !Task.isCancelled {
                await model.refresh(machine)
                try? await Task.sleep(for: .seconds(20))
            }
        }
        .sheet(isPresented: $pairing) { PairView(machine: machine).environmentObject(model).tint(.deck) }
        .fileImporter(isPresented: $folder, allowedContentTypes: [.folder]) { r in if case .success(let u) = r { model.share(u, with: machine) } }
    }

    private var hero: some View {
        ZStack(alignment: .bottom) {
            Button(action: open) {
                Color.clear
                    .overlay {
                        if let preview { Image(platform: preview).resizable().scaledToFill().transition(.opacity) } else { Backdrop() }
                    }
                    .overlay { LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: UnitPoint(x: 0.5, y: 0.3), endPoint: .bottom) }
                    .saturation(off ? 0.2 : 1)
                    .clipShape(.rect(cornerRadius: 28, style: .continuous))
                    .contentShape(.rect(cornerRadius: 28, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(off)
            .accessibilityLabel(L("Open desktop", "Открыть рабочий стол"))

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 8) { caption; Spacer(minLength: 0); buttons.padding(.bottom, 13) }
                VStack(alignment: .leading, spacing: 12) { caption; buttons }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
        }
        .frame(height: 370)
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(machine.name).font(.system(size: 28, weight: .bold)).lineLimit(1)
                Text(machine.host ?? "").font(.callout).opacity(0.8).textSelection(.enabled)
            }
            .foregroundStyle(.white)
            .padding(.leading, 8)
            route
        }
    }

    private var route: some View {
        let line = RouteLine(route: model.routes[machine.id], tor: model.tor, broken: off)
        return HStack(spacing: 12) {
            line.frame(maxWidth: 230)
            Text(off ? L("Server is off", "Сервер выключен") : line.text).font(.callout).contentTransition(.numericText())
        }
        .padding(.leading, 10).padding(.trailing, 18).padding(.vertical, 9)
        .glass(.capsule)
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if off, machine.guest != true {
                Button(power == "off" ? L("Turn on", "Включить") : L("Please wait", "Подождите")) { Task { await model.setPower(machine, on: true) } }.mainButton().disabled(power != "off")
            } else {
                if Platform.isMac { Button(L("Connect iPad", "Подключить iPad"), systemImage: "ipad") { pairing = true }.sideButton() }
                Button(L("Open", "Открыть"), systemImage: "play.fill", action: open).mainButton().keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private var folders: some View {
        Tile(L("Shared folders", "Общие папки"), icon: "folder.fill") {
            let list = machine.shares ?? []
            if list.isEmpty {
                Text(L("A folder from this device appears in Parrot under Shared while ParrotDeck is open.", "Папка с этого устройства появится в Parrot в каталоге Shared, пока открыт ParrotDeck.")).foregroundStyle(.secondary)
            }
            ForEach(list) { s in
                HStack(spacing: 9) {
                    ShareStatus(state: model.sharing ? model.shareStates[s.id] : nil)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).lineLimit(1).truncationMode(.middle)
                        if case .failed(let e) = model.shareStates[s.id] { Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        else if s.readOnly { Text(L("read only", "только чтение")).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Menu {
                        Toggle(L("Read only", "Только чтение"), isOn: Binding(get: { s.readOnly }, set: { var n = s; n.readOnly = $0; model.update(n, of: machine) }))
                        Button(L("Remove", "Убрать"), systemImage: "minus.circle", role: .destructive) { model.update(s, of: machine, remove: true) }
                    } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Settings for \(s.name)", "Настройки папки \(s.name)"))
                }
            }
            #if os(iOS)
            if !list.contains(where: { $0.bookmark.isEmpty }) {
                Button(L("ParrotDeck folder from Files", "Папка ParrotDeck из «Файлов»"), systemImage: "plus") {
                    var n = machine
                    n.shares = list + [Share(name: Shares.name("iPad", in: machine), bookmark: Data())]
                    model.store(n)
                }
                .buttonStyle(.plain).foregroundStyle(Color.deck)
            }
            #else
            Divider()
            Row(L("Parrot files in Finder", "Файлы Parrot в Finder"), note: model.disks[machine.id] == true ? "~/ParrotDeck/\(machine.name)" : nil) {
                if model.disks[machine.id] == false { Spin() }
                else { Button(model.disks[machine.id] == true ? L("Disconnect", "Отключить") : L("Mount disk", "Подключить диск")) { Task { await model.toggleDisk(machine) } }.sideButton().disabled(off) }
            }
            #endif
        } accessory: {
            if !(machine.shares ?? []).isEmpty {
                Toggle(L("Shared folders", "Общие папки"), isOn: Binding(get: { model.sharing }, set: { model.sharing = $0 })).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Button(L("Add folder", "Добавить папку"), systemImage: "plus") { folder = true }.labelStyle(.iconOnly).sideButton()
        }
    }

    private var access: some View {
        Tile(L("Access", "Доступ"), icon: "person.badge.key.fill") {
            Row(L("Another passkey", "Ещё один passkey")) { Button(L("Add", "Добавить")) { run { Platform.open(try await model.admin(machine).enrollLink()) } }.sideButton().disabled(off || busy) }
            Row(L("Parrot password", "Пароль parrot"), note: L("for sudo and the lock screen", "для sudo и экрана блокировки")) {
                if let password {
                    Text(password).font(.body.monospaced()).textSelection(.enabled)
                    Button(L("Hide", "Скрыть"), systemImage: "eye.slash") { self.password = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
                } else { Button(L("Show", "Показать")) { run { password = try await model.admin(machine).password() } }.sideButton().disabled(off || busy) }
            }
            #if os(macOS)
            Row(L("Terminal", "Терминал")) {
                Button(L("SSH command", "Команда SSH")) {
                    run {
                        let known = try SSH.knownHosts(machine)
                        Platform.copy("ssh -i '\(Paths.sshKey(of: machine).path)' -o IdentitiesOnly=yes -o 'UserKnownHostsFile=\"\(known.path)\"' parrot@\(machine.ip ?? "")")
                    }
                }
                .sideButton().help(L("Copy a command for Terminal", "Скопировать команду для Терминала"))
            }
            #endif
        }
    }

    private var tools: some View {
        Tile(L("Security tools", "Инструменты безопасности"), icon: "wrench.and.screwdriver.fill") {
            switch model.tools[machine.id] {
            case "ready": Text(L("The full Parrot toolset is installed.", "Полный набор Parrot установлен.")).foregroundStyle(.secondary)
            case "running": HStack { Spin(); Text(L("Installing in the background, you can already work", "Ставятся в фоне, работать уже можно")).foregroundStyle(.secondary) }
            case let t:
                Text(t == "failed" ? L("Installation did not finish.", "Установка не завершилась.") : L("The full Parrot toolset installs in the background and takes a lot of disk space.", "Полный набор Parrot ставится в фоне и занимает много места на диске.")).foregroundStyle(.secondary)
                Button(t == "failed" ? L("Try again", "Повторить") : L("Install", "Установить")) { run { try await model.admin(machine).installTools(); model.tools[machine.id] = "running" } }.sideButton().disabled(off || busy)
            }
        }
    }

    private var server: some View {
        Tile(L("Server", "Сервер"), icon: "server.rack") {
            Row(machine.priceMonthly.usd + L(" per month", " в месяц"), note: "\(machine.region), \(machine.size)") {
                switch power {
                case "off": Button(L("Turn on", "Включить")) { Task { await model.setPower(machine, on: true) } }.sideButton()
                case "starting", "stopping": Spin()
                default: Button(L("Turn off", "Выключить")) { Task { await model.setPower(machine, on: false) } }.sideButton()
                }
            }
            Text(L("DigitalOcean also charges for a server that is off. Only deleting it stops billing.", "DigitalOcean берёт деньги и за выключенный сервер. Списания прекращает только удаление.")).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task { await model.perform(work); busy = false }
    }
}

private struct ShareStatus: View {
    let state: Shares.State?
    var body: some View {
        Group {
            switch state {
            case .mounted: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .connecting: ProgressView().controlSize(.mini)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case nil: Image(systemName: "pause.circle").foregroundStyle(.secondary)
            }
        }
        .frame(width: 18)
    }
}

extension AppModel {
    func retryReady(_ m: Machine) {
        var n = m
        n.step = "services"
        retry(n)
    }
}

// MARK: another device

struct PairView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let machine: Machine
    @State private var app = true
    @State private var link: URL?
    @State private var invite: String?
    @State private var enroll: URL?
    @State private var error: String?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L("Desktop on iPad", "Рабочий стол на iPad")).font(.title2.weight(.bold))
            Picker("", selection: $app) {
                Text(L("ParrotDeck app", "Приложение ParrotDeck")).tag(true)
                Text(L("Just Safari", "Просто Safari")).tag(false)
            }
            .pickerStyle(.segmented).labelsHidden()
            HStack(alignment: .top, spacing: 24) {
                QRCode(url: app ? link : enroll).frame(width: 230, height: 230)
                VStack(alignment: .leading, spacing: 12) {
                    if app {
                        Text(L("Point the iPad camera at the code and open ParrotDeck.", "Наведите камеру iPad на код и откройте ParrotDeck."))
                        Text(L("The code gives full access to the server, including SSH and the Tor backup channel. Do not show it to anyone.", "Код открывает сервер полностью, вместе с SSH и запасным каналом Tor. Никому его не показывайте.")).foregroundStyle(.secondary)
                        Button(copied ? L("Copied", "Скопирован") : L("Copy code", "Скопировать код")) { if let link { Platform.copy(link.absoluteString, secret: true); copied = true } }.sideButton().disabled(link == nil)
                        if let invite {
                            Button(L("Revoke this code", "Отменить этот код"), role: .destructive) {
                                Task { await model.perform { try await model.admin(machine).revoke(invite) }; dismiss() }
                            }
                            .buttonStyle(.plain).foregroundStyle(.red)
                        }
                    } else {
                        Text(L("Open the link in Safari and create a passkey. It works once and expires in 15 minutes.", "Откройте ссылку в Safari и создайте passkey. Она одноразовая и живёт 15 минут."))
                        Text(L("Share → Add to Home Screen, and the desktop opens like an app.", "«Поделиться» → «На экран „Домой“», и рабочий стол откроется как приложение."))
                        Text(L("Works over the direct connection only.", "Работает только по прямому соединению.")).foregroundStyle(.secondary)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack { Spacer(); Button(L("Done", "Готово")) { dismiss() }.keyboardShortcut(.defaultAction).mainButton() }
        }
        .padding(26)
        .sheetSize(600)
        .task(id: app) {
            do {
                if app, link == nil { (link, invite) = try await model.admin(machine).pairingLink(for: "iPad") }
                if !app, enroll == nil { enroll = try await model.admin(machine).enrollLink() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct QRCode: View {
    let url: URL?
    var body: some View {
        if let url, let img = Self.image(url.absoluteString) {
            Image(platform: img).interpolation(.none).resizable().padding(12).background(.white, in: .rect(cornerRadius: 22, style: .continuous))
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 22, style: .continuous))
        }
    }
    static func image(_ s: String) -> PlatformImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = s.count > 300 ? "L" : "M"
        guard let o = f.outputImage, let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return Platform.image(c)
    }
}
