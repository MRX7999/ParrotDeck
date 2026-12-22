import Foundation

/// English is the default. Russian is chosen in Settings, whatever the system language is.
public enum Language: String, CaseIterable, Sendable {
    case en, ru
    public static let key = "language"
    public static var current: Language { UserDefaults.standard.string(forKey: key).flatMap(Language.init) ?? .en }
    public var title: String { self == .en ? "English" : "Русский" }
    public var locale: Locale { Locale(identifier: self == .en ? "en_US" : "ru_RU") }

    /// Standard menus and system panels follow this list. The system reads it when the app starts.
    public func applyToSystem() {
        if UserDefaults.standard.stringArray(forKey: "AppleLanguages")?.first != rawValue { UserDefaults.standard.set([rawValue], forKey: "AppleLanguages") }
    }
}

/// Both texts live next to each other, so neither can be forgotten.
public func L(_ en: String, _ ru: String) -> String { Language.current == .en ? en : ru }

/// The server speaks English; these are the answers people get to see.
public func serverText(_ s: String) -> String {
    guard Language.current == .ru else { return s }
    if let t = answers[s] { return t }
    for (en, ru) in answers where en.hasSuffix(":") && s.hasPrefix(en) { return ru + s.dropFirst(en.count) }
    return s
}

private let answers = [
    "the Hyprland desktop did not start": "рабочий стол Hyprland не запустился",
    "the gateway does not answer:": "шлюз не отвечает:",
    "waiting for the HTTPS certificate": "жду сертификат HTTPS",
    "sign-in required": "нужен вход",
    "guest additions do not answer": "гостевые дополнения не отвечают",
    "not enough space on the Parrot disk": "на диске Parrot не хватает места",
    "the picture is no longer on the clipboard": "картинки уже нет в буфере",
    "the file is no longer offered, copy it again": "файл больше не предлагается, скопируйте его ещё раз",
    "the file did not open": "файл не открылся",
    "The sign-in code is not valid. Sign in again.": "Код входа недействителен. Войдите ещё раз.",
    "Sign-in failed. Try again.": "Вход не выполнен. Попробуйте ещё раз.",
    "Too many attempts, wait a minute": "Слишком много попыток, подождите минуту",
]
