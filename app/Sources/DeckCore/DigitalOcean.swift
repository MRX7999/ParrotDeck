import Foundation

public struct Region: Decodable, Identifiable, Hashable, Sendable {
    public let slug: String, name: String
    public let available: Bool
    public var id: String { slug }
}

public struct Size: Decodable, Identifiable, Hashable, Sendable {
    public let slug: String
    public let memory: Int, vcpus: Int, disk: Int
    public let transfer: Double
    public let price_monthly: Double, price_hourly: Double
    public let regions: [String]
    public let available: Bool
    public let description: String?
    public var id: String { slug }
}

public struct Droplet: Decodable, Sendable {
    struct Networks: Decodable, Sendable {
        struct V4: Decodable, Sendable { let ip_address: String; let type: String }
        let v4: [V4]
    }
    public let id: Int
    public let name: String
    public let status: String
    let networks: Networks
    public var publicIP: String? { networks.v4.first { $0.type == "public" }?.ip_address }
}

public struct DigitalOcean: Sendable {
    let token: String
    static let root = URL(string: ProcessInfo.processInfo.environment["PARROTDECK_API"] ?? "https://api.digitalocean.com")!

    public init(token: String) { self.token = token }

    private struct APIError: Decodable { let message: String? }
    public struct NotFound: LocalizedError { public var errorDescription: String? { L("Not found in DigitalOcean", "Объект не найден в DigitalOcean") } }

    @discardableResult
    private func call(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> Data {
        var c = URLComponents(url: Self.root.appendingPathComponent("v2/" + path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await Router.shared.api(r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let text = (try? JSONDecoder().decode(APIError.self, from: data))?.message ?? ""
            switch code {
            case 401: throw DeckError(L("DigitalOcean rejected the token. Check that it has not been revoked.", "DigitalOcean не принял токен. Проверьте, что он не отозван."))
            case 403: throw DeckError(L("The token lacks permissions: \(text)", "Токену не хватает прав: \(text)"))
            case 404: throw NotFound()
            case 429: throw DeckError(L("DigitalOcean is limiting requests. Wait a minute.", "DigitalOcean ограничил частоту запросов. Подождите минуту."))
            default: throw DeckError(L("DigitalOcean answered \(code): \(text)", "DigitalOcean ответил \(code): \(text)"))
            }
        }
        return data
    }

    private func get<T: Decodable>(_ path: String, key: String, query: [String: String] = [:], as: T.Type) async throws -> T {
        let d = try await call("GET", path, query: query)
        return try JSONDecoder().decode([String: Lossy<T>].self, from: d)[key]?.value ?? { throw DeckError(L("Unexpected DigitalOcean response to /\(path)", "Неожиданный ответ DigitalOcean на /\(path)")) }()
    }
    /// Skips sibling keys (links, meta) that have a different shape.
    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from d: Decoder) throws { value = try? T(from: d) }
    }

    public func catalog() async throws -> (regions: [Region], sizes: [Size]) {
        async let r = get("regions", key: "regions", query: ["per_page": "200"], as: [Region].self)
        async let s = get("sizes", key: "sizes", query: ["per_page": "200"], as: [Size].self)
        let (regions, sizes) = try await (r, s)
        // Software rendering needs real cores; 2 vCPU / 4 GB is the floor, 25 GB of disk is too small for Parrot.
        let fit = sizes.filter { $0.available && $0.vcpus >= 2 && $0.memory >= 4096 && $0.disk >= 40 && $0.price_monthly <= 400 && !$0.slug.hasPrefix("gpu") }
            .sorted { ($0.price_monthly, $0.vcpus) < ($1.price_monthly, $1.vcpus) }
        return (regions.filter(\.available).sorted { $0.name < $1.name }, fit)
    }

    /// Finds or registers this Mac's SSH key and returns its ID.
    public func ensureKey(publicKey: String, name: String) async throws -> Int {
        struct Key: Decodable { let id: Int; let public_key: String }
        let body = publicKey.split(separator: " ").prefix(2).joined(separator: " ")
        let keys = try await get("account/keys", key: "ssh_keys", query: ["per_page": "200"], as: [Key].self)
        if let k = keys.first(where: { $0.public_key.hasPrefix(body) }) { return k.id }
        let d = try await call("POST", "account/keys", body: ["name": name, "public_key": publicKey])
        struct R: Decodable { let ssh_key: Key }
        return try JSONDecoder().decode(R.self, from: d).ssh_key.id
    }

    private struct DropletReply: Decodable { let droplet: Droplet }

    public func create(name: String, region: String, size: String, keyID: Int, userData: String) async throws -> Droplet {
        let d = try await call("POST", "droplets", body: [
            "name": name, "region": region, "size": size, "image": "debian-13-x64",
            "ssh_keys": [keyID], "user_data": userData,
        ])
        return try JSONDecoder().decode(DropletReply.self, from: d).droplet
    }

    public func droplet(_ id: Int) async throws -> Droplet {
        try JSONDecoder().decode(DropletReply.self, from: try await call("GET", "droplets/\(id)")).droplet
    }

    /// A droplet left behind by an interrupted creation. Names are unique per machine.
    public func find(name: String) async throws -> Droplet? {
        try await get("droplets", key: "droplets", query: ["name": name, "per_page": "200"], as: [Droplet].self).first { $0.name == name }
    }

    public func action(_ id: Int, _ type: String) async throws {
        try await call("POST", "droplets/\(id)/actions", body: ["type": type])
    }

    public func delete(_ id: Int) async throws {
        do { try await call("DELETE", "droplets/\(id)") } catch is NotFound {}
    }

    /// Creates or updates the A record when the domain's zone is hosted at DigitalOcean. Returns false otherwise.
    public func pointDomain(_ host: String, to ip: String) async throws -> Bool {
        struct Domain: Decodable { let name: String }
        struct Record: Decodable { let id: Int; let data: String }
        guard let domains = try? await get("domains", key: "domains", query: ["per_page": "200"], as: [Domain].self),
              let zone = domains.map(\.name).filter({ host == $0 || host.hasSuffix("." + $0) }).max(by: { $0.count < $1.count })
        else { return false }
        let label = host == zone ? "@" : String(host.dropLast(zone.count + 1))
        let have = try await get("domains/\(zone)/records", key: "domain_records", query: ["type": "A", "name": host], as: [Record].self)
        if have.contains(where: { $0.data == ip }) { return true }
        if let r = have.first {
            throw DeckError(L("\(host) already has an A record for \(r.data). Change it to \(ip) yourself or choose another name.", "У \(host) уже есть A-запись на \(r.data). Исправьте её на \(ip) сами или выберите другое имя."))
        }
        try await call("POST", "domains/\(zone)/records", body: ["type": "A", "name": label, "data": ip, "ttl": 300])
        return true
    }
}
