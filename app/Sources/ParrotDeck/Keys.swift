import SwiftUI
import WebKit

#if os(macOS)
import AppKit
final class DeckWebView: WKWebView {}

enum Keys {
    static let codes: [UInt16: String] = {
        var m: [UInt16: String] = [
            18: "Digit1", 19: "Digit2", 20: "Digit3", 21: "Digit4", 23: "Digit5", 22: "Digit6", 26: "Digit7", 28: "Digit8", 25: "Digit9", 29: "Digit0",
            27: "Minus", 24: "Equal", 33: "BracketLeft", 30: "BracketRight", 42: "Backslash", 41: "Semicolon", 39: "Quote", 43: "Comma", 47: "Period", 44: "Slash", 50: "Backquote", 10: "Backquote",
            36: "Enter", 48: "Tab", 49: "Space", 51: "Backspace", 53: "Escape", 117: "Delete", 115: "Home", 119: "End", 116: "PageUp", 121: "PageDown",
            123: "ArrowLeft", 124: "ArrowRight", 125: "ArrowDown", 126: "ArrowUp",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        for (k, c) in zip([0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6] as [UInt16], "ABCDEFGHIJKLMNOPQRSTUVWXYZ") { m[k] = "Key\(c)" }
        return m
    }()
}
#else
import UIKit

/// iPadOS keeps Command shortcuts for itself. Key commands with priority bring them to Hyprland; only the ones the
/// system never gives away (Command with Tab, Space and H) stay with the iPad.
final class DeckWebView: WKWebView {
    var onSuper: ((String, UIKeyModifierFlags) -> Void)?
    private static let codes: [String: String] = {
        var m: [String: String] = [
            "-": "Minus", "=": "Equal", "[": "BracketLeft", "]": "BracketRight", "\\": "Backslash", ";": "Semicolon", "'": "Quote", ",": "Comma", ".": "Period", "/": "Slash", "`": "Backquote",
            "\r": "Enter", "\t": "Tab", " ": "Space", "\u{8}": "Backspace",
            UIKeyCommand.inputEscape: "Escape", UIKeyCommand.inputDelete: "Delete", UIKeyCommand.inputLeftArrow: "ArrowLeft", UIKeyCommand.inputRightArrow: "ArrowRight",
            UIKeyCommand.inputUpArrow: "ArrowUp", UIKeyCommand.inputDownArrow: "ArrowDown",
            "х": "BracketLeft", "ъ": "BracketRight", "ж": "Semicolon", "э": "Quote", "б": "Comma", "ю": "Period", "ё": "Backquote",
        ]
        for c in "abcdefghijklmnopqrstuvwxyz" { m[String(c)] = "Key\(c.uppercased())" }
        for c in "0123456789" { m[String(c)] = "Digit\(c)" }
        // The same keys with the Russian layout switched on.
        for (r, l) in zip("йцукенгшщзфывапролдячсмить", "QWERTYUIOPASDFGHJKLZXCVBNM") { m[String(r)] = "Key\(l)" }
        return m
    }()
    private lazy var commands: [UIKeyCommand] = Self.codes.keys.flatMap { k in
        [UIKeyModifierFlags.command, [.command, .shift], [.command, .control], [.command, .alternate]].map { f in
            let c = UIKeyCommand(input: k, modifierFlags: f, action: #selector(send(_:)))
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }
    override var keyCommands: [UIKeyCommand]? { onSuper != nil && UserDefaults.standard.object(forKey: "commandIsSuper") as? Bool ?? true ? commands : nil }
    @objc private func send(_ c: UIKeyCommand) { if let i = c.input, let code = Self.codes[i] { onSuper?(code, c.modifierFlags) } }
}
#endif
