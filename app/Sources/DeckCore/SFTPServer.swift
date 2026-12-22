import Darwin
import Foundation
import NIOCore

/// Serves one folder of this device to Parrot over SFTP version 3; sshfs on the other end mounts it.
///
/// The server never follows symbolic links: Parrot resolves them itself, inside its own mount. Every path is opened
/// with O_NOFOLLOW_ANY from the folder down, so nothing outside the folder can be reached, even by a race.
final class SFTPServer {
    private let root: String, readOnly: Bool
    private enum Handle { case file(Int32, append: Bool), dir([String], String) }
    private var handles: [UInt32: Handle] = [:]
    private var next: UInt32 = 1
    private static let noFollowAny: Int32 = 0x2000_0000

    init(folder: URL, readOnly: Bool) throws {
        guard let r = realpath(folder.path, nil) else { throw DeckError(L("The folder “\(folder.lastPathComponent)” is not available", "Папка «\(folder.lastPathComponent)» недоступна")) }
        root = String(cString: r); free(r)
        self.readOnly = readOnly
    }
    deinit { for case .file(let fd, _) in handles.values { close(fd) } }

    // MARK: transport

    func serve(_ s: SSHStream) async throws {
        var inBuf = ByteBuffer()
        for try await b in s.output {
            inBuf.writeImmutableBuffer(b)
            var out = ByteBuffer()
            while let n = inBuf.getInteger(at: inBuf.readerIndex, as: UInt32.self) {
                guard n >= 1, n <= 1 << 20 else { throw DeckError(L("SFTP: malformed packet", "SFTP: неверный пакет")) }
                guard inBuf.readableBytes >= Int(n) + 4 else { break }
                inBuf.moveReaderIndex(forwardBy: 4)
                var p = inBuf.readSlice(length: Int(n))!
                reply(&p, &out)
                if out.readableBytes > 1 << 20 { try await s.write(out); out.clear() }
            }
            inBuf.discardReadBytes()
            if out.readableBytes > 0 { try await s.write(out) }
        }
    }

    // MARK: protocol

    private struct Fail: Error { let code: UInt32; let text: String }
    private static let eof = Fail(code: 1, text: "end of file"), denied = Fail(code: 3, text: "read-only"), bad = Fail(code: 5, text: "bad message")
    private func last() -> Fail {
        let e = errno
        return Fail(code: [ENOENT, ENOTDIR].contains(e) ? 2 : [EACCES, EPERM, EROFS, ELOOP].contains(e) ? 3 : 4, text: String(cString: strerror(e)))
    }

    /// Answers one packet. `out` receives a complete packet with its length in front.
    func reply(_ p: inout ByteBuffer, _ out: inout ByteBuffer) {
        guard let type = p.readInteger(as: UInt8.self) else { return }
        if type == 1 {
            out.packet {
                $0.writeInteger(UInt8(2)); $0.writeInteger(UInt32(3))
                for e in [("posix-rename@openssh.com", "1"), ("statvfs@openssh.com", "2"), ("fsync@openssh.com", "1")] { $0.string(e.0); $0.string(e.1) }
            }
            return
        }
        guard let id = p.readInteger(as: UInt32.self) else { return }
        let start = out
        do {
            try handle(type, id, &p, &out)
        } catch {
            out = start
            let f = error as? Fail ?? Self.bad
            out.packet { $0.writeInteger(UInt8(101)); $0.writeInteger(id); $0.writeInteger(f.code); $0.string(f.text); $0.string("en") }
        }
    }

