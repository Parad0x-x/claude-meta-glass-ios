import Foundation

/// The way to the Health app and the battery of the phone. The app target has the real one.
@MainActor
public protocol HealthSource: AnyObject {
    /// Nil when iOS does not tell.
    var battery: PhoneBattery? { get }

    /// False when there is something that the owner was never asked about. Nil when iOS does not say.
    func isAsked() async -> Bool?

    /// Shows the sheet of Health, once. Returns what went wrong, for the screen.
    func ask() async -> String?

    /// Reads everything. It throws a `HealthFailure` when Health is closed.
    func read() async throws -> HealthSummary
}

/// Keeps the last values of Health for the questions of the user (ADR 0072). iOS closes Health while the phone is locked, and that is when most
/// questions come, so the values are read whenever it is open and kept in a file with the time of the reading.
@MainActor
public final class PhoneHealth {
    private struct Held: Codable {
        let taken: Date
        let zone: String
        let values: HealthSummary
    }

    private let source: any HealthSource
    private let file: URL
    private let clock: any TurnClock
    private let now: @MainActor () -> Date
    private var held: Held?
    private var isAsked: Bool?
    /// Several reasons to read can come at once, for example when the app opens.
    private var reading: Task<HealthFailure?, Never>?
    private var waiters = 0

    public init(source: any HealthSource, file: URL, clock: any TurnClock, now: @escaping @MainActor () -> Date = { Date() }) {
        self.source = source
        self.file = file
        self.clock = clock
        self.now = now
        held = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Held.self, from: $0) }
    }

    /// What a question says about Health.
    public func report() -> TurnHealth {
        TurnHealth(isAsked: isAsked != false, battery: source.battery)
    }

    /// Asks for Health, when there is still something to ask. Returns what went wrong, for the screen.
    public func askPermission() async -> String? {
        let failure = await source.ask()
        isAsked = await source.isAsked() ?? isAsked
        return failure
    }

    /// Reads new values if Health is open now, and returns why it could not. The old ones stay then.
    @discardableResult
    public func refresh() async -> HealthFailure? {
        await refresh(within: .seconds(10))
    }

    private func refresh(within limit: Duration) async -> HealthFailure? {
        let task = reading ?? Task { await readAndKeep() }
        reading = task
        waiters += 1
        let (ends, end) = AsyncStream.makeStream(of: HealthFailure?.self)
        Task { end.yield(await task.value) }
        let timer = Task { [clock] in
            try await clock.sleep(for: limit)
            end.yield(HealthFailure(.timeout))
        }
        defer {
            timer.cancel()
            end.finish()
            if reading == task {
                waiters -= 1
                if waiters == 0 {
                    task.cancel()
                    reading = nil
                }
            }
        }
        for await ended in ends { return ended }
        return HealthFailure(.failed)
    }

    /// New values if Health is open, else the kept ones with their age.
    public func read(within limit: Duration) async -> TurnHealth {
        let failure = await refresh(within: limit)
        let current = now()
        guard let held, failure?.reason != .permission, held.zone == TimeZone.current.identifier,
              held.taken <= current, let expiry = Calendar.current.date(byAdding: .day, value: HealthSummary.dayCount, to: held.taken),
              current < expiry else {
            return TurnHealth(failure: failure ?? HealthFailure(.failed))
        }
        return TurnHealth(values: held.values, taken: held.taken, now: current, failure: failure)
    }

    private func readAndKeep() async -> HealthFailure? {
        let asked = await source.isAsked()
        guard !Task.isCancelled else { return HealthFailure(.timeout) }
        isAsked = asked ?? isAsked
        guard isAsked != false else {
            return HealthFailure(.permission)
        }
        do {
            let held = Held(taken: now(), zone: TimeZone.current.identifier, values: try await source.read())
            guard !Task.isCancelled else { return HealthFailure(.timeout) }
            self.held = held
            save(held)
            return nil
        } catch {
            return error as? HealthFailure ?? HealthFailure(.failed, detail: String(describing: error))
        }
    }

    /// A file that cannot be written costs only the values after the next start.
    private func save(_ held: Held) {
        var options: Data.WritingOptions = .atomic
        #if canImport(Darwin)
        // Readable while the phone is locked, but not before it was unlocked once after a start.
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try? JSONEncoder().encode(held).write(to: file, options: options)
    }
}
