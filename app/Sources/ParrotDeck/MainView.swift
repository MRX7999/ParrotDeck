import DeckCore
import SwiftUI

struct MainView: View {
    @EnvironmentObject var model: AppModel
    @State private var selection: UUID?
    @State private var creating = false
    @State private var settings = false
    @State private var pasting = false
    @State private var desktop: Machine?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(model.machines) { m in
                    HStack(spacing: 11) {
                        StatusDot(machine: m, power: model.power[m.id])
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name).fontWeight(.medium).foregroundStyle(Color.primary).lineLimit(1)
                            Text(m.summary(power: model.power[m.id])).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 5)
                    .tag(m.id)
                }
            }
            .navigationTitle("Серверы")
            .navigationSplitViewColumnWidth(min: 210, ideal: 240)
            .toolbar {
                ToolbarItem {
                    Menu {
                        Button("Новый сервер", systemImage: "plus") { creating = true }.disabled(!model.hasToken)
                        Button("По коду с другого устройства", systemImage: "qrcode") { pasting = true }
                        #if os(macOS)
                        Divider()
                        Button("Настройки", systemImage: "gearshape", action: showSettings)
                        #endif
                    } label: { Label("Добавить", systemImage: "plus") } primaryAction: { model.hasToken ? (creating = true) : showSettings() }
                    .help("Добавить сервер")
                }
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) { Button("Настройки", systemImage: "gearshape") { settings = true } }
                #endif
            }
        } detail: {
            if let id = selection, let m = model.machine(id) {
                Group {
                    if m.phase == .ready { ReadyView(machine: m, open: { open(m) }) } else { ProgressPane(machine: m) }
                }
                .id(id)
                .quietBar()
            } else {
                Welcome(create: { creating = true }, paste: { pasting = true }).quietBar()
            }
        }
        .onAppear {
            if selection == nil { selection = model.machines.first?.id }
            #if DEBUG && os(macOS)
            Lab.watch(model) { openWindow(id: "desktop", value: $0) }
            #endif
            #if DEBUG
            #if os(iOS)
            if ProcessInfo.processInfo.environment["PARROTDECK_WIDE"] != nil {
                for case let w as UIWindowScene in UIApplication.shared.connectedScenes { w.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) }
            }
            #endif
            switch ProcessInfo.processInfo.environment["PARROTDECK_SHOW"] {
            case "new": creating = true
            case "settings": showSettings()
            case "pair": pasting = true
            case "desktop": desktop = model.machines.first
            default: break
            }
            #endif
        }
        .onChange(of: model.machines.map(\.id)) { old, new in
            if let added = new.first(where: { !old.contains($0) }) { selection = added }
            else if let s = selection, !new.contains(s) { selection = new.first }
        }
        .onOpenURL { if $0.scheme == "parrotdeck", $0.host == "pair" { model.invitation = $0 } }
        .sheet(isPresented: $creating) { NewMachineView().environmentObject(model).tint(.deck) }
        #if os(iOS)
        .sheet(isPresented: $settings) { NavigationStack { SettingsView().toolbar { Button("Готово") { settings = false } } }.environmentObject(model).tint(.deck) }
        #endif
        .sheet(isPresented: $pasting) { CodeView().environmentObject(model).tint(.deck) }
        #if os(iOS)
        .fullScreenCover(item: $desktop) { m in DesktopView(machine: m).environmentObject(model).tint(.deck) }
        #endif
        .confirmationDialog("Добавить сервер на это устройство?", isPresented: Binding(get: { model.invitation != nil }, set: { if !$0 { model.invitation = nil } }), titleVisibility: .visible) {
            Button("Добавить") { if let u = model.invitation { model.invitation = nil; model.accept(u) } }
            Button("Отмена", role: .cancel) { model.invitation = nil }
        } message: { Text("Соглашайтесь, только если вы сами только что открыли код в ParrotDeck на другом устройстве.") }
        .alert("Не получилось", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("Закрыть") {}
        } message: { Text(model.alert ?? "") }
    }

    private func showSettings() {
        #if os(macOS)
        openSettings()
        #else
        settings = true
        #endif
    }

    private func open(_ m: Machine) {
        #if os(macOS)
        openWindow(id: "desktop", value: m.id)
        #else
        desktop = m
        #endif
    }
}

struct Welcome: View {
    @EnvironmentObject var model: AppModel
    let create: () -> Void, paste: () -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Parrot OS в облаке").font(.system(size: 38, weight: .bold)).foregroundStyle(.white)
                    Text("Свой сервер DigitalOcean с рабочим столом Hyprland. Вход по passkey, запасной канал через Tor.")
                        .font(.title3).foregroundStyle(.white.opacity(0.8)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: 230, alignment: .bottomLeading)
                .background(Backdrop())
                .clipShape(.rect(cornerRadius: 28, style: .continuous))
                if model.hasToken {
                    Button("Создать сервер", systemImage: "plus", action: create).mainButton().controlSize(.large)
                } else {
                    TokenForm()
                }
                Button("Сервер уже есть: ввести код с другого устройства", systemImage: "qrcode", action: paste).buttonStyle(.plain).foregroundStyle(Color.deck)
            }
            .frame(maxWidth: 640)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Takes a pairing code as text, for when a camera is of no use.
struct CodeView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    private var link: URL? { let t = text.trimmingCharacters(in: .whitespacesAndNewlines); return t.hasPrefix("parrotdeck://pair?") ? URL(string: t) : nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Код с другого устройства").font(.title2.weight(.semibold))
            Text("На нём откройте сервер, нажмите «Подключить iPad» и скопируйте код. На iPad можно просто навести камеру на QR.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            SecureField("parrotdeck://pair?…", text: $text).inputCapsule()
            if !text.isEmpty, link == nil { Text("Это не код ParrotDeck").foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Отмена") { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                Button("Добавить") { if let link { dismiss(); model.accept(link) } }.keyboardShortcut(.defaultAction).mainButton().disabled(link == nil)
            }
        }
        .padding(26)
        .sheetSize(480)
    }
}

extension Machine {
    func summary(power: String?) -> String {
        switch phase {
        case .ready:
            switch power {
            case "off": return "Выключен"
            case "starting": return "Включается"
            case "stopping": return "Выключается"
            default: return guest == true ? "Готов, создан на другом устройстве" : "Готов"
            }
        case .failed: return "Остановился с ошибкой"
        default: return Machine.steps.first { $0.id == step }?.title ?? "Подготовка"
        }
    }
}

struct StatusDot: View {
    let machine: Machine
    let power: String?
    var body: some View {
        Group {
            switch machine.phase {
            case .ready: Circle().fill(power == "off" ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.green)).frame(width: 9, height: 9)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.orange)
            default: ProgressView().controlSize(.mini)
            }
        }
        .frame(width: 16)
    }
}