    private func handle(_ type: UInt8, _ id: UInt32, _ p: inout ByteBuffer, _ out: inout ByteBuffer) throws {
        let ok = Fail(code: 0, text: "ok")
        switch type {
        case 3: // open
            let path = try p.string(), flags = try p.u32(), a = try p.attrs()
            var f = O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
            let writes = flags & (2 | 4 | 8 | 16) != 0
            if writes, readOnly { throw Self.denied }
            f |= flags & 2 != 0 ? (flags & 1 != 0 ? O_RDWR : O_WRONLY) : O_RDONLY
            if flags & 8 != 0 { f |= O_CREAT }
            if flags & 16 != 0 { f |= O_TRUNC }
            if flags & 32 != 0 { f |= O_EXCL }
            let fd = try at(path) { openat($0, $1, f, mode_t((a.perm ?? 0o644) & 0o777)) }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { close(fd); throw Fail(code: 4, text: "not a regular file") }
            give(.file(fd, append: flags & 4 != 0), id, &out)
        case 4: // close
            let h = try p.handle()
            guard let v = handles.removeValue(forKey: h) else { throw Self.bad }
            if case .file(let fd, _) = v, close(fd) != 0 { throw last() }
            throw ok
        case 5: // read
            guard case .file(let fd, _)? = handles[try p.handle()] else { throw Self.bad }
            let off = try p.u64(), len = min(Int(try p.u32()), 256 << 10)
            guard off < Int64.max else { throw Self.bad }
            var n = 0
            var d = ByteBuffer()
            d.reserveCapacity(len)
            try d.writeWithUnsafeMutableBytes(minimumWritableBytes: len) { b in
                while n < len {
                    let k = pread(fd, b.baseAddress! + n, len - n, off_t(off) + off_t(n))
                    if k < 0 { if errno == EINTR { continue }; throw last() }
                    if k == 0 { break }
                    n += k
                }
                return n
            }
            if n == 0 { throw Self.eof }
            out.packet { $0.writeInteger(UInt8(103)); $0.writeInteger(id); $0.writeInteger(UInt32(n)); $0.writeImmutableBuffer(d) }
        case 6: // write
            guard case .file(let fd, let append)? = handles[try p.handle()] else { throw Self.bad }
            if readOnly { throw Self.denied }
            let off = try p.u64(), n = try p.u32()
            guard off < Int64.max, let d = p.readSlice(length: Int(n)) else { throw Self.bad }
            var at = append ? lseek(fd, 0, SEEK_END) : off_t(off)
            try d.withUnsafeReadableBytes { b in
                var i = 0
                while i < b.count {
                    let k = pwrite(fd, b.baseAddress! + i, b.count - i, at)
                    if k < 0 { if errno == EINTR { continue }; throw last() }
                    i += k; at += off_t(k)
                }
            }
            throw ok
        case 7, 17: // lstat, stat
            let st = try info(try p.string())
            out.packet { $0.writeInteger(UInt8(105)); $0.writeInteger(id); $0.attrs(st) }
        case 8: // fstat
            guard case .file(let fd, _)? = handles[try p.handle()] else { throw Self.bad }
            var st = stat()
            guard fstat(fd, &st) == 0 else { throw last() }
            out.packet { $0.writeInteger(UInt8(105)); $0.writeInteger(id); $0.attrs(st) }
        case 9: // setstat
            let path = try p.string(), a = try p.attrs()
            if readOnly { throw Self.denied }
            if let size = a.size {
                let fd = try at(path) { openat($0, $1, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }
                defer { close(fd) }
                guard ftruncate(fd, off_t(clamping: size)) == 0 else { throw last() }
            }
            if let m = a.perm { _ = try at(path) { fchmodat($0, $1, mode_t(m & 0o777), AT_SYMLINK_NOFOLLOW) } }
            if let t = a.times { _ = try at(path) { d, n in Self.times(t) { utimensat(d, n, $0, AT_SYMLINK_NOFOLLOW) } } }
            throw ok
        case 10: // fsetstat
            guard case .file(let fd, _)? = handles[try p.handle()] else { throw Self.bad }
            let a = try p.attrs()
            if readOnly { throw Self.denied }
            if let s = a.size, ftruncate(fd, off_t(clamping: s)) != 0 { throw last() }
            if let m = a.perm, fchmod(fd, mode_t(m & 0o777)) != 0 { throw last() }
            if let t = a.times, Self.times(t, { futimens(fd, $0) }) != 0 { throw last() }
            throw ok
        case 11: // opendir
            let path = try clean(try p.string())
            let fd = try directory(path)
            guard let dir = fdopendir(fd) else { close(fd); throw last() }
            defer { closedir(dir) }
            var names: [String] = []
            while let e = readdir(dir) {
                let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                names.append(n)
            }
            give(.dir(names, path), id, &out)
        case 12: // readdir
            let h = try p.handle()
            guard case .dir(var names, let path)? = handles[h] else { throw Self.bad }
            if names.isEmpty { throw Self.eof }
            let fd = try directory(path)
            defer { close(fd) }
            var body = ByteBuffer(), n: UInt32 = 0
            while let name = names.last, body.readableBytes < 30_000 {
                names.removeLast()
                var st = stat()
                guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue } // removed meanwhile
                // APFS finds both spellings of «й»; Linux programs expect the composed one.
                body.string(name.precomposedStringWithCanonicalMapping); body.string(name); body.attrs(st)
                n += 1
            }
            handles[h] = .dir(names, path)
            if n == 0 { throw Self.eof }
            out.packet { $0.writeInteger(UInt8(104)); $0.writeInteger(id); $0.writeInteger(n); $0.writeImmutableBuffer(body) }
        case 13: try change(p.string()) { unlinkat($0, $1, 0) }; throw ok
        case 14:
            let path = try p.string(), a = try p.attrs()
            try change(path) { mkdirat($0, $1, mode_t((a.perm ?? 0o755) & 0o777)) }
            throw ok
        case 15: try change(p.string()) { unlinkat($0, $1, AT_REMOVEDIR) }; throw ok
        case 16: // realpath
            let c = try clean(try p.string())
            out.packet { $0.writeInteger(UInt8(104)); $0.writeInteger(id); $0.writeInteger(UInt32(1)); $0.string("/" + c); $0.string("/" + c); $0.writeInteger(UInt32(0)) }
        case 18: // rename, never over an existing file
            let from = try p.string(), to = try p.string()
            try change(from) { d, n in try self.at(to) { renameatx_np(d, n, $0, $1, UInt32(RENAME_EXCL)) } }
            throw ok
        case 19: // readlink
            var b = [CChar](repeating: 0, count: 4097)
            let n = try at(try p.string()) { Int32(readlinkat($0, $1, &b, 4096)) }
            let t = String(decoding: b.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            out.packet { $0.writeInteger(UInt8(104)); $0.writeInteger(id); $0.writeInteger(UInt32(1)); $0.string(t); $0.string(t); $0.writeInteger(UInt32(0)) }
        case 200: // extensions
            switch try p.string() {
            case "posix-rename@openssh.com":
                let from = try p.string(), to = try p.string()
                try change(from) { d, n in try self.at(to) { renameat(d, n, $0, $1) } }
                throw ok
            case "statvfs@openssh.com":
                var v = statvfs()
                guard statvfs(root, &v) == 0 else { throw last() }
                out.packet {
                    $0.writeInteger(UInt8(201)); $0.writeInteger(id)
                    for x in [UInt64(v.f_bsize), UInt64(v.f_frsize), UInt64(v.f_blocks), UInt64(v.f_bfree), UInt64(v.f_bavail), UInt64(v.f_files), UInt64(v.f_ffree), UInt64(v.f_favail), 0, readOnly ? 1 : 0, 255] { $0.writeInteger(x) }
                }
            case "fsync@openssh.com":
                guard case .file(let fd, _)? = handles[try p.handle()] else { throw Self.bad }
                guard fsync(fd) == 0 else { throw last() }
                throw ok
            default: throw Fail(code: 8, text: "unsupported")
            }
        default: throw Fail(code: 8, text: "unsupported") // creating symbolic links included
        }
    }

    private func give(_ h: Handle, _ id: UInt32, _ out: inout ByteBuffer) {
        let n = next
        next &+= 1
        handles[n] = h
        out.packet { $0.writeInteger(UInt8(102)); $0.writeInteger(id); $0.writeInteger(UInt32(4)); $0.writeInteger(n) }
    }

    // MARK: files

    /// A path relative to the folder, without empty parts, "." and "..".
    private func clean(_ p: String) throws -> String {
        var out: [Substring] = []
        guard !p.utf8.contains(0) else { throw Self.bad }
        for c in p.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { _ = out.popLast() } else { out.append(c) }
        }
        return out.joined(separator: "/")
    }

