import DeckCore
import SwiftUI
import WebKit

struct DesktopView: View {
    let machine: Machine
    @EnvironmentObject var model: AppModel
    @StateObject private var desk: DesktopModel
    @AppStorage("commandIsSuper") private var commandIsSuper = true
    @Environment(\.dismiss) private var dismiss

    init(machine: Machine) {
        self.machine = machine
        _desk = StateObject(wrappedValue: DesktopModel(machine: machine))
    }

    private var waiting: Bool { desk.stage == .routing || desk.stage == .loading }

    var body: some View {
        WebHost(view: desk.web)
            #if os(macOS)
            .ignoresSafeArea(edges: .bottom)
            #else
            .ignoresSafeArea()
            #endif
            .overlay { cover.animation(.smooth, value: desk.stage) }
            .overlay(alignment: .bottom) { if let n = desk.notice { NoticeView(notice: n) { desk.notice = nil }.padding(22).transition(.move(edge: .bottom).combined(with: .opacity)) } }
            .animation(.snappy, value: desk.notice?.id)
            .onAppear { desk.start() }
            .onDisappear { desk.stop() }
            .onChange(of: model.resumed) { desk.resumed() }
            #if os(macOS)
            .navigationTitle(machine.name)
            .navigationSubtitle(desk.stage == .connected ? desk.route == .direct ? L("Direct connection", "Прямое соединение") : L("Over Tor", "Через Tor") : "")
            .toolbar {
                ToolbarItemGroup {
                    Button(L("Paste Mac clipboard", "Вставить буфер Mac"), systemImage: "doc.on.clipboard") { desk.sendClipboard() }
                        .help(L("Send the Mac clipboard to Parrot: text, a picture or files", "Отправить буфер обмена Mac в Parrot: текст, картинку или файлы"))
                        .disabled(desk.stage != .connected)
                    Toggle(isOn: $commandIsSuper) { Label(L("Command as Super", "Command как Super"), systemImage: "command") }
                        .help(L("Command shortcuts go to Hyprland. Full screen: Control+Command+F.", "Сочетания с Command уходят в Hyprland. Во весь экран: Control+Command+F."))
                }
            }
            #else
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .overlay(alignment: .topTrailing) { menu }
            .sheet(item: Binding(get: { desk.shared.map(SharedFile.init) }, set: { desk.shared = $0?.url })) { ShareSheet(url: $0.url) }
            #endif
    }

    @ViewBuilder private var cover: some View {
        if case .failed(let e) = desk.stage {
            panel {
                RouteLine(route: desk.route, tor: model.tor, broken: true)
                Text(L("No connection to \(machine.name)", "Нет связи с \(machine.name)")).font(.title2.weight(.semibold))
                Text(e).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                Button(L("Try again", "Повторить")) { desk.retry() }.mainButton().controlSize(.large)
            }
        } else if waiting {
            panel {
                RouteLine(route: desk.route, tor: model.tor)
                Text(RouteLine(route: desk.route, tor: model.tor).text).font(.title3.weight(.medium)).contentTransition(.numericText())
            }
        }
    }

    private func panel<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        ZStack {
            Backdrop().ignoresSafeArea()
            VStack(spacing: 18, content: c).padding(32).frame(maxWidth: 440).glass(.rect(cornerRadius: 30, style: .continuous)).padding(24)
        }
        .environment(\.colorScheme, .dark)
    }

    #if os(iOS)
    private var menu: some View {
        Menu {
            Button(L("Paste iPad clipboard", "Вставить буфер iPad"), systemImage: "doc.on.clipboard") { desk.sendClipboard() }.disabled(desk.stage != .connected)
            Toggle(L("Command as Super", "Command как Super"), systemImage: "command", isOn: $commandIsSuper)
            Button(L("Reconnect", "Подключиться заново"), systemImage: "arrow.clockwise") { desk.retry() }
            Divider()
            Button(L("Close desktop", "Закрыть рабочий стол"), systemImage: "xmark") { dismiss() }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40).contentShape(.circle)
        }
        .glass(.circle, interactive: true)
        .padding(14)
        .environment(\.colorScheme, .dark)
        .accessibilityLabel(L("Desktop menu", "Меню рабочего стола"))
    }
    #endif
}

private struct NoticeView: View {
    let notice: DesktopModel.Notice
    let close: () -> Void
    var body: some View {
        HStack(spacing: 14) {
            if notice.busy { Spin() }
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
            if let a = notice.action { Button(a) { close(); notice.run?() }.mainButton() }
            if !notice.busy { Button(L("Close", "Закрыть"), systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: 560)
        .fixedSize(horizontal: true, vertical: false)
        .glass(.capsule)
    }
}

#if os(macOS)
private struct WebHost: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ v: WKWebView, context: Context) {}
}
#else
private struct WebHost: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
private struct SharedFile: Identifiable { let url: URL; var id: URL { url } }
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
#endif
