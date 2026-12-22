import CryptoKit
import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// Runs commands on a machine as root. Connections are shared, and the route (direct or Tor) is chosen by the Router.
public struct SSH: Sendable {
    let machine: Machine
    let lane: String

    /// Long-lived work (shared folders, the Finder disk) goes in a lane of its own, so a stuck command cannot take it down.
    public init?(_ m: Machine, lane: String = "main") {
        guard m.ip != nil, m.hostKey != nil else { return nil }
        machine = m; self.lane = lane
    }

    public struct Result: Sendable { public let code: Int32; public let out: String; public let err: String }

    public func open(_ command: String) async throws -> SSHStream { try await SSHPool.shared.open(machine, lane, command) }

    /// Never throws for network trouble: code 255 and the reason in `err`, as the ssh command does.
    public func run(_ command: String, stdin: Data? = nil, timeout: TimeInterval = 60) async throws -> Result {
        do {
            return try await limit(timeout) {
                let s = try await open(command)
                return try await withTaskCancellationHandler {
                    async let send: Void = {
                        // The command may finish without reading everything; its exit status tells what happened.
                        if let stdin { try? await s.write(stdin) }
                        await s.closeInput()
                    }()
                    var out = Data()
                    for try await b in s.output { out.append(contentsOf: b.readableBytesView) }
                    _ = await send
                    return Result(code: Int32(s.exitCode ?? 255), out: String(decoding: out, as: UTF8.self), err: s.exitCode == nil ? L("the connection was lost", "связь прервалась") : s.errorText)
                } onCancel: { s.close() }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if error is TimeoutError { await SSHPool.shared.drop(machine, lane) }
            return Result(code: 255, out: "", err: error.localizedDescription)
        }
    }

    public func check(_ command: String, stdin: Data? = nil, timeout: TimeInterval = 60) async throws -> String {
        let r = try await run(command, stdin: stdin, timeout: timeout)
        guard r.code == 0 else { throw DeckError(L("Server: \(r.err.isEmpty ? "code \(r.code)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines))", "Сервер: \(r.err.isEmpty ? "код \(r.code)" : r.err.trimmingCharacters(in: .whitespacesAndNewlines))")) }
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// For the ssh command in Terminal.
    public static func knownHosts(_ m: Machine) throws -> URL {
        let f = Paths.base.appendingPathComponent("known_hosts_\(m.ip ?? "")")
        let name = Router.sshPort == 22 ? m.ip ?? "" : "[\(m.ip ?? "")]:\(Router.sshPort)"
        try "\(name) \(m.hostKey ?? "")\n".write(to: f, atomically: true, encoding: .utf8)
        return f
    }
}

/// The port is open, but the SSH handshake never finishes. A booting server does not behave like this; a filter on the way does.
struct StallError: LocalizedError { var errorDescription: String? { L("the connection opens, but the server's answers do not arrive: it looks blocked on the way", "соединение открывается, но ответы сервера не доходят: похоже на блокировку по пути") } }
struct TimeoutError: LocalizedError { var errorDescription: String? { L("the server did not answer in time", "сервер не ответил вовремя") } }

func limit<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await work() }
        g.addTask { try await Task.sleep(for: .seconds(seconds)); throw TimeoutError() }
        defer { g.cancelAll() }
        return try await g.next()!
    }
}

/// One running command.
public final class SSHStream: @unchecked Sendable {
    public let output: AsyncThrowingStream<ByteBuffer, Error>
    fileprivate let feed: AsyncThrowingStream<ByteBuffer, Error>.Continuation
    fileprivate var channel: Channel!
    private let lock = NSLock()
    private var code: Int?, err = Data()

    init() { (output, feed) = AsyncThrowingStream.makeStream() }
    public var exitCode: Int? { lock.withLock { code } }
    public var errorText: String { lock.withLock { String(decoding: err, as: UTF8.self) } }
    fileprivate func exited(_ c: Int) { lock.withLock { code = c } }
    fileprivate func complained(_ b: ByteBuffer) { lock.withLock { if err.count < 64 << 10 { err.append(contentsOf: b.readableBytesView) } } }

