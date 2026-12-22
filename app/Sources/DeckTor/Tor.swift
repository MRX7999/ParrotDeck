import CTor
import Darwin
@_exported import DeckText
import Foundation
import IPtProxy

public struct TorError: LocalizedError, Sendable {
    public let text: String
    init(_ t: String) { text = t }
    public var errorDescription: String? { text }
}

/// Tor inside the app: one client per process, reached through a SOCKS port on the loopback interface.
/// It starts only when the direct route fails or the user asks for it.
public actor Tor {
    public enum State: Equatable, Sendable {
        case off
        case starting(Int, String)
        case ready
        case failed(String)
    }

    /// One onion service this device is invited to.
    public struct Service: Hashable, Sendable {
        public let onion: String
        public let key: String // x25519 private key, base64
        public let host: String? // public name that must lead to the onion while Tor is in use
        public init(onion: String, key: String, host: String?) { self.onion = onion; self.key = key; self.host = host }
    }

    public static let shared = Tor()
    public private(set) var state = State.off { didSet { if state != oldValue { observers.values.forEach { $0.yield(state) } } } }
    public private(set) var socksPort = 0

    private var observers: [UUID: AsyncStream<State>.Continuation] = [:]
    private var control: Control?
    private var proxy: IPtProxyController?
    private var starting: Task<Int, Error>?
    private var services: Set<Service> = []
    private var applied: Set<Service> = []
    private var dir: URL!
    private var useBridges = true
    private static let transports = ["webtunnel", "obfs4", "snowflake"]

    public func states() -> AsyncStream<State> {
        AsyncStream { c in
            let id = UUID()
            observers[id] = c
            c.yield(state)
            c.onTermination = { _ in Task { await self.drop(id) } }
        }
    }
    private func drop(_ id: UUID) { observers[id] = nil }

    /// Returns the SOCKS port once Tor has built circuits. Safe to call repeatedly and from several places.
    public func start(directory: URL, bridges store: Bridges) async throws -> Int {
        if state == .ready, let control, (try? await control.send("GETINFO version")) != nil { return socksPort }
        if let starting { return try await starting.value }
        let t = Task { try await self.launch(directory, store) }
        starting = t
        defer { starting = nil }
        do { return try await t.value } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    // MARK: launch

    private func launch(_ directory: URL, _ store: Bridges) async throws -> Int {
        dir = directory
        useBridges = await store.enabled
        state = .starting(0, L("Starting Tor", "Запускаю Tor"))
        if control == nil { try boot() }
        if !useBridges {
            try await configure([])
            try await bootstrap(seconds: 90)
        } else {
            // What worked last time goes first, then from the least conspicuous to the most available.
            // Later stages keep the earlier bridges.
            var set: [String] = await store.custom
            var last: Error = TorError(L("There are no bridges", "Нет ни одного моста"))
            var done = false
            let favourite = await store.worked
            for stage in Self.transports.sorted(by: { a, b in a == favourite && b != favourite }) {
                let more = await store.lines(stage)
                if more.isEmpty && !(stage == "webtunnel" && !set.isEmpty) { continue }
                set += more.filter { !set.contains($0) }
                try await configure(set)
                do { try await bootstrap(seconds: stage == "snowflake" ? 120 : 25); done = true; await store.remember(stage); break } catch { last = error }
            }
            if !done { throw last }
        }
        try await apply()
        state = .ready
        let port = socksPort
        Task { await store.refresh(socks: port) } // keep fresh bridges for the next time
        return port
    }

    private func boot() throws {
        let data = dir.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // An older process of this app may still hold the lock file after a crash; tor itself detects live ones.
        socksPort = try freePort()
        let rc = """
        DataDirectory \(quoted(data.path))
        SocksPort 127.0.0.1:\(socksPort)
        ClientOnly 1
        NoExec 1
        DisableNetwork 1
        AvoidDiskWrites 1
        ReducedConnectionPadding 1
        Log notice file \(dir.appendingPathComponent("tor.log").path)

        """
        let file = dir.appendingPathComponent("torrc")
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("tor.log"))
        try rc.write(to: file, atomically: true, encoding: .utf8)

        let cfg = tor_main_configuration_new()
        let args = ["tor", "--quiet", "-f", file.path, "--defaults-torrc", "/dev/null"]
        var argv: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) } // tor keeps the pointers for the life of the process
        let kept = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: argv.count + 1)
        argv.append(nil)
        kept.initialize(from: argv, count: argv.count)
        guard tor_main_configuration_set_command_line(cfg, Int32(args.count), kept) == 0 else { throw TorError(L("Tor rejected its settings", "Tor не принял настройки")) }
        let fd = tor_main_configuration_setup_control_socket(cfg)
        guard fd >= 0 else { throw TorError(L("Tor did not open its control channel", "Tor не открыл управляющий канал")) }
        let c = Control(fd)
        control = c
        let box = Unchecked(cfg)
        let th = Thread {
            let code = tor_run_main(box.value)
            c.close()
            Task { await Tor.shared.died(code) }
        }
        th.stackSize = 8 << 20
        th.name = "tor"
        th.start()
    }

    private func died(_ code: Int32) {
        control = nil
        state = .failed(L("Tor stopped (code \(code)). Restart the app.", "Tor остановился (код \(code)). Перезапустите приложение."))
    }

    private func configure(_ bridges: [String]) async throws {
        guard let control else { throw TorError(L("Tor is not running", "Tor не запущен")) }
        try await control.send("SETCONF DisableNetwork=1")
        if bridges.isEmpty {
            try await control.send("RESETCONF UseBridges Bridge ClientTransportPlugin")
        } else {
            var plugins: [String] = []
            for t in Self.transports where bridges.contains(where: { $0.hasPrefix(t + " ") }) {
                plugins.append("ClientTransportPlugin=\(quoted("\(t) socks5 127.0.0.1:\(try transport(t))"))")
            }
            try await control.send("RESETCONF UseBridges Bridge ClientTransportPlugin")
            try await control.send("SETCONF " + (plugins + bridges.map { "Bridge=\(quoted($0))" } + ["UseBridges=1"]).joined(separator: " "))
        }
        try await control.send("SETCONF DisableNetwork=0")
    }

    private func transport(_ name: String) throws -> Int {
        if proxy == nil {
            let d = dir.appendingPathComponent("pt")
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            proxy = IPtProxyController(d.path, enableLogging: false, unsafeLogging: false, logLevel: "ERROR", transportEvents: nil)
        }
        guard let proxy else { throw TorError(L("Tor bridges did not start", "Не запустились мосты Tor")) }
        if proxy.port(name) == 0 { try proxy.start(name, proxy: nil) }
        let p = proxy.port(name)
        guard p > 0 else { throw TorError(L("The \(name) bridge did not start", "Мост \(name) не запустился")) }
        return p
    }

    /// Fails when nothing has moved for `seconds`; slow but steady progress is allowed to finish.
    private func bootstrap(seconds: Double) async throws {
        guard let control else { throw TorError(L("Tor is not running", "Tor не запущен")) }
        var best = -1, since = Date()
        while true {
            try Task.checkCancellation()
            let s = try await control.send("GETINFO status/bootstrap-phase").joined()
            let p = s.firstMatch(of: #/PROGRESS=(\d+)/#).flatMap { Int($0.1) } ?? 0
            if p > best { best = p; since = Date(); state = .starting(p, L("Connecting to Tor", "Подключаюсь к Tor")) }
            if p >= 100 { return }
            if Date().timeIntervalSince(since) > seconds { throw TorError(L("Tor did not connect: the bridges do not answer (stopped at \(max(best, 0))%)", "Tor не подключился: мосты не отвечают (остановился на \(max(best, 0))%)")) }
            try await Task.sleep(for: .milliseconds(700))
        }
    }

    // MARK: onion services

    public func setServices(_ s: Set<Service>) async {
        guard s != services || s != applied else { return }
        services = s
        if control != nil, starting == nil { try? await apply() }
    }

    private func apply() async throws {
        guard let control else { return }
        // The browser keeps asking for the usual name, so the certificate, cookies and address stay the same.
        let maps = services.compactMap { s in s.host.map { "MapAddress=\(quoted("\($0) \(s.onion)"))" } }.sorted()
        try await control.send(maps.isEmpty ? "RESETCONF MapAddress" : "SETCONF " + maps.joined(separator: " "))
        applied = services
        // Any SETCONF makes tor forget these keys, so they always go last.
        for s in services { try await control.send("ONION_CLIENT_AUTH_ADD \(s.onion.replacingOccurrences(of: ".onion", with: "")) x25519:\(s.key)") }
    }

    // MARK: life cycle

    /// New bridges take effect at once if Tor is already running.
    public func reload(bridges store: Bridges) async {
        useBridges = await store.enabled
        await revive(bridges: store)
    }

    /// iPadOS freezes the app in the background and cuts its sockets, so connections are rebuilt on return.
    public func revive(bridges store: Bridges) async {
        guard state == .ready, let control else { return }
        state = .starting(0, L("Restoring Tor", "Восстанавливаю Tor"))
        if let proxy { for t in Self.transports where proxy.port(t) != 0 { proxy.stop(t) } }
        do {
            var set: [String] = []
            if useBridges {
                set = await store.custom
                for t in Self.transports { set += await store.lines(t) }
            }
            try await configure(set)
            _ = try await control.send("SIGNAL NEWNYM")
            try await bootstrap(seconds: 60)
            try await apply()
            state = .ready
        } catch { state = .failed(error.localizedDescription) }
    }

    private func freePort() throws -> Int {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, n) == 0 && getsockname(s, $0, &n) == 0 } }
        guard s >= 0, ok else { throw TorError(L("No free port for Tor", "Нет свободного порта для Tor")) }
        return Int(UInt16(bigEndian: a.sin_port))
    }
}

