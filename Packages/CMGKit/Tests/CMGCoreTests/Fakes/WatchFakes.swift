import CMGCore
import Foundation

/// The wall clock of a test. It moves only when the test moves it.
@MainActor
final class TestDate {
    var now = Date(timeIntervalSince1970: 1_800_000_000)

    func ago(_ seconds: TimeInterval) -> Date {
        now.addingTimeInterval(-seconds)
    }
}

/// The watch as the phone sees it. The test sends what the watch app would send.
@MainActor
final class FakeWatchLink: WatchLink {
    static let ready = WatchState(isPaired: true, wasPaired: true, isInstalled: true, isAllowed: true)

    var state: WatchState? = ready
    var onMessage: (@MainActor (WatchMessage) -> Void)?
    /// What iOS answers to the start. The answer waits at the gate when there is one.
    var refusal: WatchMessage?
    var startGate: Gate?
    private(set) var starts = 0
    /// False: iOS shows no notification.
    var canAsk = true
    /// The notification that is shown. A tap on the phone answers it; one on the watch only sends a reading.
    private(set) var tap: AsyncStream<Bool>.Continuation?

    func askPermission() async -> String? {
        nil
    }

    func startWatchApp() async -> WatchMessage? {
        starts += 1
        await startGate?.wait()
        return refusal
    }

    func askForTap() async -> Bool {
        guard canAsk else {
            return false
        }
        let (taps, continuation) = AsyncStream.makeStream(of: Bool.self)
        tap = continuation
        defer { tap = nil }
        for await isTapped in taps {
            return isTapped
        }
        return false
    }

    func send(_ rate: Int, taken: Date) {
        onMessage?(.reading(HeartReading(beatsPerMinute: rate, taken: taken)))
    }
}
