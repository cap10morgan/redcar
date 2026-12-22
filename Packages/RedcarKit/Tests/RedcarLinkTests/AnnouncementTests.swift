import Foundation
import Network
@testable import RedcarLink
import Synchronization
import Testing

/// Announces only within this Mac, which needs nobody's permission.
@Suite(.timeLimit(.minutes(1)))
struct AnnouncementTests {
    @Test func itKeepsTryingUntilItIsAllowedAndWhenItIsLost() async {
        // Refused twice, then allowed, then taken away and allowed again.
        let tries = Mutex<[[Bool]]>([[false], [false], [true, false], [true]])
        let reports = Log<Bool>()
        let task = Announcement.keepTrying(every: .milliseconds(5), {
            AsyncStream { continuation in
                for answer in tries.withLock({ $0.isEmpty ? [] : $0.removeFirst() }) { continuation.yield(answer) }
            }
        }, report: { reports.add($0) })
        await eventually("it is announced again") { reports.all.count == 5 }
        #expect(reports.all == [false, false, true, false, true])
        task.cancel()
        await task.value
    }

    @Test func aRefusedAnnouncementLeavesTheMacReachableByAddress() async throws {
        let (listening, reports) = try await listen(type: "not a service type")
        defer { listening.stop() }
        await eventually("it says so") { reports.all.first == false }
        let connection = NWConnection(to: local(listening.port), using: .tcp)
        defer { connection.cancel() }
        let connected = Promise<Void>()
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: connected.finish(.success(()))
            case .waiting(let error), .failed(let error): connected.finish(.failure(error))
            default: break
            }
        }
        connection.start(queue: DispatchQueue(label: "test.client"))
        try await connected.value()
    }

    @Test func anAllowedAnnouncementIsReported() async throws {
        let (listening, reports) = try await listen(type: "_redcar-test._tcp")
        defer { listening.stop() }
        await eventually("it is announced") { reports.all.first == true }
    }

    private func listen(type: String) async throws -> (Listening, Log<Bool>) {
        let reports = Log<Bool>()
        let listening = try await Listening.start(
            ports: [], announcement: Announcement(type: type, name: "Studio", key: DeviceIdentity().fingerprint), loopbackOnly: true,
            queue: DispatchQueue(label: "test.listener"), parameters: { .tcp }, accept: { $0.cancel() },
            announced: { reports.add($0) }, failed: { _ in }
        )
        return (listening, reports)
    }

    @Test func lookingThatDoesNotWorkIsSaid() async {
        let findings = Mutex(MacFinder.Findings())
        let finder = MacFinder(own: nil, types: ["not a service type"]) { new in findings.withLock { $0 = new } }
        finder.start()
        await eventually("it says so") { findings.withLock { $0.problem != nil } }
        finder.stop()
        #expect(findings.withLock { $0.problem == nil }, "nobody is looking any more")
    }
}
