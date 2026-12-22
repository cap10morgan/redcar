#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

/// Answers with canned JSON and remembers what it was asked.
final class StubClaude: ClaudeAnswering {
    struct Call: Sendable { var instructions: String; var prompt: String; var schema: String; var quality: ClaudeQuality }
    private let state: Mutex<(answers: [Result<String, HostError>], calls: [Call])>

    /// The last answer repeats.
    init(_ answers: Result<String, HostError>...) { state = Mutex((answers, [])) }

    var calls: [Call] { state.withLock { $0.calls } }

    func answer<T: Decodable & Sendable>(_ type: T.Type, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        try await answer(type, instructions: "", prompt: prompt, schema: schema, quality: quality)
    }

    func answer<T: Decodable & Sendable>(_ type: T.Type, instructions: String, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        let answer = state.withLock { state in
            state.calls.append(Call(instructions: instructions, prompt: prompt, schema: schema, quality: quality))
            return state.answers.count > 1 ? state.answers.removeFirst() : state.answers.first ?? .failure(HostError("No answer"))
        }
        return try JSONDecoder().decode(type, from: Data(answer.get().utf8))
    }
}

/// A Jira or GitHub whose lists the test sets.
final class StubSource: ItemSource {
    private struct State {
        var lists: [String: Result<FoundList, CheckFailure>] = [:]
        var checks: [[String]] = []
        var detailsFailure: CheckFailure?
        var interruption: (@MainActor @Sendable () -> Void)?
    }
    private let state = Mutex(State())

    var checks: [[String]] { state.withLock { $0.checks } }
    func set(_ query: String, _ ids: [String], account: String = "") {
        set(query, items: ids.map { FoundItem(id: $0, title: "Title \($0)", summary: "\($0) is ready") }, account: account)
    }
    func set(_ query: String, items: [FoundItem], account: String = "") { state.withLock { $0.lists[query] = .success(FoundList(items: items, account: account)) } }
    func fail(_ query: String, _ failure: CheckFailure) { state.withLock { $0.lists[query] = .failure(failure) } }
    func failDetails(_ failure: CheckFailure?) { state.withLock { $0.detailsFailure = failure } }
    /// Runs once, in the middle of the next check.
    func duringNextCheck(_ action: @escaping @MainActor @Sendable () -> Void) { state.withLock { $0.interruption = action } }

    func matches(_ queries: [String]) async -> [String: Result<FoundList, CheckFailure>] {
        let interruption = state.withLock { state in
            defer { state.interruption = nil }
            return state.interruption
        }
        await interruption?()
        return state.withLock { state in
            state.checks.append(queries.sorted())
            return state.lists.filter { queries.contains($0.key) }
        }
    }

    func addingDetails(to items: [FoundItem]) async throws -> [FoundItem] {
        if let failure = state.withLock({ $0.detailsFailure }) { throw failure }
        return items.map { var item = $0; item.fields["details"] = "About \($0.id)"; return item }
    }
}

/// Answers requests in order and remembers them.
final class StubHTTP: HTTPSending {
    struct Answer: Sendable {
        var status = 200
        var body = "{}"
        var headers: [String: String] = [:]
    }
    private let state: Mutex<(answer: @Sendable (URLRequest) throws -> Answer, requests: [URLRequest])>

    init(_ answer: @escaping @Sendable (URLRequest) throws -> Answer) { state = Mutex((answer, [])) }
    var requests: [URLRequest] { state.withLock { $0.requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let answer = try state.withLock { state in
            state.requests.append(request)
            return try state.answer(request)
        }
        let url = try #require(request.url)
        return (Data(answer.body.utf8), try #require(HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)))
    }
}

final class StubSecrets: SecretStoring {
    private let saved: Mutex<Data?>
    init(_ data: Data? = nil) { saved = Mutex(data) }
    static func signedIn() throws -> StubSecrets {
        StubSecrets(try JSONEncoder().encode(try JiraAccount(site: "acme", email: "me@example.com", token: "secret-token")))
    }
    func read() -> Data? { saved.withLock { $0 } }
    func save(_ secret: Data) { saved.withLock { $0 = secret } }
    func delete() { saved.withLock { $0 = nil } }
}

extension Shell.Output {
    static func printed(_ text: String, error: String = "", status: Int32 = 0) -> Self {
        Shell.Output(status: status, stdout: Data(text.utf8), stderr: Data(error.utf8))
    }
}

func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/triggers"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// Los Angeles, where the streetcars ran and clocks change in March and November.
let losAngeles: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
    return calendar
}()

func moment(_ text: String, in calendar: Calendar = losAngeles) throws -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return try #require(formatter.date(from: text))
}
#endif
