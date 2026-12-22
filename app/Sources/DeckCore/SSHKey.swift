import CryptoKit
import Foundation

/// An unencrypted ed25519 key in the format of OpenSSH, so that the usual ssh command can use the same file.
public struct SSHKey: Sendable {
    let key: Curve25519.Signing.PrivateKey
    let comment: String

    public init(comment: String) { key = .init(); self.comment = comment }
    public init(seed: Data, comment: String) throws { key = try .init(rawRepresentation: seed); self.comment = comment }

    public var seed: Data { key.rawRepresentation }
    public var publicLine: String { "ssh-ed25519 \(publicBlob.base64EncodedString()) \(comment)" }

    private static let type = Data("ssh-ed25519".utf8)
    private static func field(_ d: Data) -> Data { withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d }
    private var publicBlob: Data { Self.field(Self.type) + Self.field(key.publicKey.rawRepresentation) }

    /// PROTOCOL.key of OpenSSH: magic, no cipher, no KDF, one key.
    public var file: String {
        let check = withUnsafeBytes(of: UInt32.random(in: 0...UInt32.max)) { Data($0) }
        let pub = key.publicKey.rawRepresentation
        var secret = check + check + publicBlob + Self.field(key.rawRepresentation + pub) + Self.field(Data(comment.utf8))
        var pad: UInt8 = 1
        while secret.count % 8 != 0 { secret.append(pad); pad += 1 }
        let none = Self.field(Data("none".utf8))
        let one = withUnsafeBytes(of: UInt32(1).bigEndian) { Data($0) }
        let all = Data("openssh-key-v1\0".utf8) + none + none + Self.field(Data()) + one + Self.field(publicBlob) + Self.field(secret)
        let text = all.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(text)\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    public init(file: String) throws {
        let b64 = file.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let d = Data(base64Encoded: b64) else { throw DeckError(L("The SSH key file is damaged", "Файл ключа SSH повреждён")) }
        var r = Reader(d)
        guard try r.take(15) == Data("openssh-key-v1\0".utf8), try r.field() == Data("none".utf8) else { throw DeckError(L("The SSH key has another format or a passphrase", "Ключ SSH в другом формате или с паролем")) }
        _ = try r.field(); _ = try r.field(); _ = try r.take(4); _ = try r.field()
        var s = Reader(try r.field())
        _ = try s.take(8)
        guard try s.field() == Self.type else { throw DeckError(L("The SSH key is not ed25519", "Ключ SSH не ed25519")) }
        _ = try s.field()
        try self.init(seed: try s.field().prefix(32), comment: String(decoding: try s.field(), as: UTF8.self))
    }

    private struct Reader {
        var d: Data
        init(_ d: Data) { self.d = Data(d) }
        mutating func take(_ n: Int) throws -> Data {
            guard d.count >= n else { throw DeckError(L("The SSH key file is damaged", "Файл ключа SSH повреждён")) }
            defer { d = Data(d.dropFirst(n)) }
            return Data(d.prefix(n))
        }
        mutating func field() throws -> Data { try take(try take(4).reduce(0) { $0 << 8 | Int($1) }) }
    }

    // MARK: files

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Created with the right mode from the start: the key must never be readable by others, even for a moment.
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: Data(file.utf8), attributes: [.posixPermissions: 0o600]) else { throw DeckError(L("Could not save the SSH key", "Не удалось сохранить ключ SSH")) }
        try Data((publicLine + "\n").utf8).write(to: url.appendingPathExtension("pub"))
    }

    /// The key of this device; created on first use.
    public static func device() throws -> SSHKey {
        if let s = try? String(contentsOf: Paths.sshKey, encoding: .utf8) { return try SSHKey(file: s) }
        let k = SSHKey(comment: "ParrotDeck")
        try k.save(to: Paths.sshKey)
        return k
    }

    /// Machines received from another device come with a key of their own.
    public static func load(for m: Machine) throws -> SSHKey {
        if let s = try? String(contentsOf: Paths.key(of: m), encoding: .utf8) { return try SSHKey(file: s) }
        return try device()
    }
}

/// The x25519 key with which Tor lets this device find the server's onion address. One per device.
public struct OnionKey: Sendable {
    let key: Curve25519.KeyAgreement.PrivateKey
    public init() { key = .init() }
    public init(base64: String) throws {
        guard let d = Data(base64Encoded: base64) else { throw DeckError(L("The Tor key is damaged", "Ключ Tor повреждён")) }
        key = try .init(rawRepresentation: d)
    }
    public var base64: String { key.rawRepresentation.base64EncodedString() }

    /// Base32 without padding, as Tor's authorized_clients files want it.
    public var publicBase32: String {
        let abc = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var out = "", acc = 0, bits = 0
        for b in key.publicKey.rawRepresentation {
            acc = acc << 8 | Int(b); bits += 8
            while bits >= 5 { bits -= 5; out.append(abc[acc >> bits & 31]) }
            acc &= (1 << bits) - 1
        }
        if bits > 0 { out.append(abc[acc << (5 - bits) & 31]) }
        return out
    }

    public static func load(for m: Machine) throws -> OnionKey {
        for u in [Paths.onionKey(of: m), Paths.base.appendingPathComponent("onion.key")] {
            if let s = try? String(contentsOf: u, encoding: .utf8) { return try OnionKey(base64: s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let k = OnionKey()
        try k.save(to: Paths.base.appendingPathComponent("onion.key"))
        return k
    }
    public func save(to u: URL) throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard FileManager.default.createFile(atPath: u.path, contents: Data(base64.utf8), attributes: [.posixPermissions: 0o600]) else { throw DeckError(L("Could not save the Tor key", "Не удалось сохранить ключ Tor")) }
    }
}
