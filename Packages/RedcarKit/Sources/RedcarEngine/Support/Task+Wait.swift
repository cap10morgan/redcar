#if os(macOS)
extension Task where Success == Void, Failure == Never {
    /// Returns when the task is over, or after `limit` if it takes longer. The task goes on.
    func wait(atMost limit: Duration) async {
        let (over, end) = AsyncStream.makeStream(of: Never.self)
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: limit)
            end.finish()
        }
        Task<Void, Never> {
            await value
            end.finish()
        }
        for await _ in over {}
        timer.cancel()
    }
}
#endif
