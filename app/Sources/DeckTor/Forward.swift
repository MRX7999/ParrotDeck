import Foundation
import Network

/// Listens on 127.0.0.1 and carries every connection through Tor to one fixed target.
/// SSH and RDP clients cannot speak SOCKS themselves, so they connect here.
public final class Forward: @unchecked Sendable {
    public let host: String, port: Int
    private let socks: Int
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tor-forward")
    public private(set) var localPort = 0
    private var live: Set<ObjectIdentifier> = []

    public init(host: String, port: Int, socks: Int) throws {
        self.host = host; self.port = port; self.socks = socks
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
    }

    public func start() async throws -> Int {
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        return try await withCheckedThrowingContinuation { c in
            var done = false
            listener.stateUpdateHandler = { [weak self] s in
                guard !done, let self else { return }
                switch s {
                case .ready: done = true; self.localPort = Int(self.listener.port?.rawValue ?? 0); c.resume(returning: self.localPort)
                case .failed(let e): done = true; c.resume(throwing: e)
                case .cancelled: done = true; c.resume(throwing: TorError(L("The local port is closed", "Локальный порт закрыт")))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public var alive: Bool { if case .ready = listener.state { return true } else { return false } }
    public func stop() { listener.cancel() }

    private func accept(_ a: NWConnection) {
        let b = NWConnection(host: "127.0.0.1", port: .init(integerLiteral: UInt16(socks)), using: .tcp)
        let end = { a.cancel(); b.cancel() }
        a.stateUpdateHandler = { if case .failed = $0 { end() } }
        b.stateUpdateHandler = { if case .failed = $0 { end() } }
        a.start(queue: queue)
        b.start(queue: queue)
        // SOCKS5: no authentication, CONNECT by name, so nothing is resolved on this device.
        let name = Array(host.utf8)
        b.send(content: Data([5, 1, 0]), completion: .contentProcessed { _ in })
        b.receive(minimumIncompleteLength: 2, maximumLength: 2) { d, _, _, _ in
            guard let d, Array(d) == [5, 0] else { return end() }
            b.send(content: Data([5, 1, 0, 3, UInt8(name.count)] + name + [UInt8(self.port >> 8), UInt8(self.port & 255)]), completion: .contentProcessed { _ in })
            b.receive(minimumIncompleteLength: 10, maximumLength: 10) { d, _, _, _ in // tor always answers with an IPv4 address here
                guard let d, d.count == 10, d[d.startIndex + 1] == 0 else { return end() }
                self.pipe(a, b, end)
                self.pipe(b, a, end)
            }
        }
    }

    private func pipe(_ from: NWConnection, _ to: NWConnection, _ end: @escaping () -> Void) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { d, _, eof, e in
            if let d, !d.isEmpty {
                to.send(content: d, completion: .contentProcessed { err in
                    if err != nil || e != nil { return end() }
                    if eof { to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in }) } else { self.pipe(from, to, end) }
                })
            } else if eof, e == nil {
                to.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            } else { end() }
        }
    }
}
