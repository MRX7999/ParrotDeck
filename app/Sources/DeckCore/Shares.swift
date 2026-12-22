import Foundation

/// Keeps the shared folders of the machines mounted while the app is open.
public actor Shares {
    public enum State: Equatable, Sendable { case connecting, mounted, failed(String) }
    public static let shared = Shares()
    private var running: [UUID: (machine: UUID, share: Share, task: Task<Void, Never>)] = [:]
    private var watch: (@Sendable (UUID, State?) -> Void)?

    public func observe(_ f: @escaping @Sendable (UUID, State?) -> Void) { watch = f }

    /// Starts and stops folders so that they match the list. Safe to call as often as needed.
    public func sync(_ m: Machine, on: Bool) {
        let want = on && m.phase == .ready ? m.shares ?? [] : []
        for (id, r) in running where r.machine == m.id && !want.contains(r.share) {
            r.task.cancel()
            running[id] = nil
            watch?(id, nil)
        }
        for s in want where running[s.id] == nil {
            running[s.id] = (m.id, s, Task { await self.keep(m, s) })
        }
    }
    public func stopAll() { for (id, r) in running { r.task.cancel(); running[id] = nil; watch?(id, nil) } }

    private func tell(_ id: UUID, _ s: State) { if running[id] != nil { watch?(id, s) } }

    private func keep(_ m: Machine, _ s: Share) async {
        var wait = 2.0
        while !Task.isCancelled {
            tell(s.id, .connecting)
            let t0 = Date()
            var why = L("the connection was lost", "связь прервалась")
            do { try await serve(m, s) } catch { why = error.localizedDescription }
            if Task.isCancelled { return }
            tell(s.id, .failed(why))
            wait = Date().timeIntervalSince(t0) > 60 ? 2 : min(wait * 2, 60)
            try? await Task.sleep(for: .seconds(wait))
        }
    }

    private nonisolated func serve(_ m: Machine, _ s: Share) async throws {
        guard let ssh = SSH(m, lane: "share-\(s.id)") else { throw DeckError(L("The server has no address", "У сервера нет адреса")) }
        let url = try Self.folder(s)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let server = try SFTPServer(folder: url, readOnly: s.readOnly)
        let c = try await ssh.open("/opt/parrotdeck/bin/deck-share \(s.name.shellQuoted)\(s.readOnly ? " ro" : "")")
        try await withThrowingTaskGroup(of: Void.self) { g in
            g.addTask {
                try await withTaskCancellationHandler { try await server.serve(c) } onCancel: { c.close() }
                if let e = c.exitCode, e != 0 { throw DeckError(c.errorText.isEmpty ? L("code \(e)", "код \(e)") : c.errorText.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            g.addTask {
                // Notices a dead line, which TCP alone would not for hours.
                try await Task.sleep(for: .seconds(3))
                while true {
                    guard try await ssh.run("mountpoint -q \"/home/$(. /etc/parrotdeck/gateway.env; echo $DECK_USER)/Shared/\"\(s.name.shellQuoted)", timeout: 25).code == 0 else { throw DeckError(L("the folder was disconnected", "папка отключилась")) }
                    await self.tell(s.id, .mounted)
                    try await Task.sleep(for: .seconds(30))
                }
            }
            defer { g.cancelAll() }
            try await g.next()
        }
    }

    public static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    /// An empty bookmark means the app's own Documents folder on the iPad, whose path changes with every update.
    static func folder(_ s: Share) throws -> URL {
        if s.bookmark.isEmpty { return documents }
        var stale = false
        do {
            #if os(macOS)
            return try URL(resolvingBookmarkData: s.bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
            #else
            return try URL(resolvingBookmarkData: s.bookmark, relativeTo: nil, bookmarkDataIsStale: &stale)
            #endif
        } catch { throw DeckError(L("The folder was not found on this device. Remove it from the list and add it again.", "Папка на этом устройстве не найдена. Уберите её из списка и добавьте снова.")) }
    }

    /// A name that suits a Linux folder and does not repeat.
    public static func name(_ wanted: String, in m: Machine) -> String {
        var n = String(wanted.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\n", with: " ").drop { $0 == "." }.prefix(60))
        if n.isEmpty { n = L("Folder", "Папка") }
        let used = Set((m.shares ?? []).map(\.name))
        var out = n, i = 2
        while used.contains(out) { out = "\(n) \(i)"; i += 1 }
        return out
    }
}