    /// Returns when the data has gone out, so a slow line slows the sender down instead of filling the memory.
    public func write(_ d: Data) async throws {
        var rest = d[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            try await channel.writeAndFlush(ByteBuffer(bytes: rest.prefix(256 << 10)))
            rest = rest.dropFirst(256 << 10)
        }
    }
    public func write(_ b: ByteBuffer) async throws { try await channel.writeAndFlush(b) }
    public func closeInput() async { try? await channel.close(mode: .output) }
    public func close() { channel.close(promise: nil) }
}

private final class CommandHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData
    let command: String, stream: SSHStream
    init(_ c: String, _ s: SSHStream) { command = c; stream = s }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false), promise: nil)
        context.fireChannelActive()
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .byteBuffer(let b) = d.data else { return }
        if d.type == .channel { stream.feed.yield(b) } else { stream.complained(b) }
    }
    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let e = event as? SSHChannelRequestEvent.ExitStatus { stream.exited(e.exitStatus) }
        if let e = event as? SSHChannelRequestEvent.ExitSignal { stream.exited(128); stream.complained(ByteBuffer(string: e.signalName)) }
    }
    func channelInactive(context: ChannelHandlerContext) { stream.feed.finish(); context.fireChannelInactive() }
    func errorCaught(context: ChannelHandlerContext, error: Error) { stream.feed.finish(throwing: error); context.close(promise: nil) }
}

// MARK: connections

