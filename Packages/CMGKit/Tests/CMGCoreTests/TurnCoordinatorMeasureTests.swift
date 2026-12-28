import CMGCore
import Foundation
import Testing

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorMeasureTests {
    private let log = CallLog()
    private let clock = TestClock()
    private let date = TestDate()
    private let link = FakeWatchLink()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator
    private let listener = Listener()

    @MainActor
    private final class Listener: TriggerSource {
        let events = AsyncStream<TriggerKind> { _ in }
        func start() {}
        func stop() {}
    }

    init() {
        let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
        session = FakeAudioSession(log: log, routeAfterActivation: AudioRoute(inputs: [glasses], outputs: [glasses]))
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        voice = makeVoiceSession(log: log, session: session, clock: clock)
        coordinator = TurnCoordinator(
            voice: voice, cues: FakeCues(log: log), microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log), transcriber: transcriber, speaker: speaker, gateway: gateway,
            watch: WatchHeart(link: link, clock: clock, now: { [date] in date.now }),
            clock: clock, locale: { "en-US" }, sessionID: "session-1"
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

    private func askToMeasure() {
        gateway.send(.delta("One moment, sir."))
        gateway.send(.measure(MeasureRequest(seconds: 20)))
        done("measure")
    }

    /// Until the notice is over and only the watch is missing.
    private func waitForTheWatch() async {
        await ask()
        askToMeasure()
        await waitUntil { coordinator.state == .capturing && clock.sleeperCount == 1 }
    }

    private func expectInvalidResponse() async {
        await waitUntil { coordinator.state == .idle }
        guard case let .gateway(error) = coordinator.failure else {
            Issue.record("Expected a gateway failure.")
            return
        }
        #expect(error.code == .invalidResponse)
        await waitUntil { clock.sleeperCount == 0 }
    }

    @Test func itMeasuresDuringTheNoticeAndSendsTheQuestionAgain() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        #expect(gateway.requests.first?.watch == TurnWatch(problem: nil, held: nil, now: date.now))
        askToMeasure()
        await waitUntil { gate.isWaiting && link.starts == 1 }
        link.send(72, taken: date.ago(1))
        await settle()
        // The notice is spoken to its end.
        #expect(gateway.requests.count == 1)
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        var second = TurnRequest(sessionID: "session-1", text: "What's my heart rate?", locale: "en-US")
        second.watch = TurnWatch(measured: HeartReading(beatsPerMinute: 72, taken: date.ago(1)), now: date.now)
        #expect(gateway.requests.last == second)
        #expect(coordinator.state == .thinking)
        #expect(coordinator.answer.isEmpty)
        speaker.finishGate = nil
        gateway.send(.delta("72, sir."))
        done("end_turn")
        // One sleeper is the limit of the next question. The one of the measurement is gone.
        await waitUntil { coordinator.state == .listening && clock.sleeperCount == 1 }
        #expect(speaker.sentences == ["One moment, sir.", "72, sir."])
    }

    @Test func aGatewayThatDoesNotKnowTheWatchAnswersNormally() async {
        await ask()
        gateway.send(.delta("Paris."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening }
        #expect(speaker.sentences == ["Paris."])
        #expect(link.starts == 0)
    }

    @Test func aHeldReadingGoesAlongWithTheQuestion() async {
        link.send(72, taken: date.ago(3))
        await ask()
        #expect(gateway.requests.first?.watch?.heartRate == 72)
        #expect(gateway.requests.first?.watch?.ageSeconds == 3)
    }

    @Test func noAnswerFromTheWatchGoesToTheGateway() async {
        await waitForTheWatch()
        clock.advance(by: .seconds(20))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.watch == TurnWatch(error: .timeout, detail: nil))
    }

    @Test func aSecondMeasurementNeverStarts() async {
        await waitForTheWatch()
        link.send(72, taken: date.now)
        await waitUntil { gateway.requests.count == 2 }
        askToMeasure()
        await expectInvalidResponse()
        #expect(link.starts == 1)
        #expect(gateway.requests.count == 2)
    }

    @Test(arguments: [nil, WatchState(isPaired: true, wasPaired: true, isInstalled: false, isAllowed: true)])
    func aWatchThatIsNotReadyIsNotUsed(state: WatchState?) async {
        link.state = state
        await ask()
        #expect(gateway.requests.first?.watch?.problem == (state == nil ? nil : .notInstalled))
        link.state = FakeWatchLink.ready
        askToMeasure()
        await expectInvalidResponse()
        #expect(link.starts == 0)
    }

    @Test(arguments: [true, false])
    func theEventAndTheStopReasonMustAgree(measures: Bool) async {
        await ask()
        if measures {
            gateway.send(.measure(MeasureRequest(seconds: 20)))
        }
        done(measures ? "end_turn" : "measure")
        await expectInvalidResponse()
        #expect(gateway.requests.count == 1)
    }

    @Test(arguments: [TriggerKind.button, .appIntent, .mediaButton])
    func aPressEndsTheWait(kind: TriggerKind) async {
        await waitForTheWatch()
        #expect(coordinator.trigger(from: .wakePhrase) == .ignoredCommand)
        #expect(coordinator.trigger(from: kind) == .accepted)
        await waitUntil { coordinator.state == .idle && clock.sleeperCount == 0 }
        link.send(72, taken: date.now)
        await settle()
        #expect(gateway.requests.count == 1)
        #expect(coordinator.failure == nil)
    }

    @Test(arguments: [AudioSessionEvent.interruptionBegan, .routeChanged(.none, reason: .oldDeviceUnavailable)])
    func aCallOrFoldedGlassesEndTheWait(event: AudioSessionEvent) async {
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        await waitForTheWatch()
        session.send(event)
        await waitUntil { coordinator.state == .idle && clock.sleeperCount == 0 }
        link.send(72, taken: date.now)
        await settle()
        #expect(gateway.requests.count == 1)
        #expect(coordinator.failure == nil)
    }

    @Test func wordsOverTheNoticeBecomeTheNextQuestion() async {
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { true })
        await voice.setArmed(true)
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        askToMeasure()
        await waitUntil { gate.isWaiting && transcriber.isTranscribing && link.starts == 1 }
        transcriber.send(.partial("One moment sir"))
        await waitUntil { coordinator.heardOverAnswer == "One moment sir" }
        #expect(clock.sleeperCount == 1)
        transcriber.send(.partial("One moment sir how about tomorrow"))
        await waitUntil { clock.sleeperCount == 2 }
        gate.open()
        await waitUntil { coordinator.state == .listening && coordinator.transcript == "how about tomorrow" }
        transcriber.send(.final("One moment sir how about tomorrow"))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.text == "how about tomorrow")
        #expect(gateway.requests.last?.watch?.ready == true)
    }
}
