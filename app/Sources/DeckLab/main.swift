import CryptoKit
@testable import DeckCore
import NIOCore
import DeckTor
import Foundation

// DeckLab deploy <name> [edition] | enroll | password | reinstall | tools
let args = CommandLine.arguments.dropFirst()
setvbuf(stdout, nil, _IOLBF, 0)
do {
    let api = DigitalOcean(token: Keychain.token() ?? "")
    let d = Deployer(api: api, update: { m in
        try? MachineStore.save([m])
        print("## \(m.phase.rawValue)/\(m.step): \(m.message) ip=\(m.ip ?? "-") host=\(m.host ?? "-")")
    }, log: { _ in })
    switch args.first {
    case "catalog":
        let c = try await api.catalog()
        print(c.regions.map(\.slug), c.sizes.map { "\($0.slug) $\($0.price_monthly)" })
    case "deploy":
        let old = MachineStore.load().first
        let m = old ?? Machine(name: "parrot-lab", region: "fra1", size: "s-4vcpu-8gb", priceMonthly: 48, priceHourly: 0.07, edition: .hyprland, customDomain: ProcessInfo.processInfo.environment["PARROTDECK_DOMAIN"], timezone: "Europe/Moscow")
        let r = await d.run(m)
        exit(r.phase == .ready ? 0 : 1)
    case "reinstall":
        let r = await d.run(MachineStore.load()[0], reinstall: true)
        exit(r.phase == .ready ? 0 : 1)
    case "enroll": print(try await MachineAdmin(MachineStore.load()[0])!.enrollLink().absoluteString)
    case "password": print(try await MachineAdmin(MachineStore.load()[0])!.password())
    case "cuts": // through a proxy that breaks every connection at another byte: nothing may wait forever
        let ssh = SSH(MachineStore.load()[0])!
        for i in 0..<120 {
            let a = Date(), w = Task { try await Task.sleep(for: .seconds(25)); print("HANG at", i); exit(1) }
            let r = try await ssh.run("echo ok", timeout: 8)
            w.cancel()
            if Date().timeIntervalSince(a) > 6 || i % 20 == 0 || r.code == 0 { print(i, r.code, r.out.trimmingCharacters(in: .newlines), r.err, String(format: "%.1f s", Date().timeIntervalSince(a))) }
        }
    case "stall": // a server that greets and goes silent: every attempt must end and the next one must be made
        await Router.shared.set(.direct)
        let ssh = SSH(MachineStore.load()[0])!
        for i in 0..<3 {
            let a = Date(), w = Task { try await Task.sleep(for: .seconds(40)); print("HANG at", i); exit(1) }
            let r = try await ssh.run("true", timeout: 20)
            w.cancel()
            print(i, r.code, r.err, String(format: "%.1f s", Date().timeIntervalSince(a)))
        }
    case "ssh":
        let m = MachineStore.load()[0], s = SSH(m)!
        func t<T>(_ n: String, _ f: () async throws -> T) async rethrows -> T { let a = Date(); let r = try await f(); print(n, String(format: "%.2f s", Date().timeIntervalSince(a))); return r }
        print(try await t("first") { try await s.check("id -un; echo e >&2; exit 0") })
        let r = try await s.run("echo out; echo bad >&2; exit 7"); print(r)
        let big = Data((0..<(20 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        print(try await t("up 20M") { try await s.check("md5sum", stdin: big, timeout: 120) }, Insecure.MD5.hash(data: big))
        print(try await t("down 40M") { try await s.run("head -c 40000000 /dev/zero | tr '\\0' a", timeout: 120).out.utf8.count })
        await withTaskGroup(of: Void.self) { g in for i in 0..<8 { g.addTask { let r = try? await s.run("sleep 0.5; echo \(i)"); print(i, r?.out ?? "-") } } }
        print("timeout:", try await s.run("sleep 9", timeout: 1).err)
        print("after:", try await s.check("echo alive"))
        var w = m; w.hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGtpbmdrb25nAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"; w.id = UUID()
        print("wrong host key:", try await SSH(w)!.run("true").err)
    case "signin":
        let m = MachineStore.load()[0]
        for _ in 0..<2 { print(try await DeviceKey.signIn(m, try await Router.shared.route(m), deviceName: "Lab's Mac").map(\.name)) }
    case "share": // share <folder> [ro]
        var m = MachineStore.load()[0]
        var s = Share(name: "Проба ' x", bookmark: try URL(fileURLWithPath: Array(args)[1]).bookmarkData()); s.readOnly = args.contains("ro")
        m.shares = [s]
        await Shares.shared.observe { print("share", $1 ?? "off") }
        await Shares.shared.sync(m, on: true)
        _ = readLine()
        await Shares.shared.sync(m, on: false)
        try await Task.sleep(for: .seconds(2))
    case "jail":
        let s = try SFTPServer(folder: URL(fileURLWithPath: Array(args)[1]), readOnly: args.contains("ro"))
        for p in ["/под/файл й.txt", "/out", "/dirout/hosts", "/../../../../etc/hosts", "/под/../../../../etc/hosts", "/ff", "/new"] {
            var b = ByteBuffer(), o = ByteBuffer()
            b.writeInteger(UInt8(3)); b.writeInteger(UInt32(1)); b.writeInteger(UInt32(p.utf8.count)); b.writeString(p); b.writeInteger(UInt32(p == "/new" ? 10 : 1)); b.writeInteger(UInt32(0))
            s.reply(&b, &o)
            print(p, o.getInteger(at: 4, as: UInt8.self) == 102 ? "OPENED" : "refused")
        }
    case "route":
        let m = MachineStore.load()[0]
        let w = Task { for await s in await Tor.shared.states() { print("tor:", s) } }
        await Router.shared.setMachines([m])
        if args.contains("tor") { await Router.shared.set(.tor) } else { await Router.shared.set(.auto) }
        let t0 = Date(), r = try await Router.shared.route(m)
        print("route", r, String(format: "%.1f s", Date().timeIntervalSince(t0)))
        for _ in 0..<2 { let a = Date(); print(try await SSH(m)!.run("hostname"), String(format: "%.1f s", Date().timeIntervalSince(a))) }
        let a = Date()
        print(try await DeviceKey.signIn(m, r, deviceName: "Lab").map(\.name), String(format: "%.1f s", Date().timeIntervalSince(a)))
        print("rdp", try await Router.shared.rdp(m, r) ?? "direct")
        await Router.shared.set(.auto)
        if args.contains("stay") { try await Task.sleep(for: .seconds(600)) }
        w.cancel()
    case "onionkey": print(try OnionKey.load(for: MachineStore.load()[0]).publicBase32)
    case "disk":
        let m = MachineStore.load()[0]
        print(try await FinderDisk.shared.mount(m).path)
        _ = readLine()
        await FinderDisk.shared.unmountAll()
        print("off")
    case "pair":
        let (l, tag) = try await MachineAdmin(MachineStore.load()[0])!.pairingLink(for: "iPad")
        print(l.absoluteString.count, tag)
        let p = try Pairing.accept(l)
        print(p.name, p.host ?? "-", p.onion ?? "-", try await SSH(p)!.check("id -un"))
        try await MachineAdmin(MachineStore.load()[0])!.revoke(tag)
        var q = p; q.id = p.id
        await Router.shared.forget()
        print("shut:", try await SSH(q, lane: "again")!.run("true").err)
    case "tor":
        // tor <onion> <base64 key> <host> <port>: starts Tor through bridges and keeps a local port open to the service
        let a = Array(args), dir = Paths.base.appendingPathComponent("tor")
        let b = Bridges(file: dir.appendingPathComponent("bridges.json"))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = Task { for await s in await Tor.shared.states() { print("tor:", s) } }
        await Tor.shared.setServices([.init(onion: a[1], key: a[2], host: a[3])])
        let t0 = Date()
        let socks = try await Tor.shared.start(directory: dir, bridges: b)
        print("socks \(socks) in \(Int(Date().timeIntervalSince(t0))) s; saved bridges \(String(describing: await b.updated))")
        let f = try Forward(host: a[3], port: Int(a[4])!, socks: socks)
        print("forward \(try await f.start())")
        try await Task.sleep(for: .seconds(3600))
        w.cancel()
    default: print("usage: DeckLab catalog|deploy|reinstall|enroll|password")
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
