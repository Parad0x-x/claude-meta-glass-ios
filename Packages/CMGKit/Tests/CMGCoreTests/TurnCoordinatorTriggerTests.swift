import CMGCore
import Testing

/// Tests of `trigger(from:)`: what a trigger gets back, and the guard for triggers that do not use the
/// talk button, such as the App Intent or a tap on the glasses (ADR 0033).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorTriggerTests {
    private let log = CallLog()
    private let ownership = AudioOwnership()
    private let transcriber: FakeTranscriber
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let coordinator: TurnCoordinator

    init() {
        transcriber = FakeTranscriber(log: log)
        gateway = FakeGateway(log: log)
        coordinator = TurnCoordinator(
            voice: makeVoiceSession(
                log: log,
                session: FakeAudioSession(log: log, routeAfterActivation: .none),
                ownership: ownership
            ),
            cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: FakeSpeaker(log: log),
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            sessionID: "session-1"
        )
    }

    /// Starts a turn and waits until the transcriber runs and the no-speech timer waits.
    private func startListening() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    @Test func aTriggerInIdleIsAccepted() async {
        #expect(coordinator.lastTrigger == nil)

        #expect(coordinator.trigger(from: .appIntent) == .accepted)

        #expect(coordinator.state == .listening)
        #expect(coordinator.lastTrigger == TriggerRecord(kind: .appIntent, result: .accepted))
    }

    @Test func theTalkButtonIsTheDefaultKind() {
        coordinator.trigger()

        #expect(coordinator.lastTrigger == TriggerRecord(kind: .button, result: .accepted))
    }

    @Test func aTriggerWhileTheAudioCheckOwnsTheAudioIsRefused() {
        ownership.claim(.audioCheck)

        #expect(coordinator.trigger(from: .appIntent) == .audioInUse)

        #expect(coordinator.state == .idle)
        #expect(coordinator.lastTrigger == TriggerRecord(kind: .appIntent, result: .audioInUse))
        #expect(log.entries.isEmpty)
        #expect(ownership.owner == .audioCheck)
    }

    @Test func aTriggerWhileThinkingIsReportedAsIgnored() async {
        await startListening()
        transcriber.send(.final("Hello"))
        await waitUntil { coordinator.state == .thinking }

        #expect(coordinator.trigger(from: .mediaButton) == .ignoredWhileThinking)

        #expect(coordinator.state == .thinking)
        #expect(coordinator.lastTrigger == TriggerRecord(kind: .mediaButton, result: .ignoredWhileThinking))
    }

    /// Glasses that notice when they are taken off or put on can send these commands with no tap. Then the app must
    /// not record what people nearby say (ADR 0041).
    @Test(arguments: [TriggerKind.playCommand, .pauseCommand])
    func aCommandThatAHeadsetSendsByItselfStartsNoTurn(kind: TriggerKind) async {
        #expect(coordinator.trigger(from: kind) == .ignoredCommand)

        #expect(coordinator.state == .idle)
        // The Home screen still shows that the command arrived.
        #expect(coordinator.lastTrigger == TriggerRecord(kind: kind, result: .ignoredCommand))
        #expect(log.entries.isEmpty)
        #expect(ownership.owner == nil)
    }

    @Test func aCommandThatAHeadsetSendsByItselfDoesNotInterruptTheAnswer() async {
        await startListening()
        transcriber.send(.final("Hello"))
        await waitUntil { gateway.requests.count == 1 }
        gateway.send(.delta("Hello there, how are you today? I am"))
        await waitUntil { coordinator.state == .speaking }

        #expect(coordinator.trigger(from: .pauseCommand) == .ignoredCommand)

        #expect(coordinator.state == .speaking)
        #expect(!log.entries.contains("speaker.stop"))
    }

    // MARK: The wake phrase (ADR 0049)

    /// Asks a question and returns while the answer is spoken and more of it can come.
    private func startSpeaking(_ answer: String) async {
        await startListening()
        transcriber.send(.final("Hello"))
        await waitUntil { gateway.requests.count == 1 }
        gateway.send(.delta(answer))
        await waitUntil { coordinator.state == .speaking }
    }

    @Test func theWakePhraseStopsTheAnswerAndItsRequest() async {
        await startSpeaking("Hello there, how are you today? I am")

        #expect(coordinator.trigger(from: .wakePhrase) == .accepted)

        #expect(log.entries.last == "speaker.stop")
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        #expect(gateway.lastStreamWasCancelled)
    }

    @Test func theWakePhraseDoesNotStopAnAnswerThatSaysTheName() async {
        await startSpeaking("Hello there, how are you today? I am Ater")
        gateway.send(.delta("nis"))
        await waitUntil { coordinator.answer.hasSuffix("Aternis") }

        #expect(coordinator.trigger(from: .wakePhrase) == .ignoredCommand)

        #expect(coordinator.state == .speaking)
        #expect(!log.entries.contains("speaker.stop"))
        // A press is never the app's own voice.
        #expect(coordinator.trigger(from: .button) == .accepted)
    }

    @Test func theWakePhraseWhileListeningDoesNotStopTheQuestion() async {
        await startListening()

        #expect(coordinator.trigger(from: .wakePhrase) == .ignoredCommand)

        await settle()
        #expect(coordinator.state == .listening)
        #expect(transcriber.isTranscribing)
    }

    @Test func aTurnThatIsStoppedBeforeTheSessionStartsReleasesTheAudio() async {
        coordinator.trigger()
        // The turn task has not run yet, so the session was never activated.
        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }

        #expect(!log.entries.contains("activate(default, mixed)"))
        #expect(ownership.owner == nil)
    }

    @Test func theTurnReleasesTheAudioAfterItsCleanup() async {
        await startListening()
        #expect(ownership.owner == .voice)

        #expect(coordinator.trigger() == .accepted)

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.last == "deactivate")
        #expect(ownership.owner == nil)
    }
}
