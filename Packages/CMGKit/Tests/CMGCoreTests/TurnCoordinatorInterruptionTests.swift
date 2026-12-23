import CMGCore
import Testing

/// Tests of the last row of the "Turn state machine" table in docs/PLAN.md: an audio interruption or a lost route
/// stops the turn at once, because "a phone call always wins". The coordinator reads these events in
/// `observeAudioSession()`, which the Home screen runs while it is shown.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorInterruptionTests {
    /// The calls of a turn until the transcriber starts.
    private static let startCalls = ["permission", "speech-permission", "activate(default, mixed)", "cue(start)", "transcribe(en-US)"]
    /// The calls of a turn until the question "Hello" is sent.
    private static let askCalls = startCalls + ["transcriber.cancel", "cue(confirm)", "startTurn(Hello)"]
    /// The first sentence of the answer that `startSpeaking()` sends.
    private static let firstSentence = "Hello there, how are you today?"

    private static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )
    /// The glasses were folded, so the audio moved to the phone.
    private static let routeLost = AudioSessionEvent.routeChanged(phoneRoute, reason: .oldDeviceUnavailable)
    /// The glasses were unfolded.
    private static let newDevice = AudioSessionEvent.routeChanged(glassesRoute, reason: .newDeviceAvailable)

    private let log = CallLog()
    private let session: FakeAudioSession
    private let cues: FakeCues
    private let microphone: FakeMicrophonePermission
    private let speech: FakeSpeechPermission
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let coordinator: TurnCoordinator

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        cues = FakeCues(log: log)
        microphone = FakeMicrophonePermission(log: log)
        speech = FakeSpeechPermission(log: log)
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session, clock: clock),
            cues: cues,
            microphone: microphone,
            speech: speech,
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            sessionID: "session-1"
        )
    }

    /// Starts to read the session events, as the Home screen does. The test cancels the task at its end.
    private func observe() -> Task<Void, Never> {
        Task { await coordinator.observeAudioSession() }
    }

    /// Ends the events, and waits until the coordinator has handled every event sent before.
    private func handleTheEvents(_ observer: Task<Void, Never>) async {
        session.finishEvents()
        await observer.value
    }

    /// Presses the talk button and waits until the transcriber runs and the no-speech timer waits.
    private func startListening() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    /// Asks "Hello" and waits until the question is sent.
    private func ask() async {
        await startListening()
        transcriber.send(.final("Hello"))
        await waitUntil { coordinator.state == .thinking }
    }

    /// Asks "Hello" and waits until the first sentence of the answer is spoken. The answer stream stays open.
    /// The answer comes 1 s after the question, so its times are not zero.
    private func startSpeaking() async {
        await ask()
        clock.advance(by: .seconds(1))
        gateway.send(.delta("Hello there, how are you today? I am"))
        await waitUntil { coordinator.state == .speaking }
    }

    // MARK: listening

    @Test func anInterruptionWhileListeningStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await startListening()

        session.send(.interruptionBegan)

        await waitUntil { coordinator.state == .idle }
        // iOS has already deactivated the session, so the turn does not deactivate it.
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop"])
        #expect(!transcriber.isTranscribing)
        // Every timer has stopped.
        #expect(clock.sleeperCount == 0)
        #expect(gateway.requests.isEmpty)
        #expect(coordinator.failure == nil)
    }

    @Test func aResetOfTheMediaServicesWhileListeningStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await startListening()

        session.send(.mediaServicesReset)

        await waitUntil { coordinator.state == .idle }
        // After the reset the session is not active, so the turn does not deactivate it.
        #expect(log.entries == Self.startCalls + ["speaker.stop", "speaker.rebuild", "transcriber.cancel", "engine.stop"])
        #expect(coordinator.failure == nil)
    }

    @Test func aLostRouteWhileListeningStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await startListening()

        session.send(Self.routeLost)

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop", "deactivate"])
        #expect(clock.sleeperCount == 0)
        #expect(gateway.requests.isEmpty)
        #expect(coordinator.failure == nil)
    }

    @Test func aNewDeviceWhileListeningChangesNothing() async {
        let observer = observe()
        await startListening()

        session.send(Self.newDevice)
        await handleTheEvents(observer)

        // The turn goes on. A cancelled turn would drop this text.
        transcriber.send(.final("Hello"))
        await waitUntil { coordinator.state == .thinking }
        #expect(log.entries == Self.askCalls)
    }

    @Test func anInterruptionWhileTheSessionStartsSpeaksNoDeniedPermission() async {
        let observer = observe()
        defer { observer.cancel() }
        microphone.granted = false
        let gate = Gate()
        session.activationGate = gate
        coordinator.trigger()
        await waitUntil { gate.isWaiting }

        session.send(.interruptionBegan)
        // The stop stops the speaker first, so this entry shows that the event was handled.
        await waitUntil { log.entries.contains("speaker.stop") }
        gate.open()

        await waitUntil { coordinator.state == .idle }
        // A phone call has the audio, so the sentence of the denied permission is not spoken (ADR 0043).
        // The turn never got the session, so no engine runs and nothing is released.
        #expect(log.entries == ["permission", "activate(default, mixed)", "speaker.stop"])
        #expect(speaker.sentences.isEmpty)
        // The permission was denied before the interruption, so its failure stays on the screen.
        #expect(coordinator.failure == .microphoneDenied)
    }

    @Test func anInterruptionStopsAnErrorSentenceAtOnce() async {
        let observer = observe()
        defer { observer.cancel() }
        let error = FakeAudioError(message: "recognition failed")
        let gate = Gate()
        speaker.finishGate = gate
        await startListening()
        transcriber.fail(error)
        await waitUntil { gate.isWaiting }

        session.send(.interruptionBegan)

        // `stopNow()` ends the wait. The test does not open the gate.
        await waitUntil { coordinator.state == .idle }
        let failure = TurnFailure.transcriber(String(describing: error))
        #expect(log.entries == Self.startCalls + [
            "transcriber.cancel",
            "speak(\(failure.spokenSentence))",
            "speaker.wait",
            "speaker.stop",
            "engine.stop",
        ])
        // The failure came before the interruption, so it stays.
        #expect(coordinator.failure == failure)
    }

    // MARK: thinking

    @Test func anInterruptionWhileThinkingStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await ask()

        session.send(.interruptionBegan)

        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries == Self.askCalls + ["speaker.stop", "engine.stop"])
        #expect(coordinator.failure == nil)
        // No answer was spoken, so there are no answer times.
        #expect(coordinator.lastAnswerTimings == nil)
    }

    @Test func aLostRouteWhileThinkingStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await ask()

        session.send(Self.routeLost)

        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries == Self.askCalls + ["speaker.stop", "engine.stop", "deactivate"])
        #expect(coordinator.failure == nil)
        #expect(coordinator.lastAnswerTimings == nil)
    }

    @Test func aNewDeviceWhileThinkingChangesNothing() async {
        let observer = observe()
        await ask()

        session.send(Self.newDevice)
        await handleTheEvents(observer)

        // The answer is still read. A cancelled turn would drop it.
        gateway.send(.delta("Hello there, how are you today? I am"))
        await waitUntil { coordinator.state == .speaking }
        #expect(!gateway.lastStreamWasCancelled)
        #expect(log.entries == Self.askCalls + ["speak(\(Self.firstSentence))"])
    }

    // MARK: speaking

    @Test func anInterruptionWhileSpeakingStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await startSpeaking()

        session.send(.interruptionBegan)

        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries == Self.askCalls + ["speak(\(Self.firstSentence))", "speaker.stop", "engine.stop"])
        #expect(coordinator.failure == nil)
        // The answer has ended, so its times stay for the Home screen.
        #expect(coordinator.lastAnswerTimings == TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .seconds(1)))
    }

    @Test func aLostRouteWhileSpeakingStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await startSpeaking()

        session.send(Self.routeLost)

        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries == Self.askCalls + ["speak(\(Self.firstSentence))", "speaker.stop", "engine.stop", "deactivate"])
        #expect(coordinator.failure == nil)
        #expect(coordinator.lastAnswerTimings == TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .seconds(1)))
    }

    @Test func aNewDeviceWhileSpeakingChangesNothing() async {
        let observer = observe()
        await startSpeaking()

        session.send(Self.newDevice)
        await handleTheEvents(observer)

        // The answer ends as usual, and the turn listens for a follow-up question.
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
        #expect(log.entries.suffix(5) == ["speak(\(Self.firstSentence))", "speak(I am)", "speaker.wait", "cue(start)", "transcribe(en-US)"])
        #expect(!log.entries.contains("speaker.stop"))
    }

    @Test func anInterruptionStopsTheLastSentenceAtOnce() async {
        let observer = observe()
        defer { observer.cancel() }
        let gate = Gate()
        speaker.finishGate = gate
        await startSpeaking()
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
        await waitUntil { gate.isWaiting }

        session.send(.interruptionBegan)

        // `stopNow()` ends the wait. The test does not open the gate.
        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(4) == ["speak(I am)", "speaker.wait", "speaker.stop", "engine.stop"])
    }

    // MARK: idle, and a turn that already ends

    @Test func eventsInIdleChangeNothing() async {
        let observer = observe()

        session.send(.interruptionBegan)
        session.send(.interruptionEnded(shouldResume: true))
        session.send(Self.routeLost)
        session.send(Self.newDevice)
        await handleTheEvents(observer)

        #expect(log.entries.isEmpty)
        #expect(coordinator.state == .idle)
        #expect(coordinator.failure == nil)

        // They do not touch the next turn either: a press while listening ends it, and it releases the session.
        await startListening()
        coordinator.trigger()
        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop", "deactivate"])
    }

    @Test func theNextTurnCanBeStoppedAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        await startListening()
        session.send(.interruptionBegan)
        await waitUntil { coordinator.state == .idle }

        // The interruption has ended. The user starts a new turn, and then folds the glasses.
        session.send(.interruptionEnded(shouldResume: true))
        await startListening()
        session.send(Self.routeLost)

        await waitUntil { coordinator.state == .idle }
        // The second turn releases the session, because only the first one was interrupted.
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop"]
            + Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop", "deactivate"])
    }

    @Test func anEventWhileTheTurnEndsDoesNotCleanUpAgain() async {
        let observer = observe()
        let release = Gate()
        session.deactivationGate = release
        await startListening()
        session.send(Self.routeLost)
        // The turn waits for iOS to release the session.
        await waitUntil { release.isWaiting }

        session.send(Self.routeLost)
        session.send(.interruptionBegan)
        await handleTheEvents(observer)
        release.open()

        await waitUntil { coordinator.state == .idle }
        // One stop and one release only.
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop", "deactivate"])
    }
}
