import CMGCore

/// The question on the watch. The test taps.
@MainActor
final class FakeOwnerPrompt: OwnerPrompt {
    var isAllowed = true
    private(set) var questions = 0
    /// The seconds that the last question waited before it came.
    private(set) var waited: Int?
    private var waiting: AsyncStream<Bool>.Continuation?

    /// True while the question is on the screen.
    var isShown: Bool { waiting != nil }

    func ask(after seconds: Int) async -> Bool? {
        questions += 1
        waited = seconds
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
