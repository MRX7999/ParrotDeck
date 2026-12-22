#if os(macOS)
import AppKit
import DeckCore
import WebKit

/// Release builds always verify certificates and always use the system sign-in window.
/// Debug builds can talk to the local lab, which has neither a public name nor a real passkey.
enum Lab {
    #if DEBUG && os(macOS)
    static let auth = ProcessInfo.processInfo.environment["PARROTDECK_LAB_AUTH"]
    /// Writes every visible window to PARROTDECK_LAB_SHOTS every two seconds and obeys "cmd" files there, so the UI
    /// can be checked without touching the user's screen or focus.
    @MainActor static func watch(_ model: AppModel, open: @escaping (UUID) -> Void) {
        guard let dir = ProcessInfo.processInfo.environment["PARROTDECK_LAB_SHOTS"].map({ URL(fileURLWithPath: $0) }) else { return }
        NSApp.setActivationPolicy(.accessory)
        // Draw the windows as active although they never take the focus.
        for k in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance", "_hasKeyAppearance", "_hasMainAppearance"] {
            if let m = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(k)) { method_setImplementation(m, imp_implementationWithBlock({ _ in true } as @convention(block) (AnyObject) -> Bool)) }
        }
        if let a = ProcessInfo.processInfo.environment["PARROTDECK_LAB_LOOK"] { NSApp.appearance = NSAppearance(named: a == "light" ? .aqua : .darkAqua) }
        // Windows leave the visible area before they are drawn.
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { n in
            MainActor.assumeIsolated { if let w = n.object as? NSWindow, w.sheetParent == nil, w.frame.origin.x > -9000 { w.ignoresMouseEvents = true; w.setFrameOrigin(NSPoint(x: -20000, y: 0)) } }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated {
                let f = dir.appendingPathComponent("cmd")
                if let c = try? String(contentsOf: f, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) {
                    try? FileManager.default.removeItem(at: f)
                    let a = c.split(separator: " ").map(String.init)
                    switch a.first {
                    case "open": if let m = model.machines.first { open(m.id) }
                    case "clip": Platform.board.clearContents(); a[1] == "file" ? _ = Platform.board.writeObjects(a.dropFirst(2).map { NSURL(fileURLWithPath: $0) }) : (_ = Platform.board.setString(a.dropFirst().joined(separator: " "), forType: .string))
                    case "clip-image": Platform.board.clearContents(); Platform.board.setData(try! Data(contentsOf: URL(fileURLWithPath: a[1])), forType: .png)
                    case "delete": if let m = model.machines.first { Task { await model.delete(m) } }
                    case "active": if let w = web(NSApp.windows)?.window { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w) }
                    case "board":
                        let b = Platform.board, u = (b.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).map(\.path)
                        try? "\(u) | \(b.string(forType: .string) ?? "-") | png \(b.data(forType: .png)?.count ?? 0)".write(to: dir.appendingPathComponent("out"), atomically: true, encoding: .utf8)
                    case "size": NSApp.windows[Int(a[1])!].setContentSize(NSSize(width: Double(a[2])!, height: Double(a[3])!))
                    case "scroll": scroll(Int(a[1])!, Double(a[2])!)
                    case "mode": model.setMode(.init(rawValue: a[1])!)
                    case "share": if let m = model.machines.first { model.share(URL(fileURLWithPath: a[1]), with: m) }
                    case "share-set": if let m = model.machines.first, var s = m.shares?.first { if a[1] == "ro" { s.readOnly.toggle() }; model.update(s, of: m, remove: a[1] == "remove") }
                    case "disk": if let m = model.machines.first { Task { await model.toggleDisk(m) } }
                    case "pair": model.invitation = URL(string: a[1])
                    case "click": click(Int(a[1])!, Double(a[2])!, Double(a[3])!)
                    case "key": key(UInt16(a[1])!, a.count > 2 ? a[2] : "")
                    case "js": web(NSApp.windows)?.evaluateJavaScript(a.dropFirst().joined(separator: " ")) { r, e in
                        try? "\(r ?? "nil") \(e.map { "\($0)" } ?? "")".write(to: dir.appendingPathComponent("out"), atomically: true, encoding: .utf8) }
                    default: break
                    }
                }
                for (i, w) in NSApp.windows.enumerated() where w.isVisible && w.frame.width > 200 {
                    if w.sheetParent == nil { w.setFrameOrigin(NSPoint(x: -20000, y: 0)) }
                    guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: r)
                    try? r.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("w\(i).png"))
                    if let k = web([w]) { k.takeSnapshot(with: nil) { im, _ in
                        guard let t = im?.tiffRepresentation, let b = NSBitmapImageRep(data: t) else { return }
                        try? b.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("web.png")) } }
                }
            }
        }
    }
    @MainActor private static func web(_ ws: [NSWindow]) -> WKWebView? {
        func find(_ v: NSView?) -> WKWebView? { v as? WKWebView ?? v?.subviews.lazy.compactMap { find($0) }.first }
        return ws.lazy.compactMap { find($0.contentView) }.first
    }
    @MainActor private static func scroll(_ n: Int, _ part: Double) {
        func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        for s in all(NSApp.windows[n].contentView!) {
            guard let d = s.documentView, d.frame.height > s.contentSize.height else { continue }
            s.contentView.scroll(to: NSPoint(x: 0, y: (d.frame.height - s.contentSize.height) * part)); s.reflectScrolledClipView(s.contentView)
        }
    }
    /// Position as fractions of the window, measured from its top left corner.
    @MainActor private static func click(_ n: Int, _ x: Double, _ y: Double) {
        guard NSApp.windows.indices.contains(n) else { return }
        let w = NSApp.windows[n], p = NSPoint(x: w.frame.width * x, y: w.frame.height * (1 - y))
        func e(_ t: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        NSApp.postEvent(e(.leftMouseUp), atStart: false)
        w.sendEvent(e(.leftMouseDown))
    }
    @MainActor private static func key(_ code: UInt16, _ mods: String) {
        guard let w = web(NSApp.windows)?.window else { return }
        var f: NSEvent.ModifierFlags = []
        if mods.contains("c") { f.insert(.command) }
        if mods.contains("s") { f.insert(.shift) }
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
    }
    static func run(_ path: String, _ url: URL) async throws -> URL? {
        try await Task.detached {
            let p = Process(), o = Pipe()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = [url.absoluteString]
            p.standardOutput = o
            try p.run()
            let d = o.fileHandleForReading.readDataToEndOfFile()
            return URL(string: String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }
    #endif
}
#endif
