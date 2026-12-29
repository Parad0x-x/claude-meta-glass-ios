@testable import CMGCore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct WatchHeartTests {
    private let link = FakeWatchLink()
    private let clock = TestClock()
    private let date = TestDate()
    private let heart: WatchHeart

    init() {
        heart = WatchHeart(link: link, clock: clock, now: { [date] in date.now })
    }

    /// Starts a measurement and waits until the watch app was asked and the timer runs.
    private func measuring(for seconds: Int = 20) async -> Task<TurnWatch, Never> {
        let starts = link.starts
        let sleepers = clock.sleeperCount
        let task = Task { await heart.measure(within: .seconds(seconds)) }
        await waitUntil { link.starts == starts + 1 && clock.sleeperCount == sleepers + 1 }
        await settle()
        return task
    }

    @Test func aPhoneWithoutAWatchSaysNothing() {
        link.state = nil
        #expect(heart.report() == nil)
        link.state = WatchState(isPaired: false, wasPaired: false, isInstalled: false, isAllowed: false)
        #expect(heart.report() == nil)
    }

    @Test func theFirstMissingStepIsNamed() {
        link.state = WatchState(isPaired: false, wasPaired: true, isInstalled: false, isAllowed: false)
        #expect(heart.report()?.problem == .notPaired)
        #expect(heart.report()?.ready == false)
        link.state?.isPaired = true
        #expect(heart.report()?.problem == .notInstalled)
        link.state?.isInstalled = true
        #expect(heart.report()?.problem == .permission)
        link.state?.isAllowed = true
        #expect(heart.report() == TurnWatch(problem: nil, held: nil, now: date.now))
    }

    @Test func aQuestionCarriesAReadingForAMinute() {
        link.send(72, taken: date.now)
        // It was sent earlier and comes later.
        link.send(99, taken: date.ago(5))
        date.now += 60
        #expect(heart.report()?.heartRate == 72)
        #expect(heart.report()?.ageSeconds == 60)
        date.now += 1
        #expect(heart.report()?.ready == true)
        #expect(heart.report()?.heartRate == nil)
        #expect(heart.report()?.ageSeconds == nil)
    }

    @Test func aNewReadingEndsTheWait() async {
        let result = await measuring()
        link.send(80, taken: date.ago(31))
        await settle()
        #expect(clock.sleeperCount == 1)
        link.send(72, taken: date.ago(1))
        #expect(await result.value == TurnWatch(measured: HeartReading(beatsPerMinute: 72, taken: date.ago(1)), now: date.now))
        #expect(clock.sleeperCount == 0)
    }

    /// The reading can be faster than the answer of iOS, and that answer may never come.
    @Test func theAnswerOfIOSIsNotNeeded() async {
        let gate = Gate()
        link.startGate = gate
        let result = await measuring()
        link.send(72, taken: date.now)
        #expect(await result.value.heartRate == 72)
        gate.open()
    }

    @Test(arguments: [false, true])
    func theTimeRunsOut(iOSAnswered: Bool) async {
        let gate = Gate()
        link.startGate = iOSAnswered ? nil : gate
        let result = await measuring(for: 8)
        clock.advance(by: .milliseconds(7_999))
        await settle()
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        #expect(await result.value == TurnWatch(error: iOSAnswered ? .timeout : .unreachable, detail: nil))
        gate.open()
    }

    @Test func aRefusalOfIOSEndsTheWait() async {
        link.refusal = .failure(.unreachable, detail: "com.apple.healthkit 550")
        #expect(await heart.measure(within: .seconds(20)) == TurnWatch(error: .unreachable, detail: "com.apple.healthkit 550"))
        await waitUntil { clock.sleeperCount == 0 }
    }

    /// A question with the phone app in the background: iOS refuses, and the notification is shown.
    private func asking() async -> Task<TurnWatch, Never> {
        link.state?.needsTap = true
        link.refusal = .failure(.unreachable, detail: "com.apple.healthkit 550")
        let result = Task { await heart.measure(within: .seconds(20)) }
        await waitUntil { link.tap != nil && clock.sleeperCount == 1 }
        await settle()
        return result
    }

    @Test func aQuestionSaysThatItNeedsATap() {
        link.state?.needsTap = true
        #expect(heart.report()?.tap == true)
        link.state?.isInstalled = false
        #expect(heart.report()?.tap == nil)
    }

    @Test func aTapOnTheWatchMeasuresWhenIOSRefusesTheStart() async {
        let result = await asking()
        link.send(72, taken: date.now)
        #expect(await result.value.heartRate == 72)
        #expect(link.starts == 1)
        await waitUntil { link.tap == nil && clock.sleeperCount == 0 }
    }

    @Test func aTapOnThePhoneStartsTheWatchApp() async {
        let result = await asking()
        link.refusal = nil
        link.tap?.yield(true)
        await waitUntil { link.starts == 2 }
        await settle()
        clock.advance(by: .seconds(20))
        #expect(await result.value.error == .timeout)

        let refused = await asking()
        link.tap?.yield(true)
        #expect(await refused.value == TurnWatch(error: .unreachable, detail: "com.apple.healthkit 550"))
        #expect(link.starts == 4)
    }

    /// The tap was made, so nobody has to be told to make it.
    @Test func aTapWithoutAReadingIsNoMissingTap() async {
        let result = await asking()
        link.onMessage?(.measuring)
        await settle()
        clock.advance(by: .seconds(20))
        #expect(await result.value.error == .timeout)

        let notWorn = await asking()
        link.onMessage?(.failure(.notWorn, detail: "locked"))
        link.onMessage?(.measuring)
        await settle()
        clock.advance(by: .seconds(20))
        #expect(await notWorn.value.error == .notWorn)
    }

    @Test func withoutATapTheTimeRunsOutAndTheNotificationGoes() async {
        let result = await asking()
        clock.advance(by: .seconds(20))
        #expect(await result.value == TurnWatch(error: .noTap, detail: "com.apple.healthkit 550"))
        await waitUntil { link.tap == nil }

        let cancelled = await asking()
        cancelled.cancel()
        _ = await cancelled.value
        await waitUntil { link.tap == nil }
    }

    /// Nobody can tap what is not shown. With the phone app on the screen a tap changes nothing.
    @Test(arguments: [(true, WatchFailure.noTap), (false, .unreachable)])
    func aRefusalEndsTheWaitWhenNoTapCanHelp(needsTap: Bool, failure: WatchFailure) async {
        link.state?.needsTap = needsTap
        link.canAsk = false
        link.refusal = .failure(.unreachable, detail: "com.apple.healthkit 550")
        #expect(await heart.measure(within: .seconds(20)) == TurnWatch(error: failure, detail: "com.apple.healthkit 550"))
        await waitUntil { clock.sleeperCount == 0 }
    }

    @Test func aWatchThatSeemsNotWornGetsTheWholeTime() async {
        let silent = await measuring()
        link.onMessage?(.failure(.notWorn, detail: "locked"))
        clock.advance(by: .seconds(20))
        #expect(await silent.value == TurnWatch(error: .notWorn, detail: "locked"))

        let worn = await measuring()
        link.onMessage?(.failure(.notWorn, detail: "locked"))
        link.send(72, taken: date.now)
        #expect(await worn.value.heartRate == 72)
    }

    /// Only a new measurement can show that the user has allowed it since then.
    @Test func aMissingPermissionOnTheWatchDoesNotStopTheNextQuestion() async {
        let result = await measuring()
        link.onMessage?(.failure(.permission, detail: "Open the app."))
        #expect(await result.value == TurnWatch(error: .permission, detail: "Open the app."))
        #expect(heart.report()?.ready == true)
    }

    @Test func oneReadingAnswersEveryMeasurementThatWaits() async {
        let first = await measuring()
        let second = await measuring()
        link.send(72, taken: date.now)
        #expect(await first.value.heartRate == 72)
        #expect(await second.value.heartRate == 72)
    }

    @Test func aCancelledMeasurementEndsAtOnce() async {
        let result = await measuring()
        result.cancel()
        #expect(await result.value.heartRate == nil)
        await waitUntil { clock.sleeperCount == 0 }
    }
}
