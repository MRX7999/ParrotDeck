import AuthenticationServices
import CryptoKit
import DeckCore
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@MainActor
final class DesktopModel: NSObject, ObservableObject {
    enum Stage: Equatable { case routing, loading, signIn, connected, failed(String) }
    struct Notice: Identifiable { let id = UUID(); var text: String; var busy = false; var action: String?; var run: (() -> Void)? }

    @Published var stage = Stage.routing
    @Published var route: Router.Route?
    @Published var notice: Notice?
    @Published var shared: URL? // a file for the iPad share sheet
    let web: DeckWebView
    private let machine: Machine
    private var guest = false
    private var autoLogin = true
    private var sentChange = -1
    private var auth: ASWebAuthenticationSession?
    private var work: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var watchers: [NSObjectProtocol] = []
    #if os(macOS)
    private var monitor: Any?
    #endif

    init(machine: Machine) {
        self.machine = machine
        let c = WKWebViewConfiguration()
        c.websiteDataStore = WKWebsiteDataStore(forIdentifier: machine.id)
        c.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        c.allowsInlineMediaPlayback = true
        #endif
        web = DeckWebView(frame: .zero, configuration: c)
        super.init()
        c.userContentController.add(Weak(self), name: "deck")
        web.navigationDelegate = self
        web.uiDelegate = self
        #if os(macOS)
        web.underPageBackgroundColor = NSColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1)
        #else
        web.underPageBackgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.09, alpha: 1)
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.onSuper = { [weak self] code, f in self?.superKey(code, shift: f.contains(.shift), control: f.contains(.control), option: f.contains(.alternate)) }
        #endif
    }

    func start() {
        guard watchers.isEmpty else { return }
        #if os(macOS)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.intercept(e) ?? false } ? nil : e
        }
        let active = NSWindow.didBecomeKeyNotification
        #else
        let active = UIApplication.didBecomeActiveNotification
        #endif
        watchers.append(NotificationCenter.default.addObserver(forName: active, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                #if os(macOS)
                guard let self, n.object as? NSWindow === self.web.window else { return }
                #else
                guard let self else { return }
                #endif
                self.syncClipboard()
            }
        })
        clock = Task { [weak self] in
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(45)); await self?.keepShot() }
        }
        load()
    }

    func stop() {
        for w in watchers {
            NotificationCenter.default.removeObserver(w)
        }
        watchers = []
        #if os(macOS)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        #endif
        clock?.cancel(); work?.cancel(); auth?.cancel()
        Task {
            await keepShot()
            web.stopLoading()
            web.loadHTMLString("", baseURL: nil) // drops the remote connection together with the window
        }
    }

    // MARK: loading

    func load() {
        work?.cancel()
        stage = .routing
        guest = false
        work = Task {
            do {
                let r = try await Router.shared.route(machine)
                try Task.checkCancellation()
                route = r
                guard let u = machine.url(tor: r != .direct) else { throw DeckError(L("The server has no address", "У сервера нет адреса")) }
                var info: [String: Any] = ["tor": r != .direct, "lang": Language.current.rawValue]
                if let a = try await Router.shared.rdp(machine, r) { info["rdp"] = a }
                let json = String(decoding: try JSONSerialization.data(withJSONObject: info), as: UTF8.self)
                let c = web.configuration
                if case .tor(let p) = r { c.websiteDataStore.proxyConfigurations = [Router.proxy(p)] } else { c.websiteDataStore.proxyConfigurations = [] }
                c.userContentController.removeAllUserScripts()
                c.userContentController.addUserScript(WKUserScript(source: "window.deckRoute = \(json)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
                stage = .loading
                web.load(URLRequest(url: u, timeoutInterval: r == .direct ? 20 : 75))
            } catch is CancellationError {} catch { stage = .failed(error.localizedDescription) }
        }
    }

    func retry() {
        Task { await Router.shared.forget(); load() }
    }

    /// After sleep on the iPad every socket is dead, and with Tor the port may be new.
    func resumed() { if stage != .routing { load() } }

    private func failed(_ e: Error) {
        guard (e as NSError).code != NSURLErrorCancelled else { return }
        // The direct way has just closed: choose again before bothering the user.
        if route == .direct, !triedAgain { triedAgain = true; retry(); return }
        stage = .failed(L("The server \(machine.host ?? "") did not open: \(e.localizedDescription)", "Сервер \(machine.host ?? "") не открылся: \(e.localizedDescription)"))
    }
    private var triedAgain = false

    /// The last view of the desktop is shown on the main screen. It stays in the app's own folder.
    private func keepShot() async {
        guard stage == .connected, UserDefaults.standard.object(forKey: "previews") as? Bool ?? true, web.bounds.width > 200 else { return }
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = 1280
        guard let i = try? await web.takeSnapshot(configuration: c) else { return }
        #if os(macOS)
        let d = i.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .jpeg, properties: [.compressionFactor: 0.7])
        #else
        let d = i.jpegData(compressionQuality: 0.7)
        #endif
        if let d { Preview.save(d, machine.id) }
    }

    // MARK: keyboard

    func js(_ s: String, _ args: [String: Any] = [:]) {
        web.callAsyncJavaScript(s, arguments: args, in: nil, in: .page) { _ in }
    }
    func superKey(_ code: String, shift: Bool, control: Bool, option: Bool) {
        guard stage == .connected else { return }
        js("deckNative.superKey(c, s, k, a)", ["c": code, "s": shift, "k": control, "a": option])
    }
    #if os(macOS)
    /// WebKit and the menu bar swallow Command shortcuts, so they are sent to Hyprland directly.
    private func intercept(_ e: NSEvent) -> Bool {
        let f = e.modifierFlags.intersection([.command, .shift, .control, .option])
        guard f.contains(.command), stage == .connected, UserDefaults.standard.object(forKey: "commandIsSuper") as? Bool ?? true,
              let w = web.window, e.window === w, let r = w.firstResponder as? NSView, r.isDescendant(of: web),
              !(f == [.command, .control] && e.keyCode == 3), // fullscreen stays with macOS
              let code = Keys.codes[e.keyCode] else { return false }
        superKey(code, shift: f.contains(.shift), control: f.contains(.control), option: f.contains(.option))
        return true
    }
    #endif

    // MARK: clipboard

    private static let autoLimit: Int64 = 20_000_000, pasteLimit: Int64 = 500_000_000, fetchLimit: Int64 = 50_000_000

    /// What was copied on this device goes to Parrot when its window comes to the front.
    private func syncClipboard() {
        guard guest, UserDefaults.standard.object(forKey: "autoClipboard") as? Bool ?? Platform.isMac, Platform.clipboardChange != sentChange else { return }
        sendClipboard(auto: true)
    }

    func sendClipboard(auto: Bool = false) {
        sentChange = Platform.clipboardChange
        #if os(macOS)
        let p = Platform.board
        if auto, p.types?.contains(.init("org.nspasteboard.ConcealedType")) == true { return }
        if let u = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty { return send(u, auto) }
        if let t = p.string(forType: .string), !t.isEmpty { return js("deckNative.clipboard(t)", ["t": t]) }
        let png = p.data(forType: .png) ?? p.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:])
        #else
        let p = UIPasteboard.general
        if p.hasStrings, let t = p.string, !t.isEmpty { return js("deckNative.clipboard(t)", ["t": t]) }
        let png = p.hasImages ? p.image?.pngData() : nil
        #endif
        if let png, png.count < 24_000_000 { js("return deckNative.image(d)", ["d": png.base64EncodedString()]) }
        else if !auto { say(L("There is no text, picture or file on the clipboard", "В буфере нет текста, картинки или файлов")) }
    }

    private func send(_ files: [URL], _ auto: Bool) {
        let v = files.map { try? $0.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) }
        if v.contains(where: { $0?.isDirectory == true }) {
            if !auto { say(L("Folders are easier to pass through Shared folders on the main screen", "Папки удобнее отдать через «Общие папки» на главном экране")) }
            return
        }
        let total = v.reduce(Int64(0)) { $0 + Int64($1?.fileSize ?? 0) }
        guard total <= Self.pasteLimit else { if !auto { say(L("Over 500 MB: put the files into a shared folder", "Больше 500 МБ: положите файлы в общую папку")) }; return }
        if auto, total > Self.autoLimit {
            return say(L("Files on the clipboard, \(total.bytes)", "В буфере файлы, \(total.bytes)"), L("Send to Parrot", "Передать в Parrot")) { [weak self] in self?.send(files, false) }
        }
        busy(L("Sending to Parrot: \(total.bytes)", "Передаю в Parrot: \(total.bytes)")) { f in
            try await f.paste(files)
            return L("The files are on the Parrot clipboard: paste them there with Ctrl+V", "Файлы в буфере Parrot: вставьте их там через Ctrl+V")
        }
    }

    private func received(_ id: String, _ items: [GuestFiles.Item]) {
        let total = items.reduce(Int64(0)) { $0 + $1.size }
        #if os(macOS)
        let get = { [weak self] in
            self?.busy(L("Getting from Parrot: \(total.bytes)", "Забираю из Parrot: \(total.bytes)")) { f in
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ParrotDeck/\(UUID().uuidString)")
                let l = try await f.download(id, items, to: dir)
                Platform.board.clearContents()
                Platform.board.writeObjects(l as [NSURL])
                self?.sentChange = Platform.board.changeCount
                return items.count == 1 ? L("“\(items[0].name)” is on the Mac clipboard", "«\(items[0].name)» в буфере Mac") : L("Files on the Mac clipboard: \(l.count)", "Файлов в буфере Mac: \(l.count)")
            }
        }
        if total <= Self.fetchLimit { get() } else { say(L("Copied in Parrot: \(total.bytes)", "В Parrot скопировано \(total.bytes)"), L("Get on this Mac", "Забрать на Mac")) { get() } }
        #else
        say(items.count == 1 ? L("Copied in Parrot: “\(items[0].name)”, \(total.bytes)", "В Parrot скопирован «\(items[0].name)», \(total.bytes)") : L("Files copied in Parrot: \(items.count), \(total.bytes)", "В Parrot скопировано файлов: \(items.count), \(total.bytes)"), L("Save on iPad", "Сохранить на iPad")) { [weak self] in self?.save(id, items) }
        #endif
    }

    private func save(_ id: String, _ items: [GuestFiles.Item]) {
        busy(L("Downloading: \(items.reduce(Int64(0)) { $0 + $1.size }.bytes)", "Скачиваю: \(items.reduce(Int64(0)) { $0 + $1.size }.bytes)")) { f in
            let l = try await f.download(id, items, to: Platform.downloads)
            return Platform.isMac ? L("Saved to Downloads", "Сохранено в «Загрузки»") : L("Saved to Files, ParrotDeck folder: \(l.count == 1 ? l[0].lastPathComponent : "\(l.count)")", "Сохранено в «Файлы», папка ParrotDeck: \(l.count == 1 ? l[0].lastPathComponent : "\(l.count)")")
        }
    }

    private func busy(_ text: String, _ job: @escaping (GuestFiles) async throws -> String) {
        let n = Notice(text: text, busy: true)
        notice = n
        Task {
            do {
                guard let route, let base = machine.url(tor: route != .direct) else { return }
                let c = await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.domain.hasSuffix(machine.host ?? "?") }
                let f = GuestFiles(base: base, origin: machine.origin(tor: route != .direct), cookie: c.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), route: route)
                let done = try await job(f)
                say(done)
            } catch { say(error.localizedDescription) }
        }
    }

    func say(_ t: String, _ action: String? = nil, _ run: (() -> Void)? = nil) {
        let n = Notice(text: t, action: action, run: run)
        notice = n
        Task { try? await Task.sleep(for: .seconds(action == nil ? 5 : 20)); if notice?.id == n.id { notice = nil } }
    }

    // MARK: sign-in

    func signIn(device: Bool = false) {
        guard auth == nil, signing == nil else { return }
        signing = Task {
            defer { signing = nil }
            do {
                let r = try await Router.shared.route(machine)
                if r != .direct || device { try await byDevice(r) } else if try await !byPasskey() {
                    say(L("Passkey sign-in cancelled", "Вход с passkey отменён"), L("Sign in with \(Self.sensor)", "Войти по \(Self.sensor)")) { [weak self] in self?.signIn(device: true) }
                }
            } catch let e as LAError where [.userCancel, .systemCancel, .appCancel].contains(e.code) {} catch { say(L("Could not sign in: \(error.localizedDescription)", "Войти не удалось: \(error.localizedDescription)"), L("Try again", "Повторить")) { [weak self] in self?.signIn(device: device) } }
        }
    }
    private var signing: Task<Void, Never>?
    static var sensor: String { Platform.isMac ? "Touch ID" : "Face ID" }

    /// The system passkey window cannot be sent through Tor, so there this device signs in with a key of its own.
    private func byDevice(_ r: Router.Route) async throws {
        let cookies = try await DeviceKey.signIn(machine, r, deviceName: Platform.deviceName)
        for c in cookies { await web.configuration.websiteDataStore.httpCookieStore.setCookie(c) }
        if let u = machine.url(tor: r != .direct) { web.load(URLRequest(url: u)) }
    }

    /// The passkey dialog belongs to the system browser: an app without a developer domain cannot claim one for itself.
    /// The browser returns a one-time code which only this window can redeem (it holds the verifier).
    private func byPasskey() async throws -> Bool {
        guard let base = machine.baseURL else { return true }
        let verifier = Data((0..<32).map { _ in UInt8.random(in: 0...255) }).base64URL
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        struct State: Decodable { let enrolled: Bool }
        let s = LabTrust.session(.ephemeral)
        defer { s.finishTasksAndInvalidate() }
        let (d, _) = try await s.data(from: base.appendingPathComponent("api/state"))
        var link = base.absoluteString + "#native=\(challenge)&lang=\(Language.current.rawValue)"
        if try !JSONDecoder().decode(State.self, from: d).enrolled {
            guard let a = MachineAdmin(machine) else { throw DeckError(L("No SSH access to the server", "Нет доступа к серверу по SSH")) }
            link = try await a.enrollLink().absoluteString + "&native=\(challenge)"
        }
        guard let url = URL(string: link), let back = try await authenticate(url),
              let code = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return false }
        var r = URLRequest(url: base.appendingPathComponent("api/native/exchange"))
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("code=\(code)&verifier=\(verifier)".utf8)
        web.load(r)
        #if os(macOS)
        web.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        #endif
        return true
    }

    private func authenticate(_ url: URL) async throws -> URL? {
        #if DEBUG && os(macOS)
        if let p = Lab.auth { return try await Lab.run(p, url) }
        #endif
        defer { auth = nil }
        return try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "parrotdeck") { u, e in
                if let e {
                    if (e as? ASWebAuthenticationSessionError)?.code == .canceledLogin { c.resume(returning: nil) } else { c.resume(throwing: e) }
                } else { c.resume(returning: u) }
            }
            s.presentationContextProvider = self
            auth = s
            if !s.start() { c.resume(throwing: DeckError(L("the system did not open the sign-in window", "система не открыла окно входа"))) }
        }
    }

    // MARK: RDP

    private func openRDP(file: String, password: String) {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(machine.name).rdp")
        do { try Data(file.utf8).write(to: f, options: .atomic) } catch { return say(error.localizedDescription) }
        #if os(macOS)
        let ws = NSWorkspace.shared
        guard let app = ws.urlForApplication(withBundleIdentifier: "com.microsoft.rdc.macos") else {
            return say(L("Windows App is needed. Any other RDP client works too: the address, name and password are shown in the window.", "Нужен клиент Windows App. Подойдёт и другой клиент RDP: адрес, имя и пароль показаны в окне."), L("Open App Store", "Открыть App Store")) {
                ws.open(URL(string: "macappstore://apps.apple.com/app/id1295203466")!)
            }
        }
        Platform.copy(password, secret: true)
        sentChange = Platform.clipboardChange
        ws.open([f], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        #else
        Platform.copy(password, secret: true)
        shared = f
        #endif
        say(L("RDP password copied: paste it into the client", "Пароль RDP скопирован: вставьте его в клиенте"))
    }
}

