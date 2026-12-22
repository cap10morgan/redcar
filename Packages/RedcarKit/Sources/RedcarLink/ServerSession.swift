import Foundation
import RedcarModel
import Synchronization

/// One connected device: its commands in, updates and answers out.
final class ServerSession: Sendable {
    private let channel: LinkChannel
    private let client: any HostClient
    private let ledger: CommandLedger
    private let hostName: String
    private let limits: LinkServer.Limits
    private let outbox: Outbox
    /// Commands not answered yet.
    private let open = Mutex<[UUID: Task<Void, Never>?]>([:])

    init(channel: LinkChannel, client: any HostClient, ledger: CommandLedger, hostName: String, limits: LinkServer.Limits) {
        self.channel = channel
        self.client = client
        self.ledger = ledger
        self.hostName = hostName
        self.limits = limits
        outbox = Outbox(limits: limits.outbox)
    }

    /// Returns when the connection ends, for whatever reason.
    func run() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [self] in while let frame = try? await outbox.next(), (try? await channel.send(frame)) != nil {} }
            group.addTask { [self] in
                for await update in await client.updates() {
                    guard (try? outbox.send(update)) != nil else { return }
                }
            }
            group.addTask { [self] in
                // Something that isn't a message means a broken or hostile peer. Hang up.
                while let frame = try? await channel.receive(), let message = try? Wire.decode(DeviceMessage.self, from: frame) { handle(message) }
            }
            group.addTask { [self] in
                while !Task.isCancelled, channel.lastHeard.duration(to: .now) < limits.silence { try? await Task.sleep(for: limits.silence / 4) }
            }
            await group.next()
            channel.close()
            outbox.close()
            group.cancelAll()
        }
        // Nobody is left to read these answers. What changes something still runs to its end in
        // the ledger, where the device can ask for the outcome when it is back.
        for task in open.withLock({ open in defer { open = [:] }; return Array(open.values) }) { task?.cancel() }
    }

    private func handle(_ message: DeviceMessage) {
        switch message {
        case .ping: answer(.pong)
        case .command(let id, let command): start(command, id: id)
        case .cancel(let id):
            ledger.cancel(id)
            open.withLock { $0[id] ?? nil }?.cancel()
        }
    }

    private func start(_ command: HostCommand, id: UUID) {
        // The engine refuses these too. Checking here as well means that a mistake there can't
        // let a phone change who may connect.
        guard !command.isForHostOnly else { return answer(.failure(id, "Only \(hostName) itself can change this.")) }
        let hasRoom = open.withLock { open in
            guard open.count < limits.openCommands else { return false }
            open.updateValue(nil, forKey: id)
            return true
        }
        guard hasRoom else { return answer(.failure(id, "\(hostName) is still busy with your last requests. Try again in a moment.")) }
        let task: Task<Void, Never>
        if command.isRepeatable {
            guard !ledger.isClosed else { return }
            task = Task.immediate { [self] in finish(id, with: await perform(command, id: id)) }
        } else {
            guard let entry = ledger.entry(for: id, work: { [self] in await perform(command, id: id) }) else { return }
            task = Task { [self] in
                if let message = try? await entry.answer.value() { finish(id, with: message) }
            }
        }
        // Unless it is finished already, or the connection has ended.
        let isOpen = open.withLock { open in
            guard open.keys.contains(id) else { return false }
            open.updateValue(task, forKey: id)
            return true
        }
        if !isOpen { task.cancel() }
    }

    private func perform(_ command: HostCommand, id: UUID) async -> HostMessage {
        do { return .result(id, try await client.perform(command)) } catch {
            return .failure(id, error is CancellationError ? "It was cancelled." : error.localizedDescription)
        }
    }

    private func finish(_ id: UUID, with message: HostMessage) {
        guard open.withLock({ $0.removeValue(forKey: id) }) != nil else { return }
        answer(message)
    }

    private func answer(_ message: HostMessage) {
        do {
            try outbox.answer(message)
        } catch {
            if case .result(let id, _) = message { try? outbox.answer(.failure(id, error as? LinkError == .frameTooLarge ? "That is too large to show here. Look at it on \(hostName)." : "\(hostName) couldn’t send its answer.")) }
        }
    }
}
