import Foundation
import Network

/// Bridges that hide Tor from the provider. The user's own lines come first, then WebTunnel bridges handed out by
/// the Tor Project for Russia, then obfs4, then Snowflake, which needs no addresses at all.
public actor Bridges {
    private struct Saved: Codable { var enabled = true; var custom: [String] = []; var fetched: [String: [String]] = [:]; var date = Date.distantPast; var worked: String? }
    private let file: URL
    private var saved: Saved
    private var fetching: Task<Bool, Never>?

    public init(file: URL) {
        self.file = file
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))) ?? Saved()
    }

    public var enabled: Bool { saved.enabled }
    var worked: String? { saved.worked }
    func remember(_ transport: String) { if saved.worked != transport { saved.worked = transport; try? save() } }
    public var custom: [String] { saved.custom }
    public var updated: Date? { saved.date == .distantPast ? nil : saved.date }

    /// Accepts lines as Tor Browser or the bridge bot print them. Returns the lines that were not understood.
    @discardableResult
    public func set(enabled: Bool, custom text: String) throws -> [String] {
        var good: [String] = [], bad: [String] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.lowercased().hasPrefix("bridge ") { l = String(l.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            if l.isEmpty { continue }
            Self.valid(l) ? good.append(l) : bad.append(l)
        }
        guard bad.isEmpty else { return bad }
        saved.enabled = enabled
        saved.custom = good
        try save()
        return []
    }

    static func valid(_ l: String) -> Bool {
        l.wholeMatch(of: #/(webtunnel|obfs4|snowflake) (\[[0-9a-fA-F:.]+\]|[0-9.]+):\d{1,5} [0-9A-Fa-f]{40}( [\w-]+=[^\s"\\]+)*/#) != nil
    }

    func lines(_ transport: String) async -> [String] {
        if transport == "snowflake" { return Self.snowflake }
        if saved.fetched[transport, default: []].isEmpty { await refresh(socks: nil) }
        return saved.fetched[transport] ?? []
    }

    /// Asks the Tor Project for bridges, directly or through Tor. Skipped while the saved ones are fresh.
    @discardableResult
    public func refresh(socks: Int?, force: Bool = false) async -> Bool {
        if !force, Date().timeIntervalSince(saved.date) < 12 * 3600 { return true }
        if let fetching { return await fetching.value }
        let t = Task { await self.fetch(socks) }
        fetching = t
        defer { fetching = nil }
        return await t.value
    }

    private func fetch(_ socks: Int?) async -> Bool {
        struct Answer: Decodable {
            struct Setting: Decodable { struct B: Decodable { let type: String; let bridge_strings: [String]? }; let bridges: B }
            let settings: [Setting]?
        }
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = socks == nil ? 12 : 60
        if let socks { c.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: .init(integerLiteral: UInt16(socks))))] }
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        var got: [String: [String]] = [:]
        for t in ["webtunnel", "obfs4"] {
            var r = URLRequest(url: URL(string: "https://bridges.torproject.org/moat/circumvention/settings")!)
            r.httpMethod = "POST"
            r.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Data(#"{"country":"ru","transports":["\#(t)"]}"#.utf8)
            guard let (d, _) = try? await session.data(for: r), let a = try? JSONDecoder().decode(Answer.self, from: d) else { continue }
            got[t] = a.settings?.filter { $0.bridges.type == t }.flatMap { $0.bridges.bridge_strings ?? [] }.filter(Self.valid)
        }
        // Working bridges are kept next to the new ones: a new one may turn out to be blocked.
        guard got.values.contains(where: { !$0.isEmpty }) else { return false }
        for (t, l) in got where !l.isEmpty { saved.fetched[t] = Array((l + (saved.fetched[t] ?? []).filter { !l.contains($0) }).prefix(6)) }
        saved.date = Date()
        try? save()
        return true
    }

    private func save() throws {
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Published by the Tor Project for Russia (circumvention settings, 22 December 2026).
    static let snowflake: [String] = {
        let ice = "ice=" + ["stun.antisip.com", "stun.epygi.com", "stun.uls.co.za", "stun.telnyx.com", "stun.hot-chilli.net", "stun.fitauto.ru", "stun.m-online.net"].map { "stun:\($0):3478" }.joined(separator: ",")
        let a = "2B280B23E1107BB62ABFC40DDCC8824814F80A72", b = "8838024498816A039FCBBAB14E6F40A0843051FA"
        let amp = "url=https://snowflake-broker.torproject.net/ ampcache=https://cdn.ampproject.org/ front=www.google.com"
        let cdn = "url=https://1098762253.rsc.cdn77.org fronts=wiki.gnome.org,img.icons8.com,cdn.kde.org"
        return [("192.0.2.5:80", a, amp), ("192.0.2.6:80", b, amp), ("192.0.2.3:80", a, cdn), ("192.0.2.4:80", b, cdn)]
            .map { "snowflake \($0) \($1) fingerprint=\($1) \($2) \(ice) utls-imitate=hellorandomizedalpn" }
    }()
}