extension DesktopModel: WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == machine.host, let b = m.body as? [String: Any] else { return }
        let items = { (b["items"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode([GuestFiles.Item].self, from: $0) } ?? [] }
        let id = b["id"].map { "\($0)" } ?? ""
        switch b["type"] as? String {
        case "gate":
            stage = .signIn
            if autoLogin { autoLogin = false; signIn() }
        case "login": signIn()
        case "connected":
            stage = .connected
            triedAgain = false
            autoLogin = true
            #if os(macOS)
            web.window?.makeFirstResponder(web)
            #else
            web.becomeFirstResponder()
            #endif
            Task { try? await Task.sleep(for: .seconds(8)); await keepShot() }
        case "guest":
            guest = b["on"] as? Bool ?? false
            #if os(macOS)
            if guest, web.window?.isKeyWindow == true { syncClipboard() }
            #endif
        case "clipboard", "copy":
            if let t = b["text"] as? String { Platform.copy(t); sentChange = Platform.clipboardChange }
        case "image":
            guard let s = b["data"] as? String, let d = Data(base64Encoded: s) else { return }
            #if os(macOS)
            Platform.board.clearContents()
            Platform.board.setData(d, forType: .png)
            #else
            UIPasteboard.general.setData(d, forPasteboardType: UTType.png.identifier)
            #endif
            sentChange = Platform.clipboardChange
        case "files": let i = items(); if !i.isEmpty { received(id, i) }
        case "save": let i = items(); if !i.isEmpty { save(id, i) }
        case "open": if let u = (b["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme) { Platform.open(u) }
        case "fullscreen":
            #if os(macOS)
            web.window?.toggleFullScreen(nil)
            #endif
        case "rdp": openRDP(file: b["file"] as? String ?? "", password: b["password"] as? String ?? "")
        default: break
        }
    }
    /// WebKit retains its handlers, which would keep a closed window alive.
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var target: DesktopModel?
        init(_ t: DesktopModel) { target = t }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
    }
}

