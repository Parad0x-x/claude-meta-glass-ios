@testable import CMGCore
import Foundation
import Testing

/// Words of the user over an answer stop it and are the start of the next question (ADR 0052).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TalkOverAnswerTests {
    private static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )
    private static let answer = "The capital of France is Paris, a city on the Seine."

    private let log = CallLog()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator
    private let listener = FakeListener()

    @MainActor
    private final class FakeListener: TriggerSource {
        let events = AsyncStream<TriggerKind> { _ in }
        private(set) var isListening = false

        func start() {
            isListening = true
        }

        func stop() {
            isListening = false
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
            sessionID: "session-1"
        )
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { true })
    }

    private var transcriptions: Int {
        log.entries.filter { $0 == "transcribe(en-US)" }.count
    }

    private var startCues: Int {
        log.entries.filter { $0 == "cue(start)" }.count
    }

    /// Asks a question, and returns while the answer is spoken and the app listens over it.
    private func askUntilTheAnswerPlays(_ answer: String = Self.answer, stopReason: String = "end_turn") async -> Gate {
        await voice.setArmed(true)
        let end = Gate()
        speaker.finishGate = end
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("A question"))
        await waitUntil { coordinator.state == .thinking }
        gateway.send(.delta(answer))
        gateway.send(.done(TurnSummary(stopReason: stopReason, firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
        await waitUntil { end.isWaiting && transcriber.isTranscribing }
        #expect(coordinator.state == .speaking)
        #expect(!listener.isListening)
        return end
    }

    private func hear(_ text: String) async {
        transcriber.send(.partial(text))
        await settle()
    }

    private func wait(_ milliseconds: Int) async {
        clock.advance(by: .milliseconds(milliseconds))
        await settle()
    }

    @Test func wordsOverTheAnswerAreTheNextQuestion() async {
        _ = await askUntilTheAnswerPlays()

        await hear("what about")
        #expect(coordinator.state == .speaking)
        await wait(300)

        #expect(coordinator.state == .listening)
        #expect(coordinator.transcript == "what about")
        #expect(coordinator.lastTrigger == TriggerRecord(kind: .speech, result: .accepted))
        // The same recognition goes on, and nothing beeps into the words.
        #expect(transcriber.isTranscribing)
        #expect(transcriptions == 2)
        #expect(startCues == 1)
        await hear("what about Spain")
        await wait(2_200)
        #expect(gateway.requests.map(\.text) == ["A question", "what about Spain"])
        #expect(!transcriber.isTranscribing)
    }

    @Test func theVoiceOfTheAppIsNotPartOfTheQuestion() async {
        _ = await askUntilTheAnswerPlays()
        await hear("The capital of France is Paris")
        await wait(5_000)
        #expect(coordinator.state == .speaking)

        await hear("The capital of France is Paris no I meant")
        await wait(500)
        await hear("The capital of France is Paris no I meant Germany")
        await wait(2_200)

        #expect(gateway.requests.last?.text == "no I meant Germany")
    }

    /// The recogniser writes a word and takes it back.
    @Test func aWordThatDoesNotStayStopsNothing() async {
        _ = await askUntilTheAnswerPlays()
        await hear("art")
        await wait(600)
        await hear("the")
        await wait(5_000)
        #expect(coordinator.state == .speaking)
        #expect(!log.entries.contains("speaker.stop"))
    }

    /// "Stop" is not a question. The user can ask in the next 6 seconds, and then the turn ends without a word.
    @Test(arguments: ["stop", "Hey Aternis"])
    func theUserOnlyWantsSilence(text: String) async {
        _ = await askUntilTheAnswerPlays()
        await hear(text)
        await wait(700)
        #expect(coordinator.state == .listening)
        await wait(5_000)
        #expect(coordinator.state == .listening)
        await wait(1_000)
        await waitUntil { coordinator.state == .idle }
        #expect(gateway.requests.count == 1)
        #expect(log.entries.contains("cue(end)"))
        #expect(!transcriber.isTranscribing)
        await waitUntil { listener.isListening }
    }

    @Test func aQuestionAfterThePhraseOrAfterStopIsAsked() async {
        _ = await askUntilTheAnswerPlays()
        await hear("Hey Aternis")
        await wait(300)
        await wait(4_000)
        await hear("Hey Aternis what about Spain")
        await wait(2_200)
        #expect(gateway.requests.last?.text == "what about Spain")
    }

    @Test func withoutWordsTheAppListensAsBeforeAndTheListenerComesBack() async {
        let end = await askUntilTheAnswerPlays()
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 && transcriber.isTranscribing }
        await settle()
        #expect(transcriptions == 3)
        await wait(6_000)
        await waitUntil { coordinator.state == .idle && listener.isListening }
        #expect(!transcriber.isTranscribing)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aPressStillStopsTheAnswer() async {
        _ = await askUntilTheAnswerPlays()
        coordinator.trigger()
        await waitUntil { coordinator.state == .listening && startCues == 2 && transcriptions == 3 }
        await settle()
        #expect(transcriber.isTranscribing)
        #expect(coordinator.transcript.isEmpty)
    }

    /// The recogniser gives up after a long silence. The app listens again a second later.
    @Test(arguments: [false, true])
    func aRecogniserThatEndsStartsAgain(fails: Bool) async {
        _ = await askUntilTheAnswerPlays()
        fails ? transcriber.fail(CancellationError()) : transcriber.finish()
        await settle()
        #expect(!transcriber.isTranscribing)
        await wait(1_000)
        #expect(transcriber.isTranscribing)
        await hear("tell me more")
        await wait(300)
        #expect(coordinator.transcript == "tell me more")
        #expect(coordinator.failure == nil)
    }

    @Test func aCallEndsItAtOnce() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        _ = await askUntilTheAnswerPlays()
        session.send(.interruptionBegan)
        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(!transcriber.isTranscribing)
        #expect(clock.sleeperCount == 0)
    }

    /// The microphone of the phone never listens over an answer (ADR 0044).
    @Test func itStopsWhenTheGlassesAreGone() async {
        let events = Task { await coordinator.observeAudioSession() }
        defer {
            events.cancel()
        }
        _ = await askUntilTheAnswerPlays()
        session.routeAfterPreferring = Self.phoneRoute
        session.send(.routeChanged(Self.phoneRoute, reason: .override))
        await settle()
        #expect(coordinator.state == .speaking)
        #expect(!transcriber.isTranscribing)
    }

    // MARK: Sleep

    /// After "you can sleep" the app does not wait for another question. Only a trigger wakes it.
    @Test func afterAGoodbyeTheAppDoesNotListenForMore() async {
        let end = await askUntilTheAnswerPlays("Very good, sir.", stopReason: "end_conversation")
        end.open()
        await waitUntil { coordinator.state == .idle && listener.isListening }
        #expect(log.entries.last { $0.hasPrefix("cue") } == "cue(end)")
        #expect(startCues == 1)
        #expect(!transcriber.isTranscribing)

        // The next conversation goes on as always.
        let next = await askUntilTheAnswerPlays()
        next.open()
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
    }

    @Test func wordsOverTheGoodbyeGoOnWithTheConversation() async {
        _ = await askUntilTheAnswerPlays("Very good, sir.", stopReason: "end_conversation")
        await hear("wait one more thing about Spain")
        await wait(300)
        await wait(2_200)
        #expect(gateway.requests.last?.text == "wait one more thing about Spain")
    }
}
