import Foundation

/// Drives one machine from nothing to "ready". Every stage can be resumed after the app is closed.
public struct Deployer: Sendable {
    let api: DigitalOcean
    let update: @Sendable (Machine) async -> Void
    let log: @Sendable (String) async -> Void

    public init(api: DigitalOcean, update: @escaping @Sendable (Machine) async -> Void, log: @escaping @Sendable (String) async -> Void) {
        self.api = api; self.update = update; self.log = log
    }

    static func cloudConfig(_ k: SSHKey) -> String {
        let priv = k.file.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n")
        return """
        #cloud-config
        ssh_deletekeys: true
        ssh_genkeytypes: [ed25519]
        ssh_keys:
          ed25519_private: |
        \(priv)
          ed25519_public: \(k.publicLine)
        ssh_pwauth: false
        package_update: false
        package_upgrade: false

        """
    }

    public func run(_ start: Machine, reinstall: Bool = false) async -> Machine {
        var m = start
        do {
            try await stages(&m, reinstall: reinstall)
        } catch is CancellationError {
            return m
        } catch {
            m.phase = .failed
            m.message = error.localizedDescription
            await update(m)
        }
        return m
    }

    private func mark(_ m: inout Machine, _ phase: Phase, _ step: String, _ message: String) async {
        guard (m.phase, m.step, m.message) != (phase, step, message) else { return }
        m.phase = phase; m.step = step; m.message = message
        await update(m)
    }

    private func stages(_ m: inout Machine, reinstall: Bool) async throws {
        // 1. Droplet
        if m.dropletID == nil {
            await mark(&m, .creating, "droplet", L("Creating the server in DigitalOcean", "Создаю сервер в DigitalOcean"))
            let key = try await api.ensureKey(publicKey: try SSHKey.device().publicLine, name: "ParrotDeck")
            if m.hostKey != nil, let d = try await api.find(name: m.name) {
                m.dropletID = d.id // the previous attempt was cut off after DigitalOcean had accepted it
            } else {
                let hk = SSHKey(comment: "parrotdeck-host")
                m.hostKey = hk.publicLine.split(separator: " ").prefix(2).joined(separator: " ")
                await update(m)
                let d = try await api.create(name: m.name, region: m.region, size: m.size, keyID: key, userData: Self.cloudConfig(hk))
                m.dropletID = d.id // billed from now on: remember it before anything else can fail
            }
            await update(m)
        }
        if m.ip == nil {
            let until = Date().addingTimeInterval(600)
            while m.ip == nil {
                let d = try await api.droplet(m.dropletID!)
                if d.status == "active", let ip = d.publicIP { m.ip = ip; break }
                guard Date() < until else { throw DeckError(L("The server did not start within 10 minutes. Check it in the DigitalOcean control panel.", "Сервер не запустился за 10 минут. Проверьте его в панели DigitalOcean.")) }
                try await Task.sleep(for: .seconds(4))
            }
            await update(m)
        }
        if let d = m.customDomain, !d.isEmpty {
            if try await api.pointDomain(d, to: m.ip!) { await log(L("DNS: \(d) points to \(m.ip!)\n", "DNS: \(d) указывает на \(m.ip!)\n")) }
            else { await log(L("Create an A record \(d) → \(m.ip!): DigitalOcean does not host this zone\n", "Создайте A-запись \(d) → \(m.ip!): зона не обслуживается DigitalOcean\n")) }
        }

        // 2. SSH
        guard let ssh = SSH(m) else { throw DeckError(L("The server key is missing", "Нет ключа сервера")) }
        await mark(&m, .booting, "ssh", L("Waiting for the first boot and SSH", "Жду первую загрузку и SSH"))
        var last = ""
        let until = Date().addingTimeInterval(reinstall ? 60 : 420)
        while true {
            try Task.checkCancellation()
            let r = try await ssh.run("true", timeout: 45)
            if r.code == 0 { break }
            last = r.err
            guard Date() < until else { throw DeckError(L("SSH did not answer: \(last.trimmingCharacters(in: .whitespacesAndNewlines))", "SSH не ответил: \(last.trimmingCharacters(in: .whitespacesAndNewlines))")) }
            try await Task.sleep(for: .seconds(4))
        }

        // 3. Provisioning: a detached unit on the server, so closing the app does not stop it.
        let state = try await remoteState(ssh)
        let active = try await ssh.run("systemctl is-active parrotdeck-install.service").out.hasPrefix("activ")
        if !active && (reinstall || state == nil) {
            await log(L("Uploading the installer\n", "Загружаю установщик\n"))
            try await upload(ssh, m)
            _ = try await ssh.run("systemctl reset-failed parrotdeck-install.service 2>/dev/null; rm -f /var/lib/parrotdeck/status.json /var/lib/parrotdeck/ready")
            _ = try await ssh.check("systemd-run --quiet --collect --unit=parrotdeck-install /bin/bash -c 'exec /bin/bash /opt/parrotdeck/provision/provision.sh install >>/var/log/parrotdeck-install.log 2>&1'")
        }
        try await follow(ssh, &m)
    }

