import CMGCore

/// The question on the watch. The test taps.
@MainActor
final class FakeOwnerPrompt: OwnerPrompt {
    var isAllowed = true
    private(set) var questions = 0
    private var waiting: AsyncStream<Bool>.Continuation?

    /// True while the question is on the screen.
    var isShown: Bool { waiting != nil }

    func ask() async -> Bool? {
        questions += 1
        let (taps, continuation) = AsyncStream.makeStream(of: Bool.self)
        waiting = continuation
        defer { waiting = nil }
        for await tap in taps {
            return tap
        }
        return nil
    }

    func tap(_ isOwner: Bool) {
        waiting?.yield(isOwner)
    }
}
