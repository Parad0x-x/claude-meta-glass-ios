import Foundation

/// What the phone knows about the watch.
public struct WatchState: Sendable, Equatable {
    public var isPaired: Bool
    /// A watch was paired at some time. Without it the owner has no watch, and that is not a problem to talk about.
    public var wasPaired: Bool
    public var isInstalled: Bool
    /// Health is allowed on the phone. The watch has its own permission, and only a measurement can tell about that one.
    public var isAllowed: Bool
    /// The phone app is not on the screen. Then iOS does not let it start the watch app (ADR 0071).
    public var needsTap: Bool

    public init(isPaired: Bool, wasPaired: Bool, isInstalled: Bool, isAllowed: Bool, needsTap: Bool = false) {
        self.isPaired = isPaired
        self.wasPaired = wasPaired
        self.isInstalled = isInstalled
        self.isAllowed = isAllowed
        self.needsTap = needsTap
    }

    public var problem: WatchProblem? {
        if !isPaired { return .notPaired }
        if !isInstalled { return .notInstalled }
        return isAllowed ? nil : .permission
    }
}

/// The way to the watch app. The app target has the real one, with HealthKit and WatchConnectivity.
@MainActor
public protocol WatchLink: AnyObject {
    /// Nil until iOS has told about the watch.
    var state: WatchState? { get }
    /// Called with everything the watch app sends.
    var onMessage: (@MainActor (WatchMessage) -> Void)? { get set }

    /// Asks for Health on the phone. iOS shows its sheet only once. Returns what went wrong, for the screen.
    func askPermission() async -> String?

    /// Starts the watch app, which then measures. Returns why iOS refused, or nil when the watch app started.
    /// It may never return, for example when the watch is switched off.
    func startWatchApp() async -> WatchMessage?

    /// Shows a notification with the button "Measure". On the watch the tap opens the watch app, which measures by itself, and this
    /// goes on waiting. Returns true after a tap on the phone, when the phone app is on the screen, and false when iOS shows no
    /// notification. It takes the notification away when its task is cancelled.
    func askForTap() async -> Bool
}

/// Gets heart rates from the watch for the questions of the user (ADR 0064).
@MainActor
public final class WatchHeart {
    /// A question carries a reading that is not older, in seconds.
    static let heldFor: TimeInterval = 60
    /// The notification that asks for a tap on the watch. The watch app knows it by this name.
    public nonisolated static let notificationCategory = "heart"

    private enum Event: Sendable {
        case message(WatchMessage)
        case started
        case timeUp
    }

    private let link: any WatchLink
    private let clock: any TurnClock
    private let now: @MainActor () -> Date
    private var last: HeartReading?
    /// The measurements that wait. The one in Settings and the one of a question can run together.
    private var waiting: [UUID: AsyncStream<Event>.Continuation] = [:]

    public init(link: any WatchLink, clock: any TurnClock, now: @escaping @MainActor () -> Date = { Date() }) {
        self.link = link
        self.clock = clock
        self.now = now
        link.onMessage = { [weak self] in self?.receive($0) }
    }

    /// What a question says about the watch, or nil when there is no watch to talk about.
    public func report() -> TurnWatch? {
        guard let state = link.state, state.isPaired || state.wasPaired else {
            return nil
        }
        let now = now()
        return TurnWatch(problem: state.problem, needsTap: state.needsTap, held: last.flatMap { $0.age(at: now) <= Self.heldFor ? $0 : nil }, now: now)
    }

    /// Asks for Health on the phone. Returns what went wrong, for the screen.
    public func askPermission() async -> String? {
        await link.askPermission()
    }

    /// Starts the watch app and waits for its next reading. When iOS refuses the start, a tap does it (ADR 0071). It returns soon after the calling task is cancelled; the watch app
    /// then stops by itself.
    public func measure(within limit: Duration) async -> TurnWatch {
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        let id = UUID()
        waiting[id] = continuation
        // Not awaited and not cancelled: iOS may never answer it.
        func start() {
            Task { [link] in
                continuation.yield(await link.startWatchApp().map(Event.message) ?? .started)
            }
        }
        start()
        var asking: Task<Void, Never>?
        let timer = Task { [clock] in
            try await clock.sleep(for: limit)
            continuation.yield(.timeUp)
        }
        defer {
            timer.cancel()
            asking?.cancel()
            waiting[id] = nil
        }

        var failure = WatchFailure.unreachable
        var detail: String?
        for await event in events {
            switch event {
            case let .message(.reading(reading)):
                // One that was held up on its way is not from now.
                if reading.age(at: now()) <= HeartReading.freshFor {
                    return TurnWatch(measured: reading, now: now())
                }
            case let .message(.failure(.notWorn, reason)):
                // Not sure enough to give up. A reading that still comes counts.
                failure = .notWorn
                detail = reason
            case let .message(.failure(.unreachable, reason)) where asking == nil && link.state?.needsTap == true:
                failure = .noTap
                detail = reason
                asking = Task { [link] in
                    if await link.askForTap() {
                        start()
                    } else {
                        continuation.yield(.message(.failure(.noTap, detail: reason)))
                    }
                }
            case let .message(.failure(other, reason)):
                return TurnWatch(error: other, detail: reason)
            case .started, .message(.measuring):
                if failure == .unreachable || failure == .noTap { failure = .timeout }
            case .timeUp:
                return TurnWatch(error: failure, detail: detail)
            }
        }
        // Cancelled, so nobody reads this.
        return TurnWatch(error: .failed, detail: nil)
    }

    private func receive(_ message: WatchMessage) {
        // Two messages can arrive in the wrong order.
        if case let .reading(reading) = message, reading.taken > last?.taken ?? .distantPast {
            last = reading
        }
        for continuation in waiting.values {
            continuation.yield(.message(message))
        }
    }
}
