import DeckCore
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// The few things macOS and iPadOS do differently.
@MainActor
enum Platform {
    #if os(macOS)
    static let device = "Mac", isMac = true
    static var deviceName: String { Host.current().localizedName ?? "Mac" }
    static func open(_ u: URL) { NSWorkspace.shared.open(u) }
    static var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    #if DEBUG
    /// The lab has a clipboard of its own and leaves the user's alone.
    static let board = ProcessInfo.processInfo.environment["PARROTDECK_LAB_SHOTS"] == nil ? NSPasteboard.general : NSPasteboard(name: .init("parrotdeck.lab"))
    #else
    static var board: NSPasteboard { .general }
    #endif
    static var clipboardChange: Int { board.changeCount }
    /// `secret` keeps passwords out of clipboard managers.
    static func copy(_ s: String, secret: Bool = false) {
        let p = board
        p.clearContents()
        p.setString(s, forType: .string)
        if secret { p.setString("", forType: .init("org.nspasteboard.ConcealedType")) }
    }
    #else
    static let device = "iPad", isMac = false
    static var deviceName: String { UIDevice.current.name }
    static func open(_ u: URL) { UIApplication.shared.open(u) }
    static var downloads: URL { Shares.documents }
    static var clipboardChange: Int { UIPasteboard.general.changeCount }
    static func copy(_ s: String, secret: Bool = false) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: s]], options: secret ? [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)] : [:])
    }
    #endif

    static func image(_ i: CGImage) -> PlatformImage {
        #if os(macOS)
        NSImage(cgImage: i, size: .zero)
        #else
        UIImage(cgImage: i)
        #endif
    }
}

extension Image {
    init(platform i: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: i)
        #else
        self.init(uiImage: i)
        #endif
    }
}

extension Color {
    static let deck = Color(red: 0.05, green: 0.60, blue: 0.58)
    static var logBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
}

extension View {
    /// Sheets have a fixed size on the Mac and follow the system on the iPad.
    @ViewBuilder func sheetSize(_ w: CGFloat, _ h: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: w, height: h)
        #else
        if #available(iOS 18, *) {
            // A tall sheet for the ones that scroll, a snug one for the rest.
            if h == nil { frame(width: w).presentationSizing(.fitted) } else { frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).presentationSizing(.page) }
        } else { frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
        #endif
    }
    @ViewBuilder func choiceStyle() -> some View {
        #if os(macOS)
        pickerStyle(.radioGroup)
        #else
        pickerStyle(.inline).labelsHidden()
        #endif
    }
    func inputCapsule() -> some View { textFieldStyle(.plain).padding(.horizontal, 16).padding(.vertical, 11).background(Color.primary.opacity(0.06), in: .capsule).plainInput() }
    func plainInput() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #endif
    }
}

extension Text {
    /// Explanations under form sections; without this macOS aligns them to the right.
    func note() -> some View { multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary) }
}