    private func directory(_ rel: String) throws -> Int32 {
        let fd = open(rel.isEmpty ? root : root + "/" + rel, O_RDONLY | O_DIRECTORY | O_CLOEXEC | Self.noFollowAny)
        guard fd >= 0 else { throw last() }
        return fd
    }

    /// Runs a system call on the parent directory and the last name.
    @discardableResult
    private func at(_ path: String, _ call: (Int32, String) throws -> Int32) throws -> Int32 {
        let c = try clean(path)
        let cut = c.lastIndex(of: "/")
        let fd = try directory(cut.map { String(c[..<$0]) } ?? "")
        defer { close(fd) }
        let r = try call(fd, c.isEmpty ? "." : cut.map { String(c[c.index(after: $0)...]) } ?? c)
        guard r >= 0 else { throw last() }
        return r
    }
    private func change(_ path: String, _ call: (Int32, String) throws -> Int32) throws {
        if readOnly { throw Self.denied }
        guard try !clean(path).isEmpty else { throw Self.denied }
        try at(path, call)
    }
    private func info(_ path: String) throws -> stat {
        var st = stat()
        _ = try at(path) { fstatat($0, $1, &st, AT_SYMLINK_NOFOLLOW) }
        return st
    }
    private static func times(_ t: (UInt32, UInt32), _ call: (UnsafePointer<timespec>) -> Int32) -> Int32 {
        [timespec(tv_sec: Int(t.0), tv_nsec: 0), timespec(tv_sec: Int(t.1), tv_nsec: 0)].withUnsafeBufferPointer { call($0.baseAddress!) }
    }
}

