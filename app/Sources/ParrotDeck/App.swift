import DeckCore
import SwiftUI

@main
struct ParrotDeckApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase
    @AppStorage(Language.key) private var language = Language.en
    #if os(macOS)
    @NSApplicationDelegateAdaptor(Quit.self) private var quit
    #endif

    init() { Language.current.applyToSystem() }

    var body: some Scene {
        #if os(macOS)
        Window("ParrotDeck", id: "main") {
            MainView()
                .id(language)
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 600)
                .tint(.deck)
                .labActive()
        }
        .defaultSize(width: 1080, height: 760)
        .commands { CommandGroup(replacing: .newItem) {} }

        WindowGroup(id: "desktop", for: UUID.self) { $id in
            if let id, let m = model.machine(id) {
                DesktopView(machine: m)
                    .environmentObject(model)
                    .frame(minWidth: 800, minHeight: 500)
                    .tint(.deck)
                    .labActive()
            } else {
                ContentUnavailableView(L("The server was deleted", "Сервер удалён"), systemImage: "display")
            }
        }
        .defaultSize(width: 1440, height: 900)

        Settings { SettingsView().id(language).environmentObject(model).frame(width: 560, height: 480).tint(.deck).labActive() }
        #else
        WindowGroup {
            MainView()
                .id(language)
                .environmentObject(model)
                .tint(.deck)
                .onChange(of: phase) { old, new in
                    if new == .background { model.slept = true }
                    if new == .active, model.slept { model.slept = false; model.woke() }
                }
        }
        #endif
    }
}

#if os(macOS)
/// Takes the Finder disks away before the app that serves them is gone.
final class Quit: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await Shares.shared.stopAll()
            await FinderDisk.shared.unmountAll()
            a.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#endif

#if os(macOS)
private extension View {
    /// Lab windows never take the focus, so they would always be drawn as inactive.
    @ViewBuilder func labActive() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PARROTDECK_LAB_SHOTS"] != nil { environment(\.controlActiveState, .key) } else { self }
        #else
        self
        #endif
    }
}
#endif