    private struct Remote: Decodable { let state: String; let step: String; let message: String }

    private func remoteState(_ ssh: SSH) async throws -> Remote? {
        let r = try await ssh.run("cat /var/lib/parrotdeck/status.json 2>/dev/null", timeout: 20)
        return try? JSONDecoder().decode(Remote.self, from: Data(r.out.utf8))
    }

    private func upload(_ ssh: SSH, _ m: Machine) async throws {
        let tar = try await tarball()
        let env = """
        DECK_HOST=\(m.hostCandidates)
        DECK_EDITION=\(m.edition.rawValue)
        DECK_TZ=\(m.timezone)
        DECK_ONION_CLIENT="\(try Self.onionName(m)) \(try OnionKey.load(for: m).publicBase32)"
        \(ProcessInfo.processInfo.environment["PARROTDECK_EXTRA_ENV"]?.replacingOccurrences(of: ";", with: "\n") ?? "")

        """
        _ = try await ssh.check("rm -rf /opt/parrotdeck/provision && mkdir -p /opt/parrotdeck/provision && tar xzf - --no-same-owner -C /opt/parrotdeck/provision", stdin: tar, timeout: 600)
        _ = try await ssh.check("cat > /opt/parrotdeck/provision/deck.env", stdin: Data(env.utf8))
    }

    /// The name of this device's invitation on the server: one per key.
    static func onionName(_ m: Machine) throws -> String { "deck-" + String(try OnionKey.load(for: m).publicBase32.lowercased().prefix(12)) }

    private func tarball() async throws -> Data {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: Paths.payload.path, isDirectory: &isDir)
        #if os(macOS)
        if isDir.boolValue { // the lab works from a folder
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            p.arguments = ["--no-mac-metadata", "--no-xattrs", "-czf", "-", "-C", Paths.payload.path, "."]
            p.standardOutput = o
            try p.run()
            return o.fileHandleForReading.readDataToEndOfFile()
        }
        #endif
        return try Data(contentsOf: Paths.payload)
    }

    /// The spare way in. A failure here is no reason to call the whole installation failed: the app tries again later.
    private func joinOnion(_ ssh: SSH, _ m: inout Machine) async {
        if let a = try? await MachineAdmin(m)?.joinOnion() { m.onion = a }
    }

    private func follow(_ ssh: SSH, _ m: inout Machine) async throws {
        var offset = 0
        var silentSince: Date?, idle = 0
        while true {
            try Task.checkCancellation()
            // One round trip: status line, log size, then the new part of the log.
            let r = try await ssh.run("""
            cat /var/lib/parrotdeck/status.json 2>/dev/null || echo '{}'; f=/var/log/parrotdeck-install.log; s=$(stat -c %s $f 2>/dev/null || echo 0); echo "$s $(systemctl is-active parrotdeck-install.service)"; [ "$s" -gt \(offset) ] && tail -c +\(offset + 1) $f | head -c $((s - \(offset) < 60000 ? s - \(offset) : 60000))
            """, timeout: 30)
            if r.out.isEmpty {
                silentSince = silentSince ?? Date()
                if Date().timeIntervalSince(silentSince!) > 600 { throw DeckError(L("The server has not answered over SSH for more than 10 minutes", "Сервер не отвечает по SSH больше 10 минут")) }
                try await Task.sleep(for: .seconds(5))
                continue
            }
            silentSince = nil
            let parts = r.out.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
            let info = parts.count > 1 ? parts[1].split(separator: " ") : []
            let size = Int(info.first ?? "0") ?? 0
            if size < offset { offset = 0 }
            if parts.count > 2, !parts[2].isEmpty {
                let chunk = String(parts[2])
                offset += min(size - offset, 60000)
                await log(chunk)
            }
            let status = try? JSONDecoder().decode(Remote.self, from: Data(parts[0].utf8))
            // The installer reports success or failure itself. If it is not running and has said neither, it was cut short.
            let running = info.count > 1 && info[1].hasPrefix("activ")
            idle = running || ["ready", "failed"].contains(status?.state) ? 0 : idle + 1
            if idle >= (status?.step == "reboot" ? 100 : 15) { throw DeckError(L("The installer on the server stopped without giving a reason. The end of the log is below, Continue setup starts it again.", "Установщик на сервере остановился, не сообщив причину. Конец журнала — ниже, «Продолжить установку» запустит его снова.")) }
            if let s = status {
                switch s.state {
                case "ready":
                    m.host = try await ssh.check("cat /var/lib/parrotdeck/gateway/host")
                    await joinOnion(ssh, &m)
                    await mark(&m, .ready, "ready", "")
                    return
                case "failed":
                    m.step = s.step
                    throw DeckError(serverText(s.message))
                default:
                    await mark(&m, .installing, s.step, s.message)
                }
            }
            try await Task.sleep(for: .seconds(4))
        }
    }
}

