import DeckCore
import Foundation

/// Files that travel with the clipboard, over the same signed-in connection as the desktop.
struct GuestFiles {
    struct Item: Decodable { let name: String; let size: Int64; let dir: Bool? }
    let base: URL, origin: String, cookie: String, route: Router.Route

    private func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 90
        c.httpShouldSetCookies = false
        Router.configure(c, route)
        return LabTrust.session(c)
    }
    private func request(_ path: String, _ method: String) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: base)!)
        r.httpMethod = method
        r.setValue(cookie, forHTTPHeaderField: "Cookie")
        r.setValue(origin, forHTTPHeaderField: "Origin")
        return r
    }
    private struct Answer: Decodable { let error: String? }
    private func check(_ r: URLResponse, _ d: Data?) throws {
        let c = (r as? HTTPURLResponse)?.statusCode ?? 0
        guard c == 200 else { throw DeckError(d.flatMap { try? JSONDecoder().decode(Answer.self, from: $0) }?.error.map(serverText) ?? L("The server did not return the files (code \(c))", "Сервер не отдал файлы (код \(c))")) }
    }

    func download(_ id: String, _ items: [Item], to dir: URL) async throws -> [URL] {
        guard id.wholeMatch(of: #/[A-Za-z0-9_-]{1,64}/#) != nil else { throw DeckError(L("Unexpected server response", "Неверный ответ сервера")) }
        let s = session()
        defer { s.finishTasksAndInvalidate() }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [URL] = []
        for (n, i) in items.enumerated() {
            let (tmp, r) = try await s.download(for: request("guest/file/\(id)/\(n)", "GET"))
            defer { try? FileManager.default.removeItem(at: tmp) }
            try check(r, nil)
            let folder = i.dir == true
            #if os(macOS)
            if folder {
                let to = Self.free(i.name, in: dir)
                try await Self.unzip(tmp, to)
                out.append(to)
                continue
            }
            #endif
            let to = Self.free(folder ? i.name + ".zip" : i.name, in: dir)
            try FileManager.default.moveItem(at: tmp, to: to)
            #if os(macOS)
            // Files from another machine are marked like any download, so Gatekeeper looks at them.
            var v = URLResourceValues(), u = to
            v.quarantineProperties = [kLSQuarantineAgentNameKey as String: "ParrotDeck", kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
            try? u.setResourceValues(v)
            #endif
            out.append(to)
        }
        return out
    }

    /// Puts files into Parrot's clipboard: they are uploaded first, then offered to its programs as copied.
    func paste(_ files: [URL]) async throws {
        let s = session(), batch = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defer { s.finishTasksAndInvalidate() }
        for f in files {
            let name = f.lastPathComponent.precomposedStringWithCanonicalMapping.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file"
            let (d, r) = try await s.upload(for: request("guest/upload?name=\(name)&batch=\(batch)", "PUT"), fromFile: f)
            try check(r, d)
        }
        let (d, r) = try await s.data(for: request("guest/paste?batch=\(batch)", "POST"))
        try check(r, d)
    }

    /// A path in the folder that is not taken. The name comes from the other side, so only its last part is used.
    static func free(_ name: String, in dir: URL) -> URL {
        var n = (name as NSString).lastPathComponent
        if n.isEmpty || n == "." || n == ".." || n == "/" { n = "file" }
        if n.hasPrefix(".") { n = "_" + n }
        let e = (n as NSString).pathExtension, b = (n as NSString).deletingPathExtension
        var u = dir.appendingPathComponent(n), i = 2
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent(e.isEmpty ? "\(b) \(i)" : "\(b) \(i).\(e)"); i += 1 }
        return u
    }

    #if os(macOS)
    /// The archive holds one folder with the original name; its content becomes `to`.
    private static func unzip(_ zip: URL, _ to: URL) async throws {
        let tmp = to.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, tmp.path]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw DeckError(L("The folder archive is damaged", "Архив с папкой повреждён")) }
        }.value
        let inside = try FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.isDirectoryKey])
        let one = inside.count == 1 && (try? inside[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        try FileManager.default.moveItem(at: one ? inside[0] : tmp, to: to)
    }
    #endif
}
