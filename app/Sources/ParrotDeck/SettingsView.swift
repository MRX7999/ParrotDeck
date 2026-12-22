import DeckCore
import DeckTor
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            ScrollView { ConnectionForm().padding(24) }.tabItem { Label(L("Connection", "Связь"), systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            ScrollView { TokenForm().padding(24) }.tabItem { Label("DigitalOcean", systemImage: "key") }
            ScrollView { BehaviourForm().padding(24) }.tabItem { Label(L("Desktop", "Рабочий стол"), systemImage: "display") }
        }
        .navigationTitle(L("Settings", "Настройки"))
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
            Picker(L("Route", "Маршрут"), selection: $mode) {
                Text(L("Automatic", "Сам выберет")).tag(Router.Mode.auto)
                Text(L("Direct only", "Только прямой")).tag(Router.Mode.direct)
                Text(L("Always Tor", "Всегда Tor")).tag(Router.Mode.tor)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(["auto": L("Direct connection first. If it is blocked or keeps dropping, the app switches to Tor by itself.", "Сначала прямое соединение. Если оно заблокировано или обрывается, приложение само перейдёт на Tor."),
                  "direct": L("Tor is not started, even if the direct path is closed.", "Tor не запускается, даже если прямой путь закрыт."),
                  "tor": L("The desktop, SSH, RDP and folders go through Tor. Noticeably slower.", "Рабочий стол, SSH, RDP и папки идут через Tor. Заметно медленнее.")][mode.rawValue]!)
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                switch model.tor {
                case .off: Text(L("Tor is not running", "Tor не запущен")).foregroundStyle(.secondary)
                case .starting(let p, _): ProgressView(value: Double(p), total: 100).frame(maxWidth: 180); Text("\(p)%").monospacedDigit()
                case .ready: Label(L("Tor is connected", "Tor подключён"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed(let e): Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(L("Check Tor", "Проверить Tor")) { busy = true; note = nil; Task { do { _ = try await Router.shared.startTor() } catch { note = error.localizedDescription }; busy = false } }
                    .sideButton().disabled(busy || model.tor == .ready)
            }
            Divider()
            Toggle(L("Connect through bridges", "Подключаться через мосты"), isOn: $bridges)
            Text(L("Bridges hide from your provider that you use Tor. The app gets them from the Tor Project: WebTunnel, then obfs4 and Snowflake. Your own bridges are tried first.", "Мосты скрывают от провайдера, что вы пользуетесь Tor. Приложение получает их у Tor Project само: WebTunnel, затем obfs4 и Snowflake. Свои мосты пробуются первыми."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $lines)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 96)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14, style: .continuous))
                .plainInput()
                .disabled(!bridges)
                .overlay(alignment: .topLeading) { if lines.isEmpty { Text(L("Your own bridges, one per line", "Свои мосты, по одному в строке")).font(.system(size: 12, design: .monospaced)).foregroundStyle(.tertiary).padding(.leading, 15).padding(.top, 10).allowsHitTesting(false) } }
            HStack {
                if let note { Text(note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                Button(L("Save bridges", "Сохранить мосты"), action: save).mainButton().disabled(lines == saved.0 && bridges == saved.1)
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
                note = bad.isEmpty ? nil : L("This does not look like a bridge: \(bad[0].prefix(60))", "Не похоже на мост: \(bad[0].prefix(60))")
                if bad.isEmpty { saved = (lines, bridges); await Tor.shared.reload(bridges: Router.shared.bridges) }
            } catch { note = error.localizedDescription }
        }
    }
}

struct BehaviourForm: View {
    @AppStorage("commandIsSuper") private var commandIsSuper = true
    @AppStorage("autoClipboard") private var autoClipboard = Platform.isMac
    @AppStorage("previews") private var previews = true
    @AppStorage(Language.key) private var language = Language.en
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker(L("Language", "Язык"), selection: $language) { ForEach(Language.allCases, id: \.self) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).fixedSize()
                .onChange(of: language) { _, l in l.applyToSystem() }
            toggle(L("Command works as Super", "Command работает как Super"), L("Hyprland shortcuts are pressed with the Command key.", "Сочетания Hyprland нажимаются клавишей Command."), $commandIsSuper)
            toggle(L("Send the clipboard to Parrot automatically", "Отправлять буфер в Parrot самому"), Platform.isMac ? L("What you copy on the Mac is sent when the desktop window becomes active. Passwords from password managers are not sent.", "Скопированное на Mac уходит, когда окно рабочего стола становится активным. Пароли из менеджеров не отправляются.")
                   : L("iPadOS will ask for permission to paste. You can turn the question off in the iPad settings, ParrotDeck section.", "iPadOS будет спрашивать разрешение на вставку. Спрашивать каждый раз можно отключить в настройках iPad, раздел ParrotDeck."), $autoClipboard)
            toggle(L("Desktop snapshot on the main screen", "Снимок рабочего стола на главном экране"), L("Stored on this device only.", "Хранится только на этом устройстве."), $previews)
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
            Text(L("DigitalOcean key", "Ключ DigitalOcean")).font(.title2.weight(.semibold))
            if model.hasToken {
                Label(L("Saved in the keychain", "Сохранён в связке ключей"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            Text(L("A token with full access or with the droplet, ssh_key, regions, sizes, actions and domain scopes. It stays in this device's keychain and never reaches the server.", "Токен с полным доступом или с правами droplet, ssh_key, regions, sizes, actions и domain. Он остаётся в связке ключей этого устройства и на сервер не попадает."))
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
                Link(L("Create a token", "Создать токен"), destination: URL(string: "https://cloud.digitalocean.com/account/api/tokens/new")!).foregroundStyle(Color.deck)
                Spacer()
                if model.hasToken { Button(L("Forget key", "Забыть ключ"), role: .destructive) { model.forgetToken() }.sideButton() }
                if busy { Spin() }
                Button(model.hasToken ? L("Replace", "Заменить") : L("Check and save", "Проверить и сохранить"), action: save)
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