/// Things the app asks a finished machine for.
public struct MachineAdmin: Sendable {
    let ssh: SSH
    public init?(_ m: Machine) { guard let s = SSH(m) else { return nil }; ssh = s }

    public func enrollLink() async throws -> URL {
        let s = try await ssh.check("/opt/parrotdeck/bin/deck-enroll") + (Language.current == .en ? "" : "&lang=\(Language.current.rawValue)")
        guard let u = URL(string: s), u.scheme == "https" else { throw DeckError(L("The server did not issue a link: \(s)", "Сервер не выдал ссылку: \(s)")) }
        return u
    }
    /// Invites this device to the server's onion service and returns its address.
    public func joinOnion(name: String? = nil, key: String? = nil) async throws -> String {
        let n = try name ?? Deployer.onionName(ssh.machine), k = try key ?? OnionKey.load(for: ssh.machine).publicBase32
        let a = try await ssh.check("/opt/parrotdeck/bin/deck-onion add \(n) \(k)", timeout: 90)
        guard a.wholeMatch(of: #/[a-z2-7]{56}\.onion/#) != nil else { throw DeckError(L("The server did not return a Tor address", "Сервер не выдал адрес Tor")) }
        return a
    }

    /// Everything another device needs to use this machine: a link that ParrotDeck on it opens.
    /// It carries keys made for that device alone, so it is as secret as a password.
    public func pairingLink(for device: String) async throws -> (link: URL, invite: String) {
        let m = ssh.machine, k = SSHKey(comment: "ParrotDeck \(device)"), o = OnionKey(), tag = UUID().uuidString.lowercased()
        _ = try await ssh.check("install -d -m700 /root/.ssh && printf '%s\\n' \((k.publicLine.split(separator: " ").prefix(2).joined(separator: " ") + " parrotdeck-" + tag).shellQuoted) >> /root/.ssh/authorized_keys")
        let onion = try? await joinOnion(name: "deck-" + tag, key: o.publicBase32)
        let p = Pairing(n: m.name, i: m.ip ?? "", h: m.host ?? "", k: m.hostKey?.split(separator: " ").last.map(String.init) ?? "", o: onion, s: k.seed, t: onion == nil ? nil : o.base64)
        let d = try JSONEncoder().encode(p)
        return (URL(string: "parrotdeck://pair?d=\(d.base64URL)")!, tag)
    }

    public func revoke(_ invite: String) async throws {
        // Updating the setup copies root's keys to the desktop user, so the key is removed in both places.
        _ = try await ssh.check("for f in /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys; do [ ! -f $f ] || sed -i '/ parrotdeck-\(invite)$/d' $f || exit 1; done; /opt/parrotdeck/bin/deck-onion remove deck-\(invite)")
    }

    public func password() async throws -> String { try await ssh.check("cat /var/lib/parrotdeck/user-password") }
    public func toolsState() async throws -> String { try await ssh.check("cat /var/lib/parrotdeck/tools 2>/dev/null || echo none") }
    public func installTools() async throws { _ = try await ssh.check("systemctl start --no-block parrotdeck-tools.service") }
}

/// Short names keep the QR code readable.
public struct Pairing: Codable {
    let n: String, i: String, h: String, k: String, o: String?, s: Data, t: String?

    /// Reads a pairing link and stores its keys. Nothing is trusted beyond its shape: the keys either open the server or not.
    public static func accept(_ u: URL) throws -> Machine {
        guard u.scheme == "parrotdeck", u.host == "pair",
              let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value,
              let d = Data(base64URL: q), let p = try? JSONDecoder().decode(Pairing.self, from: d),
              p.i.wholeMatch(of: #/\d{1,3}(\.\d{1,3}){3}/#) != nil, p.h.wholeMatch(of: #/[a-z0-9.-]{1,253}/#) != nil,
              p.o.map({ $0.wholeMatch(of: #/[a-z2-7]{56}\.onion/#) != nil }) ?? true
        else { throw DeckError(L("This is not a ParrotDeck pairing code", "Это не код подключения ParrotDeck")) }
        var m = Machine(name: String(p.n.prefix(60)), region: "", size: "", priceMonthly: 0, priceHourly: 0, edition: .hyprland, customDomain: nil, timezone: TimeZone.current.identifier)
        m.ip = p.i; m.host = p.h; m.hostKey = "ssh-ed25519 " + p.k; m.onion = p.o; m.phase = .ready; m.step = "ready"; m.guest = true
        try SSHKey(seed: p.s, comment: "ParrotDeck").save(to: Paths.key(of: m))
        if let t = p.t { try OnionKey(base64: t).save(to: Paths.onionKey(of: m)) }
        return m
    }
}
