#if os(macOS)
import Foundation
import Network
import NIOCore

/// Parrot's home folder as a disk in Finder. WebDAV runs inside the SSH connection, so it works through Tor too.
public actor FinderDisk {
    public static let shared = FinderDisk()
    private var open: [UUID: (NWListener, URL)] = [:]

    public func isMounted(_ id: UUID) -> Bool { open[id].map { Self.mounted($0.1) } ?? false }

    public func mount(_ m: Machine) async throws -> URL {
        if let (_, dir) = open[m.id] {
            if Self.mounted(dir) { return dir }
            await unmount(m.id)
        }
        guard let admin = SSH(m), let ssh = SSH(m, lane: "disk") else { throw DeckError(L("The server has no address", "У сервера нет адреса")) }
        let secret = try await admin.check(". /etc/parrotdeck/gateway.env; cat \"$(getent passwd \"$DECK_USER\" | cut -d: -f6)/.local/state/parrotdeck-dav.key\"")
        guard secret.wholeMatch(of: #/[A-Za-z0-9_-]{16,}/#) != nil else { throw DeckError(L("The disk on the server is not ready yet: open the desktop and try again", "Диск на сервере ещё не готов: откройте рабочий стол и попробуйте снова")) }

        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { c in Task { await Self.pipe(c, ssh) } }
        let port: UInt16 = try await withCheckedThrowingContinuation { k in
            var done = false
            l.stateUpdateHandler = { s in
                guard !done else { return }
                if case .ready = s { done = true; k.resume(returning: l.port?.rawValue ?? 0) }
                if case .failed(let e) = s { done = true; k.resume(throwing: e) }
            }
            l.start(queue: .init(label: "finder-disk"))
        }
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ParrotDeck", isDirectory: true)
        let name = m.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dir = base.appendingPathComponent(name, isDirectory: true)
        if Self.mounted(dir) { _ = try? await Self.tool("/sbin/umount", ["-f", dir.path], 15) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        open[m.id] = (l, dir)
        do {
            _ = try await Self.tool("/sbin/mount_webdav", ["-S", "-v", name, "http://127.0.0.1:\(port)/\(secret)/", dir.path], 60)
            return dir
        } catch {
            await unmount(m.id)
            throw error
        }
    }

    public func unmount(_ id: UUID) async {
        guard let (l, dir) = open.removeValue(forKey: id) else { return }
        if Self.mounted(dir), (try? await Self.tool("/sbin/umount", [dir.path], 15)) == nil { _ = try? await Self.tool("/sbin/umount", ["-f", dir.path], 15) }
        l.cancel()
        rmdir(dir.path)
        rmdir(dir.deletingLastPathComponent().path)
    }
    public func unmountAll() async { for id in Array(open.keys) { await unmount(id) } }

    /// Disks left by a crash have nobody behind them and make Finder wait.
    public func cleanUp() async {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("ParrotDeck").path + "/"
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&list, MNT_NOWAIT)
        guard n > 0, let list else { return }
        let dead = (0..<Int(n)).compactMap { i -> String? in
            let p = withUnsafePointer(to: &list[i].f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
            return p.hasPrefix(base) && !open.values.contains { $0.1.path == p } ? p : nil
        }
        for p in dead { _ = try? await Self.tool("/sbin/umount", ["-f", p], 15); rmdir(p) }
    }

    static func mounted(_ u: URL) -> Bool {
        var s = statfs()
        guard statfs(u.path, &s) == 0 else { return false }
        return withUnsafePointer(to: &s.f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } } == u.path
    }

    private static func tool(_ path: String, _ args: [String], _ seconds: Double) async throws -> Int32 {
        let p = Process(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardError = e; p.standardOutput = FileHandle.nullDevice
        return try await withCheckedThrowingContinuation { k in
            p.terminationHandler = { p in
                let t = String(decoding: e.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                p.terminationStatus == 0 ? k.resume(returning: 0) : k.resume(throwing: DeckError(L("The disk did not mount: \(t.isEmpty ? "code \(p.terminationStatus)" : t)", "Диск не подключился: \(t.isEmpty ? "код \(p.terminationStatus)" : t)")))
            }
            do { try p.run() } catch { p.terminationHandler = nil; k.resume(throwing: error); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { if p.isRunning { p.terminate() } }
        }
    }

    private static func pipe(_ c: NWConnection, _ ssh: SSH) async {
        c.start(queue: .init(label: "finder-pipe"))
        guard let s = try? await ssh.open("set -a; . /etc/parrotdeck/gateway.env; exec /opt/parrotdeck/bin/parrotdeck-gw pipe /run/user/$DECK_UID/parrotdeck-dav.sock") else { return c.cancel() }
        let up = Task {
            while let d = try await c.next(), !Task.isCancelled { try await s.write(d) }
            await s.closeInput()
        }
        do {
            for try await b in s.output {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
                    c.send(content: Data(b.readableBytesView), completion: .contentProcessed { $0.map { k.resume(throwing: $0) } ?? k.resume() })
                }
            }
        } catch {}
        up.cancel(); s.close(); c.cancel()
    }
}

private extension NWConnection {
    func next() async throws -> Data? {
        try await withCheckedThrowingContinuation { k in
            receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { d, _, _, e in
                if let d, !d.isEmpty { k.resume(returning: d) } else if let e { k.resume(throwing: e) } else { k.resume(returning: nil) }
            }
        }
    }
}
#endif
