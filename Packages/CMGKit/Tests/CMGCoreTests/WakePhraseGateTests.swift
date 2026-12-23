import CMGCore
import Foundation
import Testing

/// When the app listens for "Hey Aternis" around an answer that plays with the voice of the gateway (ADRs 0044 and 0046).
/// The answer comes out of the glasses next to their microphone, so the listener must be off until the turn has ended.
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
        voice = VoiceSession(
            session: session, engine: FakeEngine(log: log), microphone: microphone, ownership: AudioOwnership(), clock: clock)
        coordinator = TurnCoordinator(
            voice: voice,
            cues: FakeCues(log: log),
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
        followWakePhrase(listener, voice: voice, coordinator: coordinator)
    }

    private func arm() async {
        await voice.setArmed(true)
        await waitUntil { listener.isListening }
    }

    /// Says the phrase and a question, and returns while the sound of the answer plays.
    private func askUntilTheAnswerPlays() async -> Gate {
        let sound = Gate()
        speaker.finishGate = sound
        listener.hearPhrase()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("Who are you?"))
        await waitUntil { coordinator.state == .thinking }
        gateway.send(.delta("I am Aternis."))
        gateway.send(.audio(AnswerAudio(text: "I am Aternis.", pcm: Data(count: 4))))
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
        await waitUntil { sound.isWaiting }
        #expect(coordinator.state == .speaking)
        return sound
    }

    /// The user says nothing after the answer, so the turn ends.
    private func sayNothing() async {
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
        #expect(!listener.isListening)
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }
    }

    @Test func itIsOffWhileTheAnswerPlaysAndListensAgainAfterTheTurn() async {
        await arm()
        let sound = await askUntilTheAnswerPlays()
        await settle()
        #expect(!listener.isListening)

        sound.open()
        await sayNothing()

        await waitUntil { listener.isListening }
        // Once for armed mode and once after the turn, and never in between.
        #expect(listener.starts == 2)
    }

    @Test func aPressDuringTheAnswerLeavesItOffUntilTheTurnEnds() async {
        await arm()
        _ = await askUntilTheAnswerPlays()

        coordinator.trigger(from: .button)

        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        await settle()
        #expect(listener.starts == 1)
        await sayNothing()
        await waitUntil { listener.isListening }
        #expect(listener.starts == 2)
    }

    /// The end of the turn releases the session, so that the music plays on, and armed mode takes it again.
    @Test func withMusicItListensAgainOnlyWhenArmedModeHasTheAudioBack() async {
        session.otherAudioPlays = true
        await arm()
        let sound = await askUntilTheAnswerPlays()
        let release = Gate(), takeAgain = Gate()
        session.deactivationGate = release
        session.activationGate = takeAgain
        sound.open()
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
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
        #expect(log.entries.last { $0.hasPrefix("activate") } == "activate(default, mixed)")
        #expect(listener.starts == 2)
    }

    @Test func aCallDuringTheAnswerKeepsItOffUntilTheCallEnds() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        await arm()
        _ = await askUntilTheAnswerPlays()

        session.send(.interruptionBegan)
        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(voice.armedState == .paused)
        #expect(!listener.isListening)

        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { listener.isListening }
        #expect(listener.starts == 2)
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
        #expect(listener.starts == 2)
    }
}