private struct Attrs { var size: UInt64?, perm: UInt32?, times: (UInt32, UInt32)? }

private extension ByteBuffer {
    struct Short: Error {}
    mutating func u32() throws -> UInt32 { guard let v = readInteger(as: UInt32.self) else { throw Short() }; return v }
    mutating func u64() throws -> UInt64 { guard let v = readInteger(as: UInt64.self) else { throw Short() }; return v }
    mutating func string() throws -> String { let n = try u32(); guard let s = readString(length: Int(n)) else { throw Short() }; return s }
    mutating func handle() throws -> UInt32 { guard try u32() == 4 else { throw Short() }; return try u32() }
    mutating func attrs() throws -> Attrs {
        var a = Attrs()
        let f = try u32()
        if f & 1 != 0 { a.size = try u64() }
        if f & 2 != 0 { _ = try u64() } // owner: always the user of this device
        if f & 4 != 0 { a.perm = try u32() }
        if f & 8 != 0 { a.times = (try u32(), try u32()) }
        return a
    }
    mutating func string(_ s: String) { writeInteger(UInt32(s.utf8.count)); writeString(s) }
    mutating func attrs(_ s: stat) {
        writeInteger(UInt32(1 | 2 | 4 | 8))
        writeInteger(UInt64(max(0, s.st_size))); writeInteger(UInt32(0)); writeInteger(UInt32(0)); writeInteger(UInt32(s.st_mode))
        writeInteger(UInt32(clamping: s.st_atimespec.tv_sec)); writeInteger(UInt32(clamping: s.st_mtimespec.tv_sec))
    }
    mutating func packet(_ fill: (inout ByteBuffer) -> Void) {
        let i = writerIndex
        writeInteger(UInt32(0))
        fill(&self)
        setInteger(UInt32(writerIndex - i - 4), at: i)
    }
}
