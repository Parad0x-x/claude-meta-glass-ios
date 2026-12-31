import CMGCore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct PhoneHealthTests {
    private let clock = TestClock()
    private let date = TestDate()
    private let source = FakeHealth()
    private let file = healthFile()

    private func make() -> PhoneHealth {
        PhoneHealth(source: source, file: file, clock: clock, now: { [date] in date.now })
    }

    private func sent(_ steps: Int, age: TimeInterval, failure: HealthFailure? = nil) -> TurnHealth {
        TurnHealth(values: FakeHealth.steps(steps), taken: date.ago(age), now: date.now, failure: failure)
    }

    @Test func anOpenHealthGivesNewValues() async {
        let health = make()
        #expect(await health.read(within: .seconds(8)) == sent(6_200, age: 0))
        source.result = .success(FakeHealth.steps(6_300))
        date.now += 60
        #expect(await health.read(within: .seconds(8)) == sent(6_300, age: 0))
        await waitUntil { clock.sleeperCount == 0 }
    }

    @Test func aLockedPhoneGivesTheLastOnesWithTheirAge() async {
        let health = make()
        #expect(await health.refresh() == nil)
        source.result = .failure(HealthFailure(.locked))
        date.now += 1_200
        #expect(await health.refresh() == HealthFailure(.locked))
        #expect(await health.read(within: .seconds(8)) == sent(6_200, age: 1_200))
    }

    @Test func theValuesSurviveANewStartOfTheApp() async {
        await make().refresh()
        defer { try? FileManager.default.removeItem(at: file) }
        source.result = .failure(HealthFailure(.locked))
        date.now += 7_200
        #expect(await make().read(within: .seconds(8)) == sent(6_200, age: 7_200))
    }

    @Test func aLockedPhoneWithoutValuesSaysSo() async throws {
        source.result = .failure(HealthFailure(.locked))
        #expect(await make().read(within: .seconds(8)) == TurnHealth(failure: HealthFailure(.locked)))
        try Data("not JSON".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await make().read(within: .seconds(8)).error == .locked)
    }

    @Test func anotherFailureKeepsTheValuesAndTellsWhy() async {
        let health = make()
        await health.refresh()
        let failure = HealthFailure(.failed, detail: "com.apple.healthkit 3")
        source.result = .failure(failure)
        #expect(await health.read(within: .seconds(8)) == sent(6_200, age: 0, failure: failure))
    }

    @Test func withoutThePermissionNothingIsReadAndTheQuestionSaysSo() async {
        source.asked = false
        let health = make()
        // Nobody knows before iOS was asked.
        #expect(health.report().ready == true)
        #expect(await health.read(within: .seconds(8)) == TurnHealth(failure: HealthFailure(.permission)))
        #expect(source.reads == 0)
        #expect(health.report() == TurnHealth(isAsked: false, battery: source.battery))
        #expect(await health.askPermission() == nil)
        #expect(health.report() == TurnHealth(isAsked: true, battery: source.battery))
        #expect(await health.read(within: .seconds(8)).values != nil)
    }

    @Test func iOSThatDoesNotSayIfItAskedIsNoReasonToStop() async {
        source.asked = nil
        #expect(await make().read(within: .seconds(8)).values != nil)
    }

    @Test func severalReasonsAtOnceReadOnce() async {
        let health = make()
        let gate = Gate()
        source.gate = gate
        let first = Task { await health.refresh() }
        await waitUntil { gate.isWaiting }
        let second = Task { await health.refresh() }
        await settle()
        gate.open()
        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(source.reads == 1)
    }

    @Test func aShortWaitDoesNotCancelAnotherReader() async {
        let health = make()
        let gate = Gate()
        source.gate = gate
        let longer = Task { await health.refresh() }
        let shorter = Task { await health.read(within: .seconds(3)) }
        await waitUntil { gate.isWaiting && clock.sleeperCount == 2 }
        clock.advance(by: .seconds(3))
        #expect(await shorter.value.error == .timeout)
        gate.open()
        #expect(await longer.value == nil)
        #expect(source.reads == 1)
        source.gate = nil
        source.result = .failure(HealthFailure(.locked))
        #expect(await health.read(within: .seconds(8)) == sent(6_200, age: 0))
    }

    @Test func aCacheFromAnotherZoneCannotDescribeToday() async throws {
        await make().refresh()
        defer { try? FileManager.default.removeItem(at: file) }
        var cache = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        cache["zone"] = TimeZone.current.identifier == "Asia/Tokyo" ? "Europe/Paris" : "Asia/Tokyo"
        try JSONSerialization.data(withJSONObject: cache).write(to: file)
        source.result = .failure(HealthFailure(.locked))
        #expect(await make().read(within: .seconds(8)).error == .locked)
    }

    @Test func anExpiredOrFutureCacheIsNotAReading() async {
        let health = make()
        await health.refresh()
        source.result = .failure(HealthFailure(.locked))
        date.now -= 3600
        #expect(await health.read(within: .seconds(8)).error == .locked)
        date.now += 16 * 86400
        #expect(await make().read(within: .seconds(8)).error == .locked)
    }

    @Test func aReadThatHangsEndsAtTheLimitAndBlocksNoLaterOne() async {
        let health = make()
        await health.refresh()
        let slow = Gate()
        source.gate = slow
        date.now += 30
        let answer = Task { await health.read(within: .seconds(8)) }
        await waitUntil { clock.sleeperCount == 1 && source.reads == 2 }
        clock.advance(by: .seconds(8))
        #expect(await answer.value == sent(6_200, age: 30))
        source.gate = nil
        source.result = .success(FakeHealth.steps(7_000))
        #expect(await health.read(within: .seconds(8)) == sent(7_000, age: 0))
        source.result = .success(FakeHealth.steps(6_201))
        slow.open()
        await waitUntil { !slow.isWaiting }
        await settle()
        source.result = .failure(HealthFailure(.locked))
        #expect(await health.read(within: .seconds(8)) == sent(7_000, age: 0))
    }

    @Test func aPressEndsTheWait() async {
        let health = make()
        source.gate = Gate()
        let answer = Task { await health.read(within: .seconds(8)) }
        await waitUntil { clock.sleeperCount == 1 }
        answer.cancel()
        #expect(await answer.value.values == nil)
        source.gate?.open()
        await waitUntil { clock.sleeperCount == 0 }
        await settle()
        source.gate = nil
        source.result = .success(FakeHealth.steps(8_500))
        #expect(await health.read(within: .seconds(8)) == sent(8_500, age: 0))
    }
}