private struct Auth: NIOSSHClientUserAuthenticationDelegate {
    final class Once: @unchecked Sendable { var used = false }
    let key: NIOSSHPrivateKey
    let once = Once()
    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise p: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        guard availableMethods.contains(.publicKey), !once.used else { return p.fail(DeckError(L("The server did not accept this device's SSH key", "Сервер не принял ключ SSH этого устройства"))) }
        once.used = true
        p.succeed(.init(username: "root", serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

/// The host key is generated on this device and handed to the droplet at creation, so the very first connection is already verified.
private struct HostKey: NIOSSHClientServerAuthenticationDelegate {
    let expected: String
    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise p: EventLoopPromise<Void>) {
        let got = String(openSSHPublicKey: hostKey).split(separator: " ").prefix(2).joined(separator: " ")
        got == expected ? p.succeed(()) : p.fail(DeckError(L("The server key does not match the saved one. The connection was closed: this may be an impersonation attempt.", "Ключ сервера не совпал с сохранённым. Соединение разорвано: это может быть подмена.")))
    }
}

private final class ErrorCatcher: ChannelInboundHandler {
    typealias InboundIn = Any
    var ready: EventLoopPromise<Void>?
    var first: Error?
    init(_ p: EventLoopPromise<Void>) { ready = p }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { ready?.succeed(()); ready = nil }
        context.fireUserInboundEventTriggered(event)
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        first = first ?? error
        ready?.fail(error); ready = nil
        context.close(promise: nil)
    }
    func channelInactive(context: ChannelHandlerContext) {
        ready?.fail(first ?? DeckError(L("the server closed the connection", "сервер закрыл соединение"))); ready = nil
        context.fireChannelInactive()
    }
}

actor SSHPool {
    static let shared = SSHPool()
    private struct Key: Hashable { let id: UUID; let lane: String }
    private var live: [Key: (route: Router.Route, task: Task<Channel, Error>)] = [:]

    func open(_ m: Machine, _ lane: String, _ command: String) async throws -> SSHStream {
        let route = try await Router.shared.route(m)
        let k = Key(id: m.id, lane: lane)
        let reused = live[k]?.route == route
        do { return try await exec(try await connect(m, k, route), command) } catch {
            try Task.checkCancellation()
            drop(m, lane)
            // A connection that has been idle may turn out to be dead; a fresh one has already told the truth.
            guard reused else { await Router.shared.failed(m, route, stalled: error is StallError); throw error }
            return try await exec(try await connect(m, k, route), command)
        }
    }

    func drop(_ m: Machine, _ lane: String? = nil) {
        for (k, v) in live where k.id == m.id && (lane == nil || k.lane == lane) {
            live[k] = nil
            Task { try? await v.task.value.close() }
        }
    }

    func dropAll() {
        for v in live.values { Task { try? await v.task.value.close() } }
        live = [:]
    }

    private func connect(_ m: Machine, _ k: Key, _ route: Router.Route) async throws -> Channel {
        if let c = live[k] {
            if c.route == route, let ch = try? await c.task.value, ch.isActive { return ch }
            if live[k]?.task == c.task { live[k] = nil; Task { try? await c.task.value.close() } }
        }
        if let c = live[k] { return try await c.task.value } // someone else has just started a new one
        let t = Task { try await Self.dial(m, route) }
        live[k] = (route, t)
        return try await t.value
    }

    private static func dial(_ m: Machine, _ route: Router.Route) async throws -> Channel {
        let (host, port) = try await Router.shared.endpoint(m, Router.sshPort, service: 22, route)
        let key = NIOSSHPrivateKey(ed25519Key: try SSHKey.load(for: m).key), expected = m.hostKey ?? ""
        let group = MultiThreadedEventLoopGroup.singleton
        let loop = group.next()
        let ready = loop.makePromise(of: Void.self)
        let ch: Channel
        do {
            ch = try await ClientBootstrap(group: loop)
                .connectTimeout(.seconds(10))
                .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
                .channelOption(ChannelOptions.tcpOption(.tcp_nodelay), value: 1)
                .channelInitializer { c in
                    c.eventLoop.makeCompletedFuture {
                        let h = NIOSSHHandler(role: .client(.init(userAuthDelegate: Auth(key: key), serverAuthDelegate: HostKey(expected: expected))), allocator: c.allocator, inboundChildChannelInitializer: nil)
                        try c.pipeline.syncOperations.addHandlers(h, ErrorCatcher(ready))
                    }
                }
                .connect(host: host, port: port).get()
        } catch { ready.fail(error); throw DeckError(L("no connection to \(m.ip ?? host): \(short(error))", "нет связи с \(m.ip ?? host): \(short(error))")) }
        // NIOSSHHandler keeps the end of the connection to itself, so without this a server that goes silent would be waited for forever.
        ch.closeFuture.whenComplete { _ in ready.fail(DeckError(L("the server closed the connection", "сервер закрыл соединение"))) }
        let late = loop.scheduleTask(in: .seconds(route == .direct ? 15 : 60)) { ready.fail(StallError()); ch.close(promise: nil) }
        defer { late.cancel() }
        do { try await ready.futureResult.get() } catch let e as DeckError where route == .direct { throw e } catch let e as StallError where route == .direct { throw e } catch {
            let why = (error as? DeckError)?.text ?? short(error)
            throw DeckError(route == .direct ? "SSH: \(why)" : L("the server did not answer over Tor (\(why))", "через Tor сервер не ответил (\(why))"))
        }
        return ch
    }

    private static func short(_ e: Error) -> String {
        if let e = e as? NIOConnectionError { return e.connectionErrors.first.map { short($0.error) } ?? L("address not found", "адрес не найден") }
        if let e = e as? ChannelError, case .connectTimeout = e { return L("timed out", "время ожидания вышло") }
        if let e = e as? IOError { return String(cString: strerror(e.errnoCode)) }
        return e.localizedDescription
    }

    private func exec(_ conn: Channel, _ command: String) async throws -> SSHStream {
        let s = SSHStream()
        let p = conn.eventLoop.makePromise(of: Channel.self)
        conn.eventLoop.execute {
            do {
                try conn.pipeline.syncOperations.handler(type: NIOSSHHandler.self).createChannel(p, channelType: .session) { c, _ in
                    c.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMapThrowing { try c.pipeline.syncOperations.addHandler(CommandHandler(command, s)) }
                }
            } catch { p.fail(error) }
        }
        let late = conn.eventLoop.scheduleTask(in: .seconds(45)) { p.fail(TimeoutError()) }
        s.channel = try await p.futureResult.get()
        late.cancel()
        return s
    }
}
