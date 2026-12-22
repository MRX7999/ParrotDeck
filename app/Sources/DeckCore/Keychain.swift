import Foundation
import Security

/// The DigitalOcean token. Stored only in the login Keychain of this Mac.
public enum Keychain {
    static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ParrotDeck",
        kSecAttrAccount as String: "digitalocean-token",
    ]

    public static func token() -> String? {
        if let t = ProcessInfo.processInfo.environment["PARROTDECK_TOKEN"] { return t }
        var q = base
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func setToken(_ t: String?) throws {
        SecItemDelete(base as CFDictionary)
        guard let t else { return }
        var q = base
        q[kSecValueData as String] = Data(t.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrLabel as String] = "ParrotDeck: DigitalOcean"
        let s = SecItemAdd(q as CFDictionary, nil)
        if s != errSecSuccess {
            throw DeckError(L("The keychain did not save the token: \(SecCopyErrorMessageString(s, nil) as String? ?? "code \(s)")", "Связка ключей не сохранила токен: \(SecCopyErrorMessageString(s, nil) as String? ?? "код \(s)")"))
        }
    }
}