struct Unchecked<T>: @unchecked Sendable { let value: T; init(_ v: T) { value = v } }

private func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

/// Tor's control protocol over the private socket pair. One command at a time, replies in order.
private final class Control: @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "tor-control")
    private var buffer = Data()
    private var open = true
    init(_ fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var t = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
    }

    @discardableResult
    func send(_ command: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try self.exchange(command) }) }
        }
    }

    private func exchange(_ command: String) throws -> [String] {
        guard open else { throw TorError(L("Tor is stopped", "Tor остановлен")) }
        let out = Array((command + "\r\n").utf8)
        var sent = 0
        while sent < out.count {
            let n = out.withUnsafeBytes { write(fd, $0.baseAddress! + sent, out.count - sent) }
            guard n > 0 else { open = false; throw TorError(L("Tor does not accept commands", "Tor не принимает команды")) }
            sent += n
        }
        var lines: [String] = []
        while true {
            let l = try line()
            guard l.count >= 4 else { continue }
            let kind = l[l.index(l.startIndex, offsetBy: 3)], text = String(l.dropFirst(4))
            if l.hasPrefix("6") { continue }
            if kind == "+" { while case let d = try line(), d != "." { lines.append(d) }; continue }
            guard l.hasPrefix("2") else {
                if kind == " " { throw TorError("Tor: \(text)") }
                continue
            }
            lines.append(text)
            if kind == " " { return lines }
        }
    }

    private func line() throws -> String {
        while true {
            if let i = buffer.firstIndex(of: 10) {
                let l = buffer[buffer.startIndex..<i]
                buffer.removeSubrange(buffer.startIndex...i)
                return String(decoding: l.last == 13 ? l.dropLast() : l, as: UTF8.self)
            }
            var b = [UInt8](repeating: 0, count: 8192)
            let n = read(fd, &b, b.count)
            guard n > 0 else { open = false; throw TorError(L("Tor does not answer", "Tor не отвечает")) }
            buffer.append(contentsOf: b[0..<n])
        }
    }
    func close() { shutdown(fd, SHUT_RDWR) }
}
