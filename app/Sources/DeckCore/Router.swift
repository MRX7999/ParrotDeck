import DeckTor
import Foundation
import Network

/// Decides how each machine is reached: directly, or through Tor when the direct way is blocked.
public actor Router {
    public enum Mode: String, CaseIterable, Sendable { case auto, direct, tor }
    public enum Route: Hashable, Sendable { case direct, tor(Int) } // the port of Tor's SOCKS proxy on this device

    public static let shared = Router()
    static let env = ProcessInfo.processInfo.environment
    static let sshPort = env["PARROTDECK_SSH_PORT"].flatMap(Int.init) ?? 22

    public private(set) var mode: Mode
    private var known: [UUID: Route] = [:]
    private var probing: [UUID: Task<Route, Error>] = [:]
    private var forwards: [String: Forward] = [:]
    private var services: [UUID: Tor.Service] = [:]
    private var apiThroughTor = false
    private let monitor = NWPathMonitor()
    private var network: String?
    public nonisolated let bridges: Bridges
    private let torDir = Paths.base.appendingPathComponent("tor")

    init() {
        mode = UserDefaults.standard.string(forKey: "routeMode").flatMap(Mode.init) ?? .auto
        try? FileManager.default.createDirectory(at: torDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        bridges = Bridges(file: torDir.appendingPathComponent("bridges.json"))
        monitor.pathUpdateHandler = { [weak self] p in
            let id = p.availableInterfaces.map(\.name).joined(separator: ",") + "\(p.gateways)\(p.status)"
            Task { await self?.moved(to: id) }
        }
        monitor.start(queue: .global())
    }

    public func set(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        UserDefaults.standard.set(m.rawValue, forKey: "routeMode")
        forget()
    }

    /// Another network may block other things, so everything is decided anew there.
    private func moved(to id: String) {
        defer { network = id }
        if let network, network != id { forget() }
    }
    public func forget() { known = [:]; apiThroughTor = false }
    public func current(_ id: UUID) -> Route? { known[id] }

    /// Onion services this device is invited to. Must be told before Tor is used and whenever the list changes.
    public func setMachines(_ l: [Machine]) async {
        services = [:]
        for m in l {
            guard let o = m.onion, let k = try? OnionKey.load(for: m) else { continue }
            services[m.id] = .init(onion: o, key: k.base64, host: m.host)
        }
        await Tor.shared.setServices(Set(services.values))
    }

    // MARK: choice

    public func route(_ m: Machine) async throws -> Route {
        switch mode {
        case .direct: return .direct
        case .tor: return try await tor(m)
        case .auto:
            if let r = known[m.id] { return r }
            if let p = probing[m.id] { return try await p.value }
            let t = Task { try await self.choose(m) }
            probing[m.id] = t
            defer { probing[m.id] = nil }
            let r = try await t.value
            known[m.id] = r
            return r
        }
    }

    private func choose(_ m: Machine) async throws -> Route {
        // While the machine is being installed there is no gateway to ask yet; SSH itself tells whether the way is open.
        guard m.phase == .ready, let u = m.baseURL else { return .direct }
        if await Self.passes(u) { return .direct }
        guard m.onion != nil else { return .direct }
        return try await tor(m)
    }

    /// A whole file is fetched, not just the first bytes: some filters let a connection start and choke it later.
    static func passes(_ base: URL) async -> Bool {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 12
        let s = LabTrust.session(c)
        defer { s.finishTasksAndInvalidate() }
        guard let (d, r) = try? await s.data(from: base.appendingPathComponent("rfb.js")) else { return false }
        return (r as? HTTPURLResponse)?.statusCode == 200 && d.count > 100_000
    }

    /// SSH failed on this route. In automatic mode the other one gets its chance next time.
    func failed(_ m: Machine, _ r: Route, stalled: Bool = false) {
        guard mode == .auto else { return }
        known[m.id] = nil
        guard r == .direct, m.phase != .ready || m.onion != nil else { return }
        directFailures[m.id, default: 0] += stalled ? 4 : 1 // three silent handshakes are enough
        // A server that is still booting refuses connections too, so a few failures in a row are needed.
        if m.phase != .ready, directFailures[m.id]! >= 12 {
            directFailures[m.id] = 0
            let id = m.id
            Task { if let s = try? await self.startTor() { self.remember(id, .tor(s)) } }
        }
    }
    private var directFailures: [UUID: Int] = [:]
    private func remember(_ id: UUID, _ r: Route) { known[id] = r }

    private func tor(_ m: Machine) async throws -> Route { .tor(try await startTor()) }

    public func startTor() async throws -> Int {
        await Tor.shared.setServices(Set(services.values))
        return try await Tor.shared.start(directory: torDir, bridges: bridges)
    }

    // MARK: use

    /// Where to connect for a TCP service of the machine. Through Tor it is a port on this device.
    func endpoint(_ m: Machine, _ directPort: Int, service: Int, _ r: Route) async throws -> (String, Int) {
        guard case .tor(let socks) = r else { return (m.ip ?? "", directPort) }
        // The onion service exists once the machine is ready; before that an ordinary Tor exit leads to the address.
        let target = m.onion.map { (m.host ?? $0, service) } ?? (m.ip ?? "", directPort)
        return ("127.0.0.1", try await forward(target.0, target.1, socks))
    }

    private func forward(_ host: String, _ port: Int, _ socks: Int) async throws -> Int {
        let k = "\(host):\(port):\(socks)"
        if let f = forwards[k], f.alive { return f.localPort }
        let f = try Forward(host: host, port: port, socks: socks)
        let p = try await f.start()
        forwards[k] = f
        return p
    }

    /// The address for an RDP client, or nil when it should connect directly.
    public func rdp(_ m: Machine, _ r: Route) async throws -> String? {
        guard case .tor = r else { return nil }
        let (h, p) = try await endpoint(m, 3389, service: 3389, r)
        return "\(h):\(p)"
    }

    /// Settings for HTTPS requests on this route.
    public nonisolated static func configure(_ c: URLSessionConfiguration, _ r: Route) {
        if case .tor(let p) = r { c.proxyConfigurations = [proxy(p)] }
    }
    public nonisolated static func proxy(_ port: Int) -> ProxyConfiguration {
        ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: .init(integerLiteral: UInt16(port))))
    }

    // MARK: DigitalOcean

    /// Reads may be repeated through Tor. Anything that changes the account is sent once, on the way that worked last:
    /// a lost answer to "create" must not turn into a second paid server.
    func api(_ r: URLRequest) async throws -> (Data, URLResponse) {
        if mode == .tor || apiThroughTor { return try await torSession(try await startTor()).data(for: r) }
        do { return try await URLSession.shared.data(for: r) } catch let e as URLError {
            guard mode == .auto, r.httpMethod == "GET", ![.cancelled, .notConnectedToInternet].contains(e.code), r.url?.scheme == "https" else { throw e }
            let out = try await torSession(try await startTor()).data(for: r)
            apiThroughTor = true
            return out
        }
    }
    private var session: (Int, URLSession)?
    private func torSession(_ p: Int) -> URLSession {
        if let session, session.0 == p { return session.1 }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 90
        c.proxyConfigurations = [Self.proxy(p)]
        let s = URLSession(configuration: c)
        session = (p, s)
        return s
    }

    /// iPadOS cuts the sockets of a sleeping app.
    public func woke() async {
        guard await Tor.shared.state != .off else { return await SSHPool.shared.dropAll() }
        for f in forwards.values { f.stop() }
        forwards = [:]
        session = nil
        await SSHPool.shared.dropAll()
        await Tor.shared.revive(bridges: bridges)
    }
}

/// Debug builds may accept the self-signed certificate of the local lab. Release builds always verify.
public enum LabTrust {
    #if DEBUG
    static let on = Router.env["PARROTDECK_LAB_AUTH"] != nil || Router.env["PARROTDECK_LAB_TRUST"] != nil
    public static func answer(_ c: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard on, let t = c.protectionSpace.serverTrust, ["localhost", "deck.test"].contains(c.protectionSpace.host) else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: t))
    }
    private final class Delegate: NSObject, URLSessionDelegate {
        func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) { answer(c) }
    }
    public static func session(_ c: URLSessionConfiguration) -> URLSession { on ? URLSession(configuration: c, delegate: Delegate(), delegateQueue: nil) : URLSession(configuration: c) }
    #else
    public static func session(_ c: URLSessionConfiguration) -> URLSession { URLSession(configuration: c) }
    #endif
}
