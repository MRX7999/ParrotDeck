@_exported import DeckText
import Foundation

public enum Edition: String, Codable, CaseIterable, Identifiable, Sendable {
    case hyprland, security
    public var id: String { rawValue }
}

public enum Phase: String, Codable, Sendable {
    case creating, booting, installing, ready, failed
}

/// A folder of this device that Parrot sees in ~/Shared.
public struct Share: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var bookmark: Data
    public var readOnly = false
    public init(name: String, bookmark: Data) { self.name = name; self.bookmark = bookmark }
}

/// One Parrot machine. Everything here is non-secret; keys live in separate files and the Keychain.
public struct Machine: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name: String
    public var region: String
    public var size: String
    public var priceMonthly: Double
    public var priceHourly: Double
    public var edition: Edition
    public var customDomain: String?
    public var timezone: String
    public var created = Date()

    public var dropletID: Int?
    public var ip: String?
    public var host: String?
    public var hostKey: String?
    public var onion: String?
    /// The machine was set up on another device; this one only connects to it.
    public var guest: Bool?
    public var shares: [Share]?
    public var phase: Phase = .creating
    public var step = ""
    public var message = ""

    public init(name: String, region: String, size: String, priceMonthly: Double, priceHourly: Double, edition: Edition, customDomain: String?, timezone: String) {
        self.name = name; self.region = region; self.size = size
        self.priceMonthly = priceMonthly; self.priceHourly = priceHourly
        self.edition = edition; self.customDomain = customDomain; self.timezone = timezone
    }

    /// Names the gateway may ask a certificate for, in order of preference.
    public var hostCandidates: String {
        if let d = customDomain, !d.isEmpty { return d }
        let dashed = (ip ?? "0.0.0.0").replacingOccurrences(of: ".", with: "-")
        return "\(dashed).sslip.io,\(dashed).nip.io"
    }

    /// Address of the gateway once the machine is ready. Through Tor the name is the same, but Tor leads it to the onion service.
    public var baseURL: URL? { url(tor: false) }
    public func url(tor: Bool) -> URL? {
        guard let host, !host.isEmpty else { return nil }
        let port = tor ? "" : ProcessInfo.processInfo.environment["PARROTDECK_HTTPS_PORT"].map { ":" + $0 } ?? ""
        return URL(string: "https://\(host)\(port)/")
    }

    public static var steps: [(id: String, title: String)] { [
        ("droplet", L("Creating the server", "Создание сервера")),
        ("ssh", L("First boot of Debian 13", "Первая загрузка Debian 13")),
        ("base", L("Preparing the system", "Подготовка системы")),
        ("repo", L("Parrot repositories", "Репозитории Parrot")),
        ("core", L("Converting to Parrot OS", "Переход на Parrot OS")),
        ("kernel", L("Parrot kernel", "Ядро Parrot")),
        ("desktop", L("Hyprland desktop", "Рабочий стол Hyprland")),
        ("rdp", L("RDP server", "Сервер RDP")),
        ("tor", L("Backup channel over Tor", "Запасной канал через Tor")),
        ("guest", L("Guest additions", "Гостевые дополнения")),
        ("user", L("User account", "Пользователь")),
        ("services", L("Passkey gateway and firewall", "Шлюз passkey и firewall")),
        ("reboot", L("Restarting", "Перезагрузка")),
        ("verify", L("Certificate and checks", "Сертификат и проверка")),
    ] }
}

public struct DeckError: LocalizedError, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

public enum Paths {
    public static let base: URL = {
        let root = ProcessInfo.processInfo.environment["PARROTDECK_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ParrotDeck")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }()
    public static var machines: URL { base.appendingPathComponent("machines.json") }
    public static var sshKey: URL { base.appendingPathComponent("id_ed25519") }
    static func key(of m: Machine) -> URL { base.appendingPathComponent("keys/\(m.id.uuidString)/id_ed25519") }
    static func onionKey(of m: Machine) -> URL { base.appendingPathComponent("keys/\(m.id.uuidString)/onion.key") }
    public static func sshKey(of m: Machine) -> URL { FileManager.default.fileExists(atPath: key(of: m).path) ? key(of: m) : sshKey }
    /// Removes what was kept for this machine alone.
    public static func forget(_ m: Machine) {
        try? FileManager.default.removeItem(at: key(of: m).deletingLastPathComponent())
        if let ip = m.ip { try? FileManager.default.removeItem(at: base.appendingPathComponent("known_hosts_\(ip)")) }
    }
    /// Provisioning files: inside the bundle, or a folder in PARROTDECK_PAYLOAD for the lab.
    public static var payload: URL {
        if let p = ProcessInfo.processInfo.environment["PARROTDECK_PAYLOAD"] { return URL(fileURLWithPath: p) }
        return Bundle.main.resourceURL!.appendingPathComponent("server.tgz")
    }
}

public enum MachineStore {
    public static func load() -> [Machine] {
        guard let d = try? Data(contentsOf: Paths.machines) else { return [] }
        return (try? JSONDecoder().decode([Machine].self, from: d)) ?? []
    }
    public static func save(_ m: [Machine]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(m).write(to: Paths.machines, options: .atomic)
    }
}