extension DesktopModel: WKNavigationDelegate, WKUIDelegate {
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let u = a.request.url else { return .cancel }
        return u.scheme == "about" || (u.scheme == "https" && u.host == machine.host) ? .allow : .cancel
    }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { load() }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo) async -> Bool {
        #if os(macOS)
        let a = NSAlert()
        a.messageText = m
        a.addButton(withTitle: L("Yes", "Да"))
        a.addButton(withTitle: L("Cancel", "Отмена"))
        return a.runModal() == .alertFirstButtonReturn
        #else
        var top = w.window?.rootViewController
        while let p = top?.presentedViewController { top = p }
        guard let top else { return false }
        return await withCheckedContinuation { c in
            let a = UIAlertController(title: nil, message: m, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: L("Cancel", "Отмена"), style: .cancel) { _ in c.resume(returning: false) })
            a.addAction(UIAlertAction(title: L("Yes", "Да"), style: .default) { _ in c.resume(returning: true) })
            top.present(a, animated: true)
        }
        #endif
    }
    #if DEBUG
    func webView(_ w: WKWebView, respondTo c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) { LabTrust.answer(c) }
    #endif
}

extension DesktopModel: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for s: ASWebAuthenticationSession) -> ASPresentationAnchor { web.window ?? ASPresentationAnchor() }
}

extension Int64 { var bytes: String { formatted(.byteCount(style: .file).locale(Language.current.locale)) } }

enum Preview {
    private static func file(_ id: UUID) -> URL { Paths.base.appendingPathComponent("previews/\(id.uuidString).jpg") }
    static func save(_ d: Data, _ id: UUID) {
        try? FileManager.default.createDirectory(at: file(id).deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? d.write(to: file(id), options: .atomic)
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static func load(_ id: UUID) -> PlatformImage? { PlatformImage(contentsOfFile: file(id).path) }
    static func forget(_ id: UUID? = nil) {
        try? FileManager.default.removeItem(at: id.map(file) ?? Paths.base.appendingPathComponent("previews"))
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static let changed = Notification.Name("ParrotDeckPreview")
}
