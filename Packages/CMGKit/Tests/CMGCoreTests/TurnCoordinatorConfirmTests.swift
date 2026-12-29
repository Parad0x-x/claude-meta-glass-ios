@testable import CMGCore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorConfirmTests {
    private let log = CallLog()
    private let clock = TestClock()
    private let date = TestDate()
    private let link = FakeWatchLink()
    private let prompt = FakeOwnerPrompt()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator

    init() {
        let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
        session = FakeAudioSession(log: log, routeAfterActivation: AudioRoute(inputs: [glasses], outputs: [glasses]))
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        voice = makeVoiceSession(log: log, session: session, clock: clock)
        coordinator = TurnCoordinator(
            voice: voice, cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log), speech: FakeSpeechPermission(log: log), transcriber: transcriber,
            speaker: speaker, gateway: gateway, watch: WatchHeart(link: link, clock: clock, now: { [date] in date.now }),
            owner: prompt, clock: clock, locale: { "en-US" }, sessionID: "session-1"
        )
    }

    private func ask() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("What's my heart rate?"))
        await waitUntil { gateway.requests.count == 1 }
    }

    private func done(_ reason: String) {
        gateway.send(.done(TurnSummary(stopReason: reason, firstTokenMilliseconds: 20, totalMilliseconds: 100)))
        gateway.finish()
    }

    private func askForTheTap() {
        gateway.send(.delta("Is that you, sir?"))
        gateway.send(.confirm(ConfirmRequest(id: "id-1", seconds: 20)))
        done("confirm")
    }

    private func waitForTheTap() async {
        await ask()
        askForTheTap()
        await waitUntil { coordinator.state == .capturing && prompt.isShown && clock.sleeperCount == 1 }
    }

    private func expectInvalidResponse() async {
        await waitUntil { coordinator.state == .idle }
        guard case let .gateway(error) = coordinator.failure else {
            Issue.record("Expected a gateway failure.")
            return
        }
        #expect(error.code == .invalidResponse)
        await waitUntil { clock.sleeperCount == 0 && !prompt.isShown }
    }

    @Test func aTapDuringTheNoticeSendsTheQuestionAgainAfterIt() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        #expect(gateway.requests.first?.confirm == .offered)
        askForTheTap()
        await waitUntil { gate.isWaiting && prompt.isShown }
        prompt.tap(true)
        await settle()
        #expect(gateway.requests.count == 1)
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        let first = gateway.requests[0]
        let second = gateway.requests[1]
        #expect(second.confirm == .answered(id: "id-1", .yes))
        #expect(second.text == first.text)
        // The wearing goes along, the sound does not: the gateway has it.
        #expect(second.voice?.wearing == first.voice?.wearing)
        #expect(second.voice?.data.isEmpty == true)
        #expect(coordinator.state == .thinking)
        #expect(coordinator.answer.isEmpty)
        speaker.finishGate = nil
        gateway.send(.delta("All quiet, sir."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening && clock.sleeperCount == 1 }
        #expect(speaker.sentences == ["Is that you, sir?", "All quiet, sir."])
    }

    @Test func noAndNothingGoToTheGatewayToo() async {
        await waitForTheTap()
        prompt.tap(false)
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.confirm == .answered(id: "id-1", .no))
    }

    @Test func aQuestionThatNobodyAnswersEnds() async {
        await waitForTheTap()
        clock.advance(by: .seconds(20))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.confirm == .answered(id: "id-1", .timeout))
        #expect(!prompt.isShown)
        #expect(prompt.waited == 0)
    }

    @Test func theTimeToLockThePhoneDoesNotCountAsTimeToAnswer() async {
        let answer = Task { await prompt.answer(within: .seconds(20), after: 5, clock: clock) }
        await waitUntil { prompt.isShown && clock.sleeperCount == 1 }
        #expect(prompt.waited == 5)
        clock.advance(by: .seconds(24))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        #expect(await answer.value == .timeout)
    }

    @Test func afterTheTapTheWatchCanStillMeasure() async {
        await waitForTheTap()
        prompt.tap(true)
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.watch?.ready == true)
        gateway.send(.measure(MeasureRequest(seconds: 20)))
        done("measure")
        await waitUntil { link.starts == 1 }
        link.send(72, taken: date.now)
        await waitUntil { gateway.requests.count == 3 }
        #expect(gateway.requests.last?.watch?.heartRate == 72)
        #expect(gateway.requests.last?.confirm == nil)
    }

    @Test func itNeverAsksTwiceForOneQuestion() async {
        await waitForTheTap()
        prompt.tap(true)
        await waitUntil { gateway.requests.count == 2 }
        askForTheTap()
        await expectInvalidResponse()
        #expect(prompt.questions == 1)
        #expect(gateway.requests.count == 2)
    }

    @Test func withoutPermissionNothingIsOffered() async {
        prompt.isAllowed = false
        await ask()
        #expect(gateway.requests.first?.confirm == nil)
        askForTheTap()
        await expectInvalidResponse()
        #expect(prompt.questions == 0)
    }

    @Test(arguments: [true, false])
    func theEventAndTheStopReasonMustAgree(asks: Bool) async {
        await ask()
        if asks {
            gateway.send(.confirm(ConfirmRequest(id: "id-1", seconds: 20)))
        }
        done(asks ? "end_turn" : "confirm")
        await expectInvalidResponse()
        #expect(gateway.requests.count == 1)
    }

    @Test func aPressEndsTheWaitAndTakesTheQuestionAway() async {
        await waitForTheTap()
        #expect(coordinator.trigger() == .accepted)
        await waitUntil { coordinator.state == .idle && clock.sleeperCount == 0 && !prompt.isShown }
        #expect(gateway.requests.count == 1)
        #expect(coordinator.failure == nil)
    }

    @Test(arguments: [AudioSessionEvent.interruptionBegan, .routeChanged(.none, reason: .oldDeviceUnavailable)])
    func aCallOrFoldedGlassesTakeTheQuestionAway(event: AudioSessionEvent) async {
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        await waitForTheTap()
        session.send(event)
        await waitUntil { coordinator.state == .idle && clock.sleeperCount == 0 && !prompt.isShown }
        #expect(gateway.requests.count == 1)
    }

    /// Somebody else may wear them by now, and the yes was for the one before (ADR 0065).
    @Test func glassesThatComeOffDuringTheWaitAreAnotherWearing() async {
        voice.glassesReported(isWorn: true)
        await waitForTheTap()
        voice.glassesReported(isWorn: false)
        prompt.tap(true)
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.voice?.wearing == voice.wearing)
        #expect(gateway.requests.last?.voice?.wearing != gateway.requests.first?.voice?.wearing)
    }

    @Test func aPressDuringTheNoticeTakesTheQuestionAwayAndListens() async {
        speaker.finishGate = Gate()
        await ask()
        askForTheTap()
        await waitUntil { coordinator.state == .speaking && prompt.isShown }
        #expect(coordinator.trigger() == .accepted)
        await waitUntil { coordinator.state == .listening && !prompt.isShown }
        #expect(gateway.requests.count == 1)
    }

    @Test func noNetworkAfterTheTapIsAFailureLikeAnyOther() async {
        await waitForTheTap()
        prompt.tap(true)
        await waitUntil { gateway.requests.count == 2 }
        let error = GatewayError(code: .unreachable, message: "No network.")
        gateway.finish(throwing: error)
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == .gateway(error))
        #expect(gateway.requests.count == 2)
    }

    @Test func twoQuestionsInOneAnswerAreRefused() async {
        await ask()
        gateway.send(.confirm(ConfirmRequest(id: "id-1", seconds: 20)))
        gateway.send(.confirm(ConfirmRequest(id: "id-2", seconds: 20)))
        await expectInvalidResponse()
        #expect(gateway.requests.count == 1)
    }

    @Test func theJSONIsWhatTheGatewayReads() throws {
        func json(_ confirm: TurnConfirm?) throws -> NSDictionary? {
            var request = TurnRequest(sessionID: "s", text: "t", locale: "en-US")
            request.confirm = confirm
            return try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? NSDictionary
        }
        #expect(try json(nil)?["confirm"] == nil)
        #expect(try json(.offered)?["confirm"] as? Bool == true)
        #expect(try json(.answered(id: "id-1", .timeout))?["confirm"] as? NSDictionary == ["id": "id-1", "answer": "timeout"])
    }

    @Test(arguments: [0, 61])
    func aWaitOutOfRangeIsRefused(seconds: Int) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ConfirmRequest.self, from: Data(#"{"id":"a","seconds":\#(seconds)}"#.utf8))
        }
    }
}
