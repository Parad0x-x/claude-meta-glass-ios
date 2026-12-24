import CMGCore
import Foundation
import Testing

/// When the app listens for "Hey Aternis" around an answer that plays with the voice of the gateway (ADRs 0044, 0046 and 0049).
/// The listener and the transcriber of the question share one microphone tap, so they must never listen together.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct WakePhraseGateTests {
    private static let glassesRoute = AudioRoute(
        inputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)],
        outputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)]
    )
    private static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )

    private let log = CallLog()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let cues: FakeCues
    private let clock = TestClock()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator
    private let listener = FakeListener()

    /// Notes when it listens. As the real one, it stops before it reports the phrase.
    @MainActor
    private final class FakeListener: TriggerSource {
        let events: AsyncStream<TriggerKind>
        private let continuation: AsyncStream<TriggerKind>.Continuation
        private(set) var isListening = false
        /// How often it started to listen.
        private(set) var starts = 0

        init() {
            (events, continuation) = AsyncStream.makeStream()
        }

        func start() {
            guard !isListening else {
                return
            }
            isListening = true
            starts += 1
        }

        func stop() {
            isListening = false
        }

        func hearPhrase() {
            stop()
            continuation.yield(.wakePhrase)
        }
    }

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        let microphone = FakeMicrophonePermission(log: log)
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        cues = FakeCues(log: log)
        voice = VoiceSession(
            session: session, engine: FakeEngine(log: log), microphone: microphone, ownership: AudioOwnership(), clock: clock)
        coordinator = TurnCoordinator(
            voice: voice,
            cues: cues,
            microphone: microphone,
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            wantsAnswerAudio: { true },
            sessionID: "session-1"
        )
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { false })
        // The transcriber takes the tap right after the start cue. A listener that stops later would take it away again.
        cues.onPlay = { [listener] cue in
            #expect(cue != .start || !listener.isListening)
        }
    }

    private func arm() async {
        await voice.setArmed(true)
        await waitUntil { listener.isListening }
    }

    /// Says the phrase and a question, and returns while the sound of the answer plays.
    private func askUntilTheAnswerPlays(_ answer: String = "Paris is in France.") async -> Gate {
        let sound = Gate()
        speaker.finishGate = sound
        listener.hearPhrase()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("A question"))
        await waitUntil { coordinator.state == .thinking }
        #expect(!listener.isListening)
        gateway.send(.delta(answer))
        gateway.send(.audio(AnswerAudio(text: answer, pcm: Data(count: 4))))
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
        await waitUntil { sound.isWaiting && listener.isListening }
        #expect(coordinator.state == .speaking)
        return sound
    }

    private func waitForTheNextQuestion() async {
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    /// The user says nothing after the answer, so the turn ends.
    private func sayNothing() async {
        await waitForTheNextQuestion()
        #expect(!listener.isListening)
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }
    }

    @Test func itListensWhileTheAnswerPlaysAndAfterTheTurnButNotDuringAQuestion() async {
        await arm()
        let sound = await askUntilTheAnswerPlays()

        sound.open()
        await sayNothing()

        await waitUntil { listener.isListening }
        // Once for armed mode, once for the answer and once after the turn.
        #expect(listener.starts == 3)
    }

    @Test func aPressDuringTheAnswerTurnsItOffUntilTheTurnEnds() async {
        await arm()
        _ = await askUntilTheAnswerPlays()

        coordinator.trigger(from: .button)

        await waitForTheNextQuestion()
        await settle()
        #expect(listener.starts == 2)
        await sayNothing()
        await waitUntil { listener.isListening }
        #expect(listener.starts == 3)
    }

    @Test func thePhraseStopsTheAnswerAndTheAppListensAsAfterThePhraseInIdle() async {
        await arm()
        listener.hearPhrase()
        await waitForTheNextQuestion()
        let stepsInIdle = Array(log.entries.suffix(2))
        coordinator.trigger(from: .button)
        await waitUntil { coordinator.state == .idle && listener.isListening }
        _ = await askUntilTheAnswerPlays()

        listener.hearPhrase()

        await waitForTheNextQuestion()
        // A question said in the same breath loses the same words as in idle.
        #expect(stepsInIdle == ["cue(start)", "transcribe(en-US)"])
        #expect(log.entries.suffix(4) == ["speaker.wait", "speaker.stop"] + stepsInIdle)
        #expect(coordinator.transcript.isEmpty)
        transcriber.send(.final("What about Paris?"))
        await waitUntil { gateway.requests.last?.text == "What about Paris?" }
    }

    /// The microphone of the glasses can hear the answer, and nobody can tell that voice from the one of the user.
    @Test func anAnswerThatSaysTheNameDoesNotStopItselfAndItListensAgain() async {
        await arm()
        let sound = await askUntilTheAnswerPlays("I am Aternis.")

        listener.hearPhrase()

        await waitUntil { listener.isListening }
        #expect(coordinator.lastTrigger == TriggerRecord(kind: .wakePhrase, result: .ignoredCommand))
        #expect(coordinator.state == .speaking)
        #expect(!log.entries.contains("speaker.stop"))
        #expect(listener.starts == 3)
        sound.open()
        await sayNothing()
        await waitUntil { listener.isListening }
    }

    @Test func thePhraseAtTheEndOfTheAnswerDoesNotStopTheNextQuestion() async {
        await arm()
        let sound = await askUntilTheAnswerPlays()

        // Both arrive at the same time, so the phrase can find the end of the answer or the next question.
        sound.open()
        listener.hearPhrase()

        await waitForTheNextQuestion()
        await settle()
        #expect(coordinator.state == .listening)
        #expect(log.entries.filter { $0 == "transcribe(en-US)" }.count == 2)
        #expect(listener.starts == 2)
    }

    /// The end of the turn releases the session, so that the music plays on, and armed mode takes it again.
    @Test(arguments: [false, true])
    func withMusicItListensAgainOnlyWhenArmedModeHasTheAudioBack(isInterrupted: Bool) async {
        session.otherAudioPlays = true
        await arm()
        let sound = await askUntilTheAnswerPlays()
        let release = Gate(), takeAgain = Gate()
        session.deactivationGate = release
        session.activationGate = takeAgain
        if isInterrupted {
            listener.hearPhrase()
        } else {
            sound.open()
        }
        await waitForTheNextQuestion()
        clock.advance(by: .seconds(6))
        await waitUntil { release.isWaiting }
        await settle()
        #expect(!listener.isListening)

        // The turn is over now, but the glasses microphone is not there yet.
        release.open()
        await waitUntil { coordinator.state == .idle && takeAgain.isWaiting }
        await settle()
        #expect(voice.armedState == .starting)
        #expect(!listener.isListening)

        takeAgain.open()
        await waitUntil { listener.isListening }
        #expect(voice.armedState == .armed)
        // The music paused once and plays on once.
        #expect(log.entries.filter { $0.hasPrefix("activate") || $0 == "deactivate" } == [
            "activate(default, mixed)", "activate(default, exclusive)", "deactivate", "activate(default, mixed)",
        ])
        #expect(listener.starts == 3)
    }

    /// Also when somebody says the phrase just as the call comes in.
    @Test(arguments: [false, true])
    func aCallDuringTheAnswerKeepsItOffUntilTheCallEnds(isPhraseHeard: Bool) async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        await arm()
        _ = await askUntilTheAnswerPlays()

        session.send(.interruptionBegan)
        if isPhraseHeard {
            listener.hearPhrase()
        }
        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(voice.armedState == .paused)
        #expect(!listener.isListening)

        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { listener.isListening }
        #expect(listener.starts == 3)
    }

    @Test func glassesFoldedDuringTheAnswerKeepItOffUntilTheyAreBack() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        await arm()
        _ = await askUntilTheAnswerPlays()

        session.routeAfterActivation = Self.phoneRoute
        session.send(.routeChanged(Self.phoneRoute, reason: .oldDeviceUnavailable))
        await waitUntil { coordinator.state == .idle && voice.armedState == .stopped(.noGlasses) }
        await settle()
        #expect(!listener.isListening)

        session.routeAfterActivation = Self.glassesRoute
        session.send(.routeChanged(Self.glassesRoute, reason: .newDeviceAvailable))
        await waitUntil { listener.isListening }
        #expect(listener.starts == 3)
    }

    private static let airPodsRoute = AudioRoute(
        inputs: [AudioPort(id: "airpods", name: "AirPods Pro", kind: .bluetoothHFP)],
        outputs: [AudioPort(id: "airpods", name: "AirPods Pro", kind: .bluetoothHFP)]
    )

    /// AirPods take the route for a moment, and iOS gives it back to the glasses. The next answer can be interrupted as well.
    @Test func glassesBackDuringTheAnswerTurnItOnAgain() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        await arm()
        let sound = await askUntilTheAnswerPlays()
        session.listedHeadsets = Self.glassesRoute.inputs + Self.airPodsRoute.inputs
        session.routeAfterPreferring = Self.airPodsRoute
        session.send(.routeChanged(Self.airPodsRoute, reason: .newDeviceAvailable))
        await waitUntil { !listener.isListening }
        await settle()
        session.routeAfterPreferring = Self.glassesRoute
        session.send(.routeChanged(Self.glassesRoute, reason: .override))
        await settle()
        #expect(coordinator.state == .speaking)
        #expect(voice.armedState == .armed)
        #expect(listener.isListening)
        sound.open()
        await waitForTheNextQuestion()
        transcriber.send(.final("Second"))
        await waitUntil { coordinator.state == .thinking }
        gateway.send(.delta("Rome is in Italy."))
        gateway.send(.audio(AnswerAudio(text: "Rome is in Italy.", pcm: Data(count: 4))))
        await waitUntil { coordinator.state == .speaking }
        await settle()
        #expect(listener.isListening)
    }

    /// Siri starts the turn. Right after the activation iOS still uses the phone, and the glasses follow a moment later (ADR 0042).
    @Test func itListensDuringTheAnswerWhenTheGlassesCameAfterTheStartOfTheTurn() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.listedHeadsets = Self.glassesRoute.inputs
        session.routeAfterActivation = Self.phoneRoute
        coordinator.trigger(from: .appIntent)
        await waitUntil { transcriber.isTranscribing }
        session.routeAfterActivation = Self.glassesRoute
        session.send(.routeChanged(Self.glassesRoute, reason: .override))
        await settle()
        transcriber.send(.final("A question"))
        await waitUntil { coordinator.state == .thinking }
        gateway.send(.delta("Paris is in France."))
        gateway.send(.audio(AnswerAudio(text: "Paris is in France.", pcm: Data(count: 4))))
        await waitUntil { coordinator.state == .speaking }
        await settle()
        #expect(voice.armedState == .armed)
        #expect(listener.isListening)
    }
}
