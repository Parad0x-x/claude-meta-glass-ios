import Foundation
import Observation

/// The heart rate sensor of the watch. The watch app has the real one, with a workout session of HealthKit.
@MainActor
public protocol HeartSensor: AnyObject {
    /// False when the user has not allowed the workout session. watchOS does not tell if reading the heart rate is allowed.
    var isAllowed: Bool { get }
    var onReading: (@MainActor (HeartReading) -> Void)? { get set }
    /// Called with the reason when the sensor stops without `stop()`, for example because another app started a workout.
    var onEnded: (@MainActor (String) -> Void)? { get set }

    /// The newest reading that the watch has from after `date`, whatever app asked for it.
    func newest(since date: Date) async -> HeartReading?
    func start() throws
    func stop()

    /// Why the watch seems not to be worn, or nil when it is worn or nobody knows. It must not show anything to the user.
    func wristProblem() async -> String?
}

/// Measures in the watch app when the phone asks, and stops soon after (ADR 0064).
@MainActor
@Observable
public final class HeartMeter {
    public enum State: Sendable, Equatable {
        case idle
        case measuring
        case failed(WatchFailure)
    }

    /// The sensor stops this long after the last request. A second question comes soon or not at all.
    static let runsFor = Duration.seconds(60)
    /// A reading that the watch has already is used up to this age, in seconds. It is less than `HeartReading.freshFor`, because
    /// the phone checks the age again after the way there.
    static let knownFor: TimeInterval = 15

    public private(set) var state = State.idle
    public private(set) var last: HeartReading?

    @ObservationIgnored private let sensor: any HeartSensor
    @ObservationIgnored private let clock: any TurnClock
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let send: @MainActor (WatchMessage) -> Void
    @ObservationIgnored private var stopTimer: Task<Void, any Error>?

    public init(
        sensor: any HeartSensor,
        clock: any TurnClock,
        now: @escaping @MainActor () -> Date = { Date() },
        send: @escaping @MainActor (WatchMessage) -> Void
    ) {
        self.sensor = sensor
        self.clock = clock
        self.now = now
        self.send = send
        sensor.onReading = { [weak self] in self?.take($0) }
        sensor.onEnded = { [weak self] in self?.sensorEnded($0) }
    }

    /// The phone asks for a reading.
    public func measure() async {
        guard sensor.isAllowed else {
            fail(.permission, detail: "Open the app on the watch and allow Health.")
            return
        }
        // A watch runs one workout session, and ours would end the run that another app records. During that run the watch has
        // new readings anyway.
        if state != .measuring, let newest = await sensor.newest(since: now().addingTimeInterval(-Self.knownFor)) {
            take(newest)
            return
        }
        // Asked again, because another request may have started the sensor during the wait.
        if state != .measuring {
            do {
                try sensor.start()
            } catch {
                fail(.failed, detail: error.localizedDescription)
                return
            }
            state = .measuring
        }
        send(.measuring)
        stopTimer?.cancel()
        stopTimer = Task { [weak self, clock] in
            try await clock.sleep(for: Self.runsFor)
            self?.stop()
        }
        if let problem = await sensor.wristProblem() {
            send(.failure(.notWorn, detail: problem))
        }
    }

    private func take(_ reading: HeartReading) {
        last = reading
        if case .failed = state { state = .idle }
        send(.reading(reading))
    }

    private func stop() {
        stopTimer?.cancel()
        stopTimer = nil
        sensor.stop()
        state = .idle
    }

    private func sensorEnded(_ reason: String) {
        guard state == .measuring else {
            return
        }
        stop()
        fail(.failed, detail: reason)
    }

    private func fail(_ failure: WatchFailure, detail: String) {
        state = .failed(failure)
        send(.failure(failure, detail: detail))
    }
}
