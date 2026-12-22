import DeckCore
import DeckTor
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            ScrollView { ConnectionForm().padding(24) }.tabItem { Label("Связь", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            ScrollView { TokenForm().padding(24) }.tabItem { Label("DigitalOcean", systemImage: "key") }
            ScrollView { BehaviourForm().padding(24) }.tabItem { Label("Рабочий стол", systemImage: "display") }
        }
        .navigationTitle("Настройки")
    }
}

struct ConnectionForm: View {
    @EnvironmentObject var model: AppModel
    @State private var mode = Router.Mode.auto
    @State private var bridges = true
    @State private var lines = ""
    @State private var saved = ("", true)
    @State private var note: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Маршрут", selection: $mode) {
                Text("Сам выберет").tag(Router.Mode.auto)
                Text("Только прямой").tag(Router.Mode.direct)
                Text("Всегда Tor").tag(Router.Mode.tor)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(["auto": "Сначала прямое соединение. Если оно заблокировано или обрывается, приложение само перейдёт на Tor.",
                  "direct": "Tor не запускается, даже если прямой путь закрыт.",
                  "tor": "Рабочий стол, SSH, RDP и папки идут через Tor. Заметно медленнее."][mode.rawValue]!)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                switch model.tor {
                case .off: Text("Tor не запущен").foregroundStyle(.secondary)
                case .starting(let p, _): ProgressView(value: Double(p), total: 100).frame(maxWidth: 180); Text("\(p)%").monospacedDigit()
                case .ready: Label("Tor подключён", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let e): Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Проверить Tor") { busy = true; note = nil; Task { do { _ = try await Router.shared.startTor() } catch { note = error.localizedDescription }; busy = false } }
                    .sideButton().disabled(busy || model.tor == .ready)
            }
            Divider()
            Toggle("Подключаться через мосты", isOn: $bridges)
            Text("Мосты скрывают от провайдера, что вы пользуетесь Tor. Приложение получает их у Tor Project само: WebTunnel, затем obfs4 и Snowflake. Свои мосты пробуются первыми.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $lines)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 96)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
                .plainInput()
                .disabled(!bridges)
                .overlay(alignment: .topLeading) { if lines.isEmpty { Text("Свои мосты, по одному в строке").font(.system(size: 12, design: .monospaced)).foregroundStyle(.tertiary).padding(.leading, 15).padding(.top, 10).allowsHitTesting(false) } }
            HStack {
                if let note { Text(note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button("Сохранить мосты", action: save).mainButton().disabled(lines == saved.0 && bridges == saved.1)
            }
        }
        .task {
            mode = await Router.shared.mode
            bridges = await Router.shared.bridges.enabled
            lines = await Router.shared.bridges.custom.joined(separator: "\n")
            saved = (lines, bridges)
        }
        .onChange(of: mode) { _, m in Task { if await Router.shared.mode != m { model.setMode(m) } } }
    }

    private func save() {
        Task {
            do {
                let bad = try await Router.shared.bridges.set(enabled: bridges, custom: lines)
                note = bad.isEmpty ? nil : "Не похоже на мост: \(bad[0].prefix(60))"
                if bad.isEmpty { saved = (lines, bridges); await Tor.shared.reload(bridges: Router.shared.bridges) }
            } catch { note = error.localizedDescription }
        }
    }
}

struct BehaviourForm: View {
    @AppStorage("commandIsSuper") private var commandIsSuper = true
    @AppStorage("autoClipboard") private var autoClipboard = Platform.isMac
    @AppStorage("previews") private var previews = true
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toggle("Command работает как Super", "Сочетания Hyprland нажимаются клавишей Command.", $commandIsSuper)
            toggle("Отправлять буфер в Parrot самому", Platform.isMac ? "Скопированное на Mac уходит, когда окно рабочего стола становится активным. Пароли из менеджеров не отправляются."
                   : "iPadOS будет спрашивать разрешение на вставку. Спрашивать каждый раз можно отключить в настройках iPad, раздел ParrotDeck.", $autoClipboard)
            toggle("Снимок рабочего стола на главном экране", "Хранится только на этом устройстве.", $previews)
        }
        .onChange(of: previews) { _, on in if !on { Preview.forget() } }
    }
    private func toggle(_ t: String, _ n: String, _ b: Binding<Bool>) -> some View {
        Toggle(isOn: b) {
            VStack(alignment: .leading, spacing: 2) { Text(t); Text(n).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

struct TokenForm: View {
    @EnvironmentObject var model: AppModel
    @State private var token = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ключ DigitalOcean").font(.title2.weight(.semibold))
            if model.hasToken {
                Label("Сохранён в связке ключей", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text("Токен с полным доступом или с правами droplet, ssh_key, regions, sizes, actions и domain. Он остаётся в связке ключей этого устройства и на сервер не попадает.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("dop_v1_…", text: $token)
                .textFieldStyle(.plain)
                .font(.body.monospaced())
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Color.primary.opacity(0.06), in: .capsule)
                .plainInput()
                .onSubmit(save)
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Link("Создать токен", destination: URL(string: "https://cloud.digitalocean.com/account/api/tokens/new")!).foregroundStyle(Color.deck)
                Spacer()
                if model.hasToken { Button("Забыть ключ", role: .destructive) { model.forgetToken() }.sideButton() }
                if busy { Spin() }
                Button(model.hasToken ? "Заменить" : "Проверить и сохранить", action: save)
                    .mainButton()
                    .disabled(busy || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func save() {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !busy else { return }
        busy = true; error = nil
        Task {
            do { try await model.saveToken(t); token = "" } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
