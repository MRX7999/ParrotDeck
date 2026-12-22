import CryptoKit
import Foundation
import LocalAuthentication

/// The key with which this device signs in where the system passkey window cannot work: on the Tor route.
/// It is made inside the Secure Enclave, cannot be copied out, and signs only after Face ID, Touch ID or the device code.
public struct DeviceKey: Sendable {
    public let id: String
    private let blob: Data
    private let hardware: Bool

    private struct Saved: Codable { let id: String; let blob: Data; let hardware: Bool }
    private static var file: URL { Paths.base.appendingPathComponent("device.key") }

    public static func load() throws -> DeviceKey {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d) { return DeviceKey(id: s.id, blob: s.blob, hardware: s.hardware) }
        let id = UUID().uuidString.lowercased(), k: DeviceKey
        #if DEBUG
        let chip = SecureEnclave.isAvailable && Router.env["PARROTDECK_LAB_TRUST"] == nil // nobody is there to touch the sensor
        #else
        let chip = SecureEnclave.isAvailable
        #endif
        if chip, let a = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil),
           let p = try? SecureEnclave.P256.Signing.PrivateKey(accessControl: a) {
            k = DeviceKey(id: id, blob: p.dataRepresentation, hardware: true) // useless on any other device
        } else {
            k = DeviceKey(id: id, blob: P256.Signing.PrivateKey().rawRepresentation, hardware: false)
        }
        let d = try JSONEncoder().encode(Saved(id: k.id, blob: k.blob, hardware: k.hardware))
        guard FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600]) else { throw DeckError(L("Could not save the device key", "Не удалось сохранить ключ устройства")) }
        return k
    }

    /// PKIX DER, base64url.
    public var publicKey: String {
        get throws {
            let d = hardware ? try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob).publicKey.derRepresentation
                : try P256.Signing.PrivateKey(rawRepresentation: blob).publicKey.derRepresentation
            return d.base64URL
        }
    }

    func sign(_ d: Data) async throws -> Data {
        let c = LAContext()
        c.localizedReason = L("sign in to the Parrot desktop", "войти на рабочий стол Parrot")
        if hardware {
            return try await Task.detached { try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: c).signature(for: d).derRepresentation }.value
        }
        #if DEBUG
        let ask = Router.env["PARROTDECK_LAB_TRUST"] == nil
        #else
        let ask = true
        #endif
        if ask { guard try await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: c.localizedReason) else { throw DeckError(L("Sign-in cancelled", "Вход отменён")) } }
        return try P256.Signing.PrivateKey(rawRepresentation: blob).signature(for: d).derRepresentation
    }

    /// Signs in and returns the session cookie. An unknown device registers itself over SSH first.
    public static func signIn(_ m: Machine, _ route: Router.Route, deviceName: String) async throws -> [HTTPCookie] {
        guard let base = m.url(tor: route != .direct), let host = m.host else { throw DeckError(L("The server has no address", "У сервера нет адреса")) }
        let k = try load()
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = route == .direct ? 20 : 60
        Router.configure(c, route)
        let s = LabTrust.session(c)
        defer { s.finishTasksAndInvalidate() }

        func post(_ path: String, _ form: [String: String]) async throws -> (Data, Int) {
            var r = URLRequest(url: base.appendingPathComponent(path))
            r.httpMethod = "POST"
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            r.setValue(m.origin(tor: route != .direct), forHTTPHeaderField: "Origin")
            r.httpBody = Data(form.map { "\($0.key)=\($0.value)" }.joined(separator: "&").utf8) // every value is base64url or a UUID
            let (d, resp) = try await s.data(for: r)
            return (d, (resp as? HTTPURLResponse)?.statusCode ?? 0)
        }
        var (d, code) = try await post("api/device/begin", ["device": k.id])
        if code == 404 {
            guard let ssh = SSH(m) else { throw DeckError(L("No SSH access to the server", "Нет доступа к серверу по SSH")) }
            _ = try await ssh.check("/opt/parrotdeck/bin/deck-device add \(k.id) \(try k.publicKey) \(deviceName.shellQuoted)")
            (d, code) = try await post("api/device/begin", ["device": k.id])
        }
        struct Begin: Decodable { let challenge: String }
        guard code == 200, let b = try? JSONDecoder().decode(Begin.self, from: d) else { throw DeckError(L("The server did not start the sign-in (code \(code))", "Сервер не начал вход (код \(code))")) }
        let sig = try await k.sign(Data("ParrotDeck device sign-in\n\(host)\n\(k.id)\n\(b.challenge)".utf8))
        (d, code) = try await post("api/device/finish", ["device": k.id, "challenge": b.challenge, "signature": sig.base64URL])
        let cookies = c.httpCookieStorage?.cookies(for: base) ?? []
        guard (200..<400).contains(code), !cookies.isEmpty else { throw DeckError(code == 403 ? serverText(String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) : L("The server rejected the sign-in (code \(code))", "Сервер не принял вход (код \(code))")) }
        return cookies
    }
}

public extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(base64URL s: String) {
        let t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: t + String(repeating: "=", count: (4 - t.count % 4) % 4))
    }
}
public extension String {
    var shellQuoted: String { "'" + replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
public extension Machine {
    func origin(tor: Bool) -> String { url(tor: tor)?.absoluteString.trimmingCharacters(in: ["/"]) ?? "" }
}
