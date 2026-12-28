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

    func askPermission() async -> String? {
        nil
    }

    func startWatchApp() async -> WatchMessage? {
        starts += 1
        await startGate?.wait()
        return refusal
    }

    func send(_ rate: Int, taken: Date) {
        onMessage?(.reading(HeartReading(beatsPerMinute: rate, taken: taken)))
    }
}
