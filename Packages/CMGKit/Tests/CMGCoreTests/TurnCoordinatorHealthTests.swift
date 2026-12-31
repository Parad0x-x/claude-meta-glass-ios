import CMGCore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorHealthTests {
    private let log = CallLog()
    private let clock = TestClock()
    private let date = TestDate()
    private let source = FakeHealth()
    private let link = FakeWatchLink()
    private let owner = FakeOwnerPrompt()
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let coordinator: TurnCoordinator

    init() {
        let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
        let session = FakeAudioSession(log: log, routeAfterActivation: AudioRoute(inputs: [glasses], outputs: [glasses]))
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session, clock: clock), cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log), speech: FakeSpeechPermission(log: log), transcriber: transcriber,
            speaker: speaker, gateway: gateway, watch: WatchHeart(link: link, clock: clock, now: { [date] in date.now }),
            health: PhoneHealth(source: source, file: healthFile(), clock: clock, now: { [date] in date.now }), owner: owner,
            clock: clock, locale: { "en-US" }, sessionID: "session-1"
        )
    }

    private func ask() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("How many steps today?"))
        await waitUntil { gateway.requests.count == 1 }
    }

    private func done(_ reason: String) {
        gateway.send(.done(TurnSummary(stopReason: reason, firstTokenMilliseconds: 20, totalMilliseconds: 100)))
        gateway.finish()
    }

    private func askForHealth() {
        gateway.send(.measure(MeasureRequest(kind: .health, seconds: 8)))
        done("measure")
    }

    private func expectInvalidResponse() async {
        await waitUntil { coordinator.state == .idle }
        guard case let .gateway(error) = coordinator.failure else {
            Issue.record("Expected a gateway failure.")
            return
        }
        #expect(error.code == .invalidResponse)
    }

    @Test func itReadsHealthWithoutANoticeAndSendsTheQuestionAgain() async {
        await ask()
        #expect(gateway.requests.first?.health == TurnHealth(isAsked: true, battery: PhoneBattery(percent: 64, isCharging: false)))
        #expect(source.reads == 0)
        askForHealth()
        await waitUntil { gateway.requests.count == 2 }
        var second = TurnRequest(sessionID: "session-1", text: "How many steps today?", locale: "en-US")
        second.health = gateway.requests.last?.health
        // A question may ask for both steps and the charge of the phone.
        #expect(gateway.requests.last?.health?.battery == 64)
        #expect(gateway.requests.last?.health?.charging == false)
        #expect(second.health?.values == FakeHealth.steps(6_200))
        #expect(second.health?.ready == nil)
        #expect(second.health?.ageSeconds == 0)
        #expect(second.health?.error == nil)
        #expect(gateway.requests.last == second)
        #expect(link.starts == 0)
        gateway.send(.delta("6,200 steps so far today, sir."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening && clock.sleeperCount == 1 }
        #expect(speaker.sentences == ["6,200 steps so far today, sir."])
    }

    @Test func aSecondReadNeverStarts() async {
        await ask()
        askForHealth()
        await waitUntil { gateway.requests.count == 2 }
        askForHealth()
        await expectInvalidResponse()
        #expect(source.reads == 1)
    }

    @Test func aGatewayThatDoesNotKnowHealthAnswersNormally() async {
        await ask()
        gateway.send(.delta("I can't see that, sir."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening }
        #expect(source.reads == 0)
    }

    @Test func theHeartRateStillGoesToTheWatch() async {
        await ask()
        gateway.send(.measure(MeasureRequest(seconds: 20)))
        done("measure")
        await waitUntil { link.starts == 1 && coordinator.state == .capturing }
        link.send(72, taken: date.now)
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.watch?.heartRate == 72)
        #expect(gateway.requests.last?.health == nil)
        #expect(source.reads == 0)
    }

    @Test func afterTheTapOfTheOwnerHealthIsOfferedAgain() async {
        await ask()
        gateway.send(.confirm(ConfirmRequest(id: "id-1", seconds: 20)))
        done("confirm")
        await waitUntil { coordinator.state == .capturing && owner.isShown }
        owner.tap(true)
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.health?.ready == true)
        askForHealth()
        await waitUntil { gateway.requests.count == 3 }
        #expect(gateway.requests.last?.health?.values == FakeHealth.steps(6_200))
    }

    @Test func timeoutSendsOneErrorAndReturnsToListening() async {
        let gate = Gate()
        source.gate = gate
        await ask()
        askForHealth()
        await waitUntil { clock.sleeperCount == 1 && gate.isWaiting }
        clock.advance(by: .seconds(8))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.health?.error == .timeout)
        gate.open()
        gateway.send(.delta("The phone took too long."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening }
        #expect(speaker.sentences == ["The phone took too long."])
    }

    @Test func aPressEndsTheWaitForHealth() async {
        source.gate = Gate()
        await ask()
        askForHealth()
        await waitUntil { coordinator.state == .capturing && source.reads == 1 }
        #expect(coordinator.trigger() == .accepted)
        await waitUntil { coordinator.state == .idle && clock.sleeperCount == 0 }
        source.gate?.open()
        #expect(gateway.requests.count == 1)
        #expect(coordinator.failure == nil)
    }
}
