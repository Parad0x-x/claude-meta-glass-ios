import CMGCore
import Foundation
import Testing

@MainActor
private final class FakeHeartSensor: HeartSensor {
    var isAllowed = true
    var onReading: (@MainActor (HeartReading) -> Void)?
    var onEnded: (@MainActor (String) -> Void)?
    var stored: HeartReading?
    var newestGate: Gate?
    var startError: (any Error)?
    var problem: String?
    private(set) var isRunning = false
    private(set) var starts = 0

    func newest(since date: Date) async -> HeartReading? {
        await newestGate?.wait()
        return stored.flatMap { $0.taken >= date ? $0 : nil }
    }

    func start() throws {
        if let startError { throw startError }
        starts += 1
        isRunning = true
    }

    func stop() {
        isRunning = false
    }

    func wristProblem() async -> String? {
        problem
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct HeartMeterTests {
    @MainActor
    private final class Outbox {
        var messages: [WatchMessage] = []
    }

    private let sensor = FakeHeartSensor()
    private let clock = TestClock()
    private let date = TestDate()
    private let outbox = Outbox()
    private let meter: HeartMeter

    init() {
        meter = HeartMeter(sensor: sensor, clock: clock, now: { [date] in date.now }, send: { [outbox] in outbox.messages.append($0) })
    }

    private func reading(_ rate: Int, secondsAgo: TimeInterval = 0) -> HeartReading {
        HeartReading(beatsPerMinute: rate, taken: date.ago(secondsAgo))
    }

    @Test func itMeasuresForAMinuteAndSendsEveryReading() async {
        await meter.measure()
        #expect(meter.state == .measuring)
        #expect(outbox.messages == [.measuring])
        sensor.onReading?(reading(72))
        sensor.onReading?(reading(74))
        #expect(outbox.messages == [.measuring, .reading(reading(72)), .reading(reading(74))])
        #expect(meter.last == reading(74))
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: .milliseconds(59_999))
        await settle()
        #expect(sensor.isRunning)
        clock.advance(by: .milliseconds(1))
        await waitUntil { meter.state == .idle }
        #expect(!sensor.isRunning)
    }

    @Test func anotherRequestMovesTheEnd() async {
        await meter.measure()
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: .seconds(50))
        await meter.measure()
        await settle()
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(59))
        await settle()
        #expect(sensor.isRunning)
        clock.advance(by: .seconds(1))
        await waitUntil { !sensor.isRunning }
        #expect(sensor.starts == 1)
    }

    /// Our session would end the run that another app records.
    @Test(arguments: [15.0, 16.0])
    func aNewReadingOfAnotherAppNeedsNoSession(age: Double) async {
        sensor.stored = reading(140, secondsAgo: age)
        await meter.measure()
        #expect(sensor.starts == (age == 15 ? 0 : 1))
        #expect(outbox.messages == (age == 15 ? [.reading(reading(140, secondsAgo: 15))] : [.measuring]))
        #expect(meter.state == (age == 15 ? .idle : .measuring))
    }

    @Test func twoRequestsAtOnceStartOneSession() async {
        let gate = Gate()
        sensor.newestGate = gate
        let first = Task { await meter.measure() }
        await waitUntil { gate.isWaiting }
        sensor.newestGate = nil
        await meter.measure()
        gate.open()
        await first.value
        await settle()
        #expect(sensor.starts == 1)
        #expect(clock.sleeperCount == 1)
    }

    @Test func withoutPermissionNothingStarts() async {
        sensor.isAllowed = false
        await meter.measure()
        #expect(sensor.starts == 0)
        #expect(meter.state == .failed(.permission))
        #expect(outbox.messages == [.failure(.permission, detail: "Open the app on the watch and allow Health.")])
        // Allowed since then. The old failure leaves the screen.
        sensor.isAllowed = true
        sensor.stored = reading(72)
        await meter.measure()
        #expect(meter.state == .idle)
    }

    @Test func aSessionThatDoesNotStartIsReported() async {
        sensor.startError = FakeAudioError(message: "refused")
        await meter.measure()
        #expect(meter.state == .failed(.failed))
        #expect(outbox.messages.count == 1)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aWatchThatSeemsNotWornGoesOnMeasuring() async {
        sensor.problem = "locked"
        await meter.measure()
        #expect(outbox.messages == [.measuring, .failure(.notWorn, detail: "locked")])
        #expect(meter.state == .measuring)
        #expect(sensor.isRunning)
    }

    @Test func aSessionThatAnotherAppEndedIsReportedOnce() async {
        await meter.measure()
        await waitUntil { clock.sleeperCount == 1 }
        sensor.onEnded?("Another workout started.")
        sensor.onEnded?("Again.")
        #expect(outbox.messages == [.measuring, .failure(.failed, detail: "Another workout started.")])
        #expect(meter.state == .failed(.failed))
        #expect(!sensor.isRunning)
        await waitUntil { clock.sleeperCount == 0 }
    }
}
