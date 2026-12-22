import DeckCore
import SwiftUI

struct NewMachineView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = "parrot-" + String((0..<4).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    @AppStorage("region") private var region = "fra1"
    @State private var size = ""
    @State private var edition = Edition.hyprland
    @State private var domain = ""

    private var sizes: [Size] { model.sizes.filter { $0.regions.contains(region) } }
    private var chosen: Size? { sizes.first { $0.slug == size } }
    private var cleanDomain: String { domain.trimmingCharacters(in: .whitespaces).lowercased() }
    private var nameOK: Bool { name.wholeMatch(of: #/[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?/#) != nil && !model.machines.contains { $0.name == name } }
    private var domainOK: Bool { cleanDomain.isEmpty || cleanDomain.wholeMatch(of: #/([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z][a-z0-9-]*[a-z0-9]/#) != nil }

    /// The cheapest plan for each step of power; the rest are in the menu.
    private var picks: [(Size, String)] {
        let want: [(Int, Int, String)] = [(2, 4096, L("Try it out", "Попробовать")), (4, 8192, L("For work", "Для работы")), (8, 16384, L("Fast", "Быстрый"))]
        var out: [(Size, String)] = []
        for (cpu, mem, t) in want {
            if let s = sizes.filter({ $0.vcpus >= cpu && $0.memory >= mem }).min(by: { $0.price_monthly < $1.price_monthly }), !out.contains(where: { $0.0.slug == s.slug }) { out.append((s, t)) }
        }
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text(L("New server", "Новый сервер")).font(.system(size: 28, weight: .bold))
                    group(L("Performance", "Мощность"), L("The server has no graphics card, the processor draws the picture.", "Видеокарты на сервере нет, картинку рисует процессор.")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                            ForEach(picks, id: \.0.slug) { s, t in
                                Choice(on: size == s.slug, tap: { size = s.slug }) {
                                    Text(t).font(.callout).foregroundStyle(.secondary)
                                    Text(s.price_monthly.usd).font(.title2.weight(.bold))
                                    Text(L("\(s.vcpus) cores · \(s.memory / 1024) GB", "\(s.vcpus) ядра · \(s.memory / 1024) ГБ").replacingOccurrences(of: L("8 cores", "8 ядра"), with: L("8 cores", "8 ядер"))).font(.callout)
                                    Text(L("\(s.disk) GB disk", "диск \(s.disk) ГБ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        HStack {
                            Picker(L("Region", "Регион"), selection: $region) { ForEach(model.regions) { Text($0.name).tag($0.slug) } }.fixedSize()
                            Spacer()
                            Picker(L("All plans", "Все тарифы"), selection: $size) { ForEach(sizes) { Text(Self.title($0)).tag($0.slug) } }.frame(maxWidth: 300)
                        }
                    }
                    group(L("Contents", "Состав"), L("Tools install in the background once the desktop is available. You can also add them later.", "Инструменты ставятся в фоне, когда рабочий стол уже доступен. Их можно добавить и позже.")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                            Choice(on: edition == .hyprland, tall: true, tap: { edition = .hyprland }) {
                                Text("Hyprland").font(.headline)
                                Text(L("A clean Parrot desktop", "Чистый рабочий стол Parrot")).font(.callout).foregroundStyle(.secondary)
                            }
                            Choice(on: edition == .security, tall: true, tap: { edition = .security }) {
                                Text("Hyprland Security").font(.headline)
                                Text(L("Plus every security tool", "И все инструменты безопасности")).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    group(L("Name and address", "Имя и адрес"), L("Without a domain the address is on sslip.io. A passkey belongs to its address: after recreating the server you add it again, with your own domain it stays.", "Без домена адрес будет на sslip.io. Passkey привязан к адресу: при пересоздании сервера ключ придётся добавить заново, со своим доменом он сохранится.")) {
                        field(L("Name", "Имя"), $name)
                        if !nameOK { Text(L("Lowercase Latin letters, digits and hyphens; the name must be unique", "Латинские строчные буквы, цифры и дефис; имя не должно повторяться")).font(.caption).foregroundStyle(.red) }
                        field(L("Your own domain, optional: parrot.example.com", "Свой домен, необязательно: parrot.example.com"), $domain)
                        if !domainOK { Text(L("The domain looks mistyped", "Похоже на опечатку в домене")).font(.caption).foregroundStyle(.red) }
                    }
                }
                .padding(28)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if let e = model.catalogError {
                        Text(e).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Try again", "Повторить")) { Task { await model.loadCatalog(); pick() } }.sideButton()
                    } else if model.sizes.isEmpty {
                        Spin()
                        Text(L("Loading DigitalOcean prices", "Загружаю цены DigitalOcean")).foregroundStyle(.secondary)
                    } else if let c = chosen {
                        Text(L("\(c.price_hourly.usd) per hour, billing starts right away", "\(c.price_hourly.usd) в час, списания начнутся сразу")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    Spacer()
                    Button(L("Cancel", "Отмена"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).sideButton()
                    Button(chosen.map { L("Create for \($0.price_monthly.usd)/mo", "Создать за \($0.price_monthly.usd)/мес") } ?? L("Create", "Создать"), action: create)
                        .mainButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(chosen == nil || !nameOK || !domainOK)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 28).padding(.vertical, 18)
        }
        .sheetSize(640, 720)
        .task { if model.sizes.isEmpty { await model.loadCatalog() }; pick() }
        .onChange(of: region) { pick() }
    }

    private func group<C: View>(_ title: String, _ note: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            c()
            Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func field(_ prompt: String, _ t: Binding<String>) -> some View {
        TextField(prompt, text: t).inputCapsule()
    }

    private func pick() {
        if !model.regions.isEmpty, !model.regions.contains(where: { $0.slug == region }) { region = model.regions[0].slug }
        guard chosen == nil else { return }
        size = (picks.first { $0.1 == L("For work", "Для работы") }?.0 ?? sizes.last)?.slug ?? ""
    }

    static func title(_ s: Size) -> String {
        let kind = s.description.map { " · \($0)" } ?? ""
        return L("\(s.vcpus) vCPU, \(s.memory / 1024) GB, \(s.disk) GB — \(s.price_monthly.usd)\(kind)", "\(s.vcpus) vCPU, \(s.memory / 1024) ГБ, \(s.disk) ГБ — \(s.price_monthly.usd)\(kind)")
    }

    private func create() {
        guard let c = chosen else { return }
        model.add(Machine(name: name, region: region, size: c.slug, priceMonthly: c.price_monthly, priceHourly: c.price_hourly,
                          edition: edition, customDomain: cleanDomain.isEmpty ? nil : cleanDomain, timezone: TimeZone.current.identifier))
        dismiss()
    }
}

private struct Choice<C: View>: View {
    let on: Bool
    var tall = false
    let tap: () -> Void
    @ViewBuilder var content: C
    var body: some View {
        Button(action: tap) {
            VStack(alignment: .leading, spacing: 4) { content }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: tall ? 82 : 0, alignment: .leading)
                .background(on ? Color.deck.opacity(0.16) : Color.primary.opacity(0.045), in: .rect(cornerRadius: 20, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(on ? Color.deck : .clear, lineWidth: 2) }
                .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .animation(.snappy, value: on)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

extension Double {
    var usd: String { formatted(.currency(code: "USD").precision(.fractionLength(self < 1 ? 3...3 : 0...2)).locale(Locale(identifier: "en_US"))) }
}
