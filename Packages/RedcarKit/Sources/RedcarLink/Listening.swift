import Foundation
import Network

/// A running listener and the port it got.
struct Listening: Sendable {
    let listener: NWListener
    let port: UInt16
    private let announcing: Task<Void, Never>?

    /// Tries `ports` in order, then any free one. `announced` hears whether other devices can see
    /// it, again and again. `failed` is called if it stops working later.
    static func start(
        ports: [UInt16],
        announcement: Announcement?,
        loopbackOnly: Bool,
        queue: DispatchQueue,
        parameters: () throws -> NWParameters,
        accept: @escaping @Sendable (NWConnection) -> Void,
        announced: @escaping @Sendable (Bool) -> Void = { _ in },
        failed: @escaping @Sendable (LinkError) -> Void
    ) async throws -> Listening {
        var candidates = ports.compactMap(NWEndpoint.Port.init(rawValue:)) + [.any]
        while let port = candidates.first {
            let parameters = try parameters()
            // Without this a restart within a minute would find the port still taken by itself.
            parameters.allowLocalEndpointReuse = true
            if loopbackOnly { parameters.requiredInterfaceType = .loopback }
            // Two listeners may be allowed to share a port, and then connections go to either.
            if port != .any, try await staysTaken(port.rawValue) {
                candidates.removeFirst()
                continue
            }
            let listener = try NWListener(using: parameters, on: port)
            listener.newConnectionHandler = accept
            let started = Promise<UInt16>()
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: started.finish(.success(listener?.port?.rawValue ?? 0))
                case .failed(let error):
                    if started.isFinished { failed(LinkError(error)) } else { started.finish(.failure(error)) }
                // Once started, waiting is not the end: those who are connected still are.
                case .waiting(let error): started.finish(.failure(error))
                case .cancelled: started.finish(.failure(LinkError.closed))
                default: break
                }
            }
            listener.start(queue: queue)
            do {
                let port = try await started.value()
                let announcing = announcement.map { announcement in
                    Announcement.keepTrying({ announcement.register(port: port, loopbackOnly: loopbackOnly) }, report: announced)
                }
                return Listening(listener: listener, port: port, announcing: announcing)
            } catch {
                listener.cancel()
                if error is CancellationError { throw error }
                if port == .any { throw LinkError(error) }
                candidates.removeFirst()
            }
        }
        throw LinkError.closed
    }

    func stop() {
        announcing?.cancel()
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
    }

    /// Our own listener, stopped a moment ago, lets go of its port a little later.
    private static func staysTaken(_ port: UInt16) async throws -> Bool {
        for _ in 0..<10 {
            if !isTaken(port) { return false }
            try await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Whether anything on this Mac listens on `port`, found by binding it without sharing.
    static func isTaken(_ port: UInt16) -> Bool {
        let socket = socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        // Lets the bind pass over connections that are only waiting to time out, not listeners.
        var yes: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_ANY
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } != 0
    }
}
