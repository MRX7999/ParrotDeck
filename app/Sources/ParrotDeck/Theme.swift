import DeckCore
import DeckTor
import SwiftUI

extension View {
    /// Liquid Glass for controls that float over content; the usual material on older systems.
    @ViewBuilder func glass<S: Shape>(_ s: S, interactive: Bool = false) -> some View {
        if #available(macOS 26, iOS 26, *) { glassEffect(interactive ? .regular.interactive() : .regular, in: s) }
        else { background(.regularMaterial, in: s).overlay(s.stroke(.white.opacity(0.12), lineWidth: 0.5)) }
    }
    @ViewBuilder func mainButton() -> some View {
        if #available(macOS 26, iOS 26, *) { buttonStyle(.glassProminent).buttonBorderShape(.capsule) } else { buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
    }
    @ViewBuilder func sideButton() -> some View {
        if #available(macOS 26, iOS 26, *) { buttonStyle(.glass).buttonBorderShape(.capsule).tint(Color?.none) } else { buttonStyle(.bordered).buttonBorderShape(.capsule).tint(Color?.none) }
    }
    /// The machine picture reaches the top of the window instead of sitting under an empty title bar.
    @ViewBuilder func quietBar() -> some View {
        #if os(macOS)
        if #available(macOS 15, *) { toolbar(removing: .title).toolbarBackgroundVisibility(.hidden, for: .windowToolbar) } else { self }
        #else
        toolbarTitleDisplayMode(.inline)
        #endif
    }
}

/// One group of related settings on the machine screen.
struct Tile<Content: View, Accessory: View>: View {
    let title: String, icon: String
    @ViewBuilder var content: Content
    @ViewBuilder var accessory: Accessory
    init(_ title: String, icon: String, @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory) {
        self.title = title; self.icon = icon; self.content = content(); self.accessory = accessory()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.deck).frame(width: 20)
                Text(title).font(.headline)
                Spacer(minLength: 8)
                accessory
            }
            .frame(minHeight: 26)
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 22, style: .continuous))
    }
}
extension Tile where Accessory == EmptyView {
    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) { self.init(title, icon: icon, content: content, accessory: { EmptyView() }) }
}

/// A caption and a control on one line.
struct Row<Trailing: View>: View {
    let title: String, note: String?
    @ViewBuilder var trailing: Trailing
    init(_ title: String, note: String? = nil, @ViewBuilder trailing: () -> Trailing) { self.title = title; self.note = note; self.trailing = trailing() }
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 6)
            trailing
        }
        .frame(minHeight: 28)
    }
}

/// The way the connection takes: this device, the bridge into Tor when it is used, the server.
struct RouteLine: View {
    let route: Router.Route?
    let tor: Tor.State
    var broken = false
    @Environment(\.accessibilityReduceMotion) private var still

    private var viaTor: Bool { if case .tor = route { return true }; if case .starting = tor { return route == nil }; return false }
    private var ready: Bool { route != nil && !broken }

    var body: some View {
        HStack(spacing: 8) {
            node(Platform.isMac ? "laptopcomputer" : "ipad", Platform.device)
            wire
            if viaTor {
                node("theatermasks.fill", "Tor")
                wire
            }
            node("server.rack", "Parrot")
        }
        .animation(.smooth, value: viaTor)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    var text: String {
        if broken { return L("No connection", "Нет связи") }
        switch route {
        case .direct: return L("Direct connection", "Прямое соединение")
        case .tor: return L("Over a bridge and Tor", "Через мост и Tor")
        case nil:
            if case .starting(let p, _) = tor { return L("Connecting to Tor, \(p)%", "Подключаюсь к Tor, \(p)%") }
            return L("Finding a route", "Ищу маршрут")
        }
    }

    private func node(_ icon: String, _ name: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(height: 20)
            Text(name).font(.caption2.weight(.medium)).foregroundStyle(.secondary).fixedSize()
        }
        .frame(minWidth: 44)
    }

    private var wire: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: ready || broken || still)) { t in
            let shift = CGFloat(t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)) * -10
            Line().stroke(broken ? Color.orange : ready ? Color.deck : Color.secondary,
                          style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: ready ? [] : [4, 6], dashPhase: shift))
        }
        .frame(minWidth: 24, maxWidth: 90, minHeight: 3, maxHeight: 3)
        .padding(.bottom, 16)
    }
    private struct Line: Shape {
        func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
    }
}

/// Stands in for the desktop picture until the first visit.
struct Backdrop: View {
    var body: some View {
        let dark = Color(red: 0.02, green: 0.07, blue: 0.11), mid = Color(red: 0.02, green: 0.25, blue: 0.30), light = Color(red: 0.05, green: 0.60, blue: 0.58)
        Group {
            if #available(macOS 15, iOS 18, *) {
                MeshGradient(width: 3, height: 3,
                             points: [[0, 0], [0.5, 0], [1, 0], [0, 0.55], [0.62, 0.4], [1, 0.6], [0, 1], [0.45, 1], [1, 1]],
                             colors: [dark, mid, dark, mid, light, mid, dark, dark, mid])
            } else { LinearGradient(colors: [mid, dark], startPoint: .topTrailing, endPoint: .bottomLeading) }
        }
    }
}

struct Spin: View { var body: some View { ProgressView().controlSize(.small) } }
