import dnssd
import Foundation
import Network
import Synchronization

/// Tells the local network where a listener is.
///
/// It doesn't use `NWListener.service`, because a listener that isn't allowed to announce itself
/// fails as a whole and stops taking connections by address too (seen on macOS 27.3).
struct Announcement: Sendable {
    var type: String
    var name: String
    var key: Fingerprint

    /// Keeps trying until the task is cancelled: the person may allow it at any time, and the
    /// system doesn't say when. `report` hears after each try whether other devices can see it.
    static func keepTrying(every pause: Duration = .seconds(5), _ register: @escaping @Sendable () -> AsyncStream<Bool>, report: @escaping @Sendable (Bool) -> Void) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                for await isAnnounced in register() {
                    report(isAnnounced)
                    if !isAnnounced { break }
                }
                try? await Task.sleep(for: pause)
            }
        }
    }

    /// Announces it for as long as the stream is read. False means that this try is over.
    func register(port: UInt16, loopbackOnly: Bool) -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let queue = DispatchQueue(label: "redcar.link.announcement")
            let answers = Unmanaged.passRetained(Answers(continuation))
            let record = NWTXTRecord([MacFinder.keyHint: MacFinder.hint(for: key)]).data
            let interface = loopbackOnly ? if_nametoindex("lo0") : 0
            var made: DNSServiceRef?
            var error = record.withUnsafeBytes { bytes in
                DNSServiceRegister(&made, 0, interface, serviceName, type, nil, nil, port.bigEndian, UInt16(bytes.count), bytes.baseAddress, { _, flags, error, _, _, _, context in
                    guard let context else { return }
                    // Without the flag, the name was lost to another device.
                    Unmanaged<Answers>.fromOpaque(context).takeUnretainedValue().add(error == kDNSServiceErr_NoError && flags & kDNSServiceFlagsAdd != 0)
                }, answers.toOpaque())
            }
            if error == kDNSServiceErr_NoError { error = DNSServiceSetDispatchQueue(made, queue) }
            nonisolated(unsafe) let service = made
            continuation.onTermination = { _ in
                // On its queue, so that no answer can arrive after `answers` is gone.
                queue.async {
                    if let service { DNSServiceRefDeallocate(service) }
                    answers.release()
                }
            }
            guard error == kDNSServiceErr_NoError else {
                continuation.yield(false)
                return
            }
            // While macOS asks the person, there may be no answer at all.
            queue.asyncAfter(deadline: .now() + 5) { [weak kept = answers.takeUnretainedValue()] in
                kept?.giveUpIfNone()
            }
        }
    }

    /// Bonjour names have room for 63 bytes.
    private var serviceName: String {
        var short = Pairing.displayName(name)
        while short.utf8.count > 63 { short.removeLast() }
        return short
    }

    private final class Answers: Sendable {
        private let continuation: AsyncStream<Bool>.Continuation
        private let hasAny = Mutex(false)
        init(_ continuation: AsyncStream<Bool>.Continuation) { self.continuation = continuation }

        func add(_ isAnnounced: Bool) {
            hasAny.withLock { $0 = true }
            continuation.yield(isAnnounced)
        }

        func giveUpIfNone() { if !hasAny.withLock({ $0 }) { continuation.yield(false) } }
    }
}
