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
    private func askUntilTheAnswerPlays(
        _ answer: String = Self.answer,
        stopReason: String = "end_turn",
        isStart: Bool = false
    ) async -> Gate {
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
        // The app has spoken for a while. The microphone would have heard it by now.
        await wait(isStart ? 0 : 2_500)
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
        _ = await askUntilTheAnswerPlays(isStart: true)
        await hear("The capital of France is Paris")
        await wait(5_000)
        #expect(coordinator.state == .speaking)

        await hear("The capital of France is Paris no I meant")
        await wait(1_000)
        await hear("The capital of France is Paris no I meant Germany")
        await wait(2_200)

        #expect(gateway.requests.last?.text == "no I meant Germany")
    }

    /// Wrong words at the start of the first answer: the microphone may hear the app, and the text is right a moment later.
    @Test func aWrongStartOfTheVoiceOfTheAppStopsNothing() async {
        _ = await askUntilTheAnswerPlays(isStart: true)
        await hear("The cap it all")
        await wait(800)
        await hear("The capital of France")
        await wait(5_000)
        #expect(coordinator.state == .speaking)
        #expect(!log.entries.contains("speaker.stop"))
    }

    /// The recogniser writes a word and takes it back.
    @Test func aWordThatDoesNotStayStopsNothing() async {
        _ = await askUntilTheAnswerPlays()
        await hear("art")
        await wait(600)
        await hear("um")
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

    /// The recogniser writes one text for both. "Stop what time is it" would not be a question about the time.
    @Test(arguments: [
        ("stop", "Stop what time is it", "what time is it"),
        ("hold on", "Hold on a second um what about Spain", "what about Spain"),
        ("Hey Aternis", "Hey Aternis what about Spain", "what about Spain"),
        ("wait no", "Wait no meeting on Friday", "no meeting on Friday"),
        ("hold on that's", "Hold on that's the wrong Paris", "that's the wrong Paris"),
        ("no stop", "No stop what time is it", "what time is it"),
        ("wait a minute", "Wait a minute please what about Spain", "what about Spain"),
    ])
    func stopIsNotPartOfTheQuestionAfterIt(first: String, all: String, question: String) async {
        _ = await askUntilTheAnswerPlays()
        await hear(first)
        await wait(700)
        #expect(coordinator.state == .listening)
        await wait(2_000)
        await hear(all)
        #expect(coordinator.transcript == question)
        await wait(2_200)
        #expect(gateway.requests.last?.text == question)
    }

    @Test func withoutWordsTheAppListensAsBeforeAndTheListenerComesBack() async {
        let end = await askUntilTheAnswerPlays()
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 && transcriber.isTranscribing }
        await settle()
        #expect(transcriptions == 2)
        await wait(6_000)
        await waitUntil { coordinator.state == .idle && listener.isListening }
        #expect(!transcriber.isTranscribing)
        #expect(clock.sleeperCount == 0)
    }

    @Test func aPressStillStopsTheAnswer() async {
        _ = await askUntilTheAnswerPlays()
        coordinator.trigger()
        await waitUntil { coordinator.state == .listening && startCues == 2 }
        await settle()
        #expect(transcriber.isTranscribing)
        #expect(coordinator.transcript.isEmpty)
    }

    /// The recogniser gives up after a long silence. The app listens again a second later.
    @Test(arguments: [false, true])
    func aRecogniserThatEndsStartsAgain(fails: Bool) async {
        _ = await askUntilTheAnswerPlays(isStart: true)
        fails ? transcriber.fail(CancellationError()) : transcriber.finish()
        await settle()
        #expect(!transcriber.isTranscribing)
        await wait(1_000)
        #expect(transcriber.isTranscribing)
        await hear("tell me more")
        await wait(1_000)
        #expect(coordinator.transcript == "tell me more")
        #expect(coordinator.failure == nil)
    }

    /// The user starts in the last moment of the answer, or presses the button while speaking.
    @Test(arguments: [false, true])
    func wordsJustBeforeTheEndAreKept(isPress: Bool) async {
        let end = await askUntilTheAnswerPlays()
        await hear("what about")
        if isPress {
            coordinator.trigger()
        } else {
            end.open()
        }
        await waitUntil { coordinator.state == .listening }
        await settle()
        #expect(coordinator.transcript == "what about")
        #expect(startCues == 1)
        await hear("what about Spain")
        await wait(2_200)
        #expect(gateway.requests.last?.text == "what about Spain")
        #expect(transcriptions == 2)
    }

    /// The gateway hears that the voice of the app can be in the sound, and nothing from long before the words (ADR 0063).
    @Test(arguments: [false, true])
    func wordsOverTheAnswerSayThatTheAppSpoke(isPress: Bool) async {
        _ = await askUntilTheAnswerPlays()
        #expect(gateway.requests.first?.voice?.overAnswer == nil)
        for value: Float in [0.1, 0.1, 0.1, 0.2, 0.3, 0.4] {
            transcriber.speak(value)
        }
        await hear("what about")
        transcriber.speak(0.5)
        if isPress {
            coordinator.trigger()
        }
        await wait(300)
        transcriber.speak(0.6)
        await hear("what about Spain")
        await wait(2_200)

        #expect(gateway.requests.last?.text == "what about Spain")
        #expect(gateway.requests.last?.voice?.overAnswer == true)
        #expect(gateway.requests.last?.voice?.data == [0.1, 0.2, 0.3, 0.4, 0.5, 0.6].map(pcm).reduce(Data(), +))
    }

    /// The question began after the voice of the app, so nothing from before is in the sound.
    @Test(arguments: [nil, "stop"])
    func aQuestionAfterTheAnswerHasOnlyItsOwnVoice(hush: String?) async {
        let end = await askUntilTheAnswerPlays()
        transcriber.speak(0.1)
        if let hush {
            await hear(hush)
            await wait(700)
        } else {
            end.open()
        }
        await waitUntil { coordinator.state == .listening }
        await settle()
        for _ in 0 ..< 5 {
            transcriber.speak(0.5)
        }
        await hear("what about Spain")
        await wait(2_200)

        #expect(transcriptions == 2)
        #expect(gateway.requests.last?.text == "what about Spain")
        #expect(gateway.requests.last?.voice?.overAnswer == nil)
        #expect(gateway.requests.last?.voice?.data == (0 ..< 5).map { _ in pcm(0.5) }.reduce(Data(), +))
    }

    /// The words over the answer are the beginning of the question. "Stop" is not, and neither is the voice of the app (ADR 0065).
    @Test(arguments: [("what about", true), ("stop", false), ("The capital of France", false)])
    func glassesThatComeOffAfterTheWordsOverTheAnswer(words: String, isBeginning: Bool) async {
        let end = await askUntilTheAnswerPlays(isStart: !isBeginning)
        let first = voice.wearing
        await hear(words)
        voice.glassesReported(isWorn: false)
        await wait(700)
        end.open()
        await waitUntil { coordinator.state == .listening }
        await settle()
        await hear("\(words) what about Spain")
        await wait(2_200)

        #expect(gateway.requests.count == 2)
        #expect(voice.wearing != first)
        #expect(gateway.requests.last?.voice?.wearing == (isBeginning ? first : voice.wearing))
    }

    /// Nothing was heard, so the same recognition goes on through the start cue, and no first word is lost.
    /// The user goes on a moment after the end. The words must not be sent before that.
    @Test(arguments: [false, true])
    func wordsJustBeforeTheEndAreNotCut(isPress: Bool) async {
        let end = await askUntilTheAnswerPlays()
        await hear("what about")
        await wait(100)
        if isPress {
            coordinator.trigger()
        } else {
            end.open()
        }
        await waitUntil { coordinator.state == .listening }
        await settle()
        await wait(1_000)
        #expect(coordinator.state == .listening)
        await hear("what about Spain")
        await wait(2_200)
        #expect(gateway.requests.map(\.text) == ["A question", "what about Spain"])
    }

    /// The recognition of the answer is old, and may end soon. The user still has the whole time for a question.
    @Test(arguments: [false, true])
    func aRecogniserThatEndsAfterTheAnswerStartsAgain(fails: Bool) async {
        let end = await askUntilTheAnswerPlays()
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 }
        await wait(500)
        fails ? transcriber.fail(CancellationError()) : transcriber.finish()
        await settle()
        #expect(coordinator.state == .listening)
        await hear("tell me more")
        await wait(2_200)
        #expect(gateway.requests.last?.text == "tell me more")
    }

    /// The recogniser can be slower than a short answer.
    @Test func theAppDoesNotAskItsOwnWords() async {
        let end = await askUntilTheAnswerPlays("It is sunny in Austin.", isStart: true)
        await wait(1_500)
        end.open()
        await waitUntil { coordinator.state == .listening }
        await hear("It is sunny in Austin")
        await wait(6_000)
        #expect(gateway.requests.count == 1)
    }

    /// The user repeated a part of an answer, and the app took it for its own voice. A silent answer puts that right.
    @Test func theAppLearnsAgainThatTheGlassesDoNotHearIt() async {
        var end = await askUntilTheAnswerPlays(isStart: true)
        await hear("The capital of France")
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 }
        for isLearned in [false, true] {
            await hear("and Spain")
            await wait(2_200)
            await waitUntil { coordinator.state == .thinking }
            end = Gate()
            speaker.finishGate = end
            gateway.send(.delta(Self.answer))
            gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
            gateway.finish()
            await waitUntil { end.isWaiting && transcriber.isTranscribing }
            await wait(2_500)
            guard isLearned else {
                end.open()
                await waitUntil { coordinator.state == .listening }
                continue
            }
            await hear("why")
            await wait(700)
            #expect(coordinator.state == .listening)
            #expect(coordinator.transcript == "why")
        }
    }

    @Test func theAnswerToAQuestionOfTheAppCanUseItsWords() async {
        let end = await askUntilTheAnswerPlays("There are two of them. Did you mean the landing page or the website?")
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 }
        await settle()
        #expect(transcriptions == 2)
        await hear("the landing page")
        await wait(2_200)
        #expect(gateway.requests.last?.text == "the landing page")
    }

    /// The end of the answer reaches the recogniser late, so the question gets a new recognition.
    @Test func whenTheGlassesHearTheAppTheQuestionStartsClean() async {
        let end = await askUntilTheAnswerPlays(isStart: true)
        await hear("The capital of France is Paris a city")
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 && transcriptions == 3 }
        await settle()
        #expect(coordinator.transcript.isEmpty)
        await hear("what about Spain")
        await wait(2_200)
        #expect(gateway.requests.last?.text == "what about Spain")
    }

    /// The recogniser writes the words of the app in another way after the user spoke.
    @Test func theFirstWordOfTheUserStaysWhenTheWordsBeforeChange() async {
        _ = await askUntilTheAnswerPlays("The meeting is at 5:30 in the main building.", isStart: true)
        await hear("The meeting is at five thirty in the main building what about next")
        await wait(1_000)
        #expect(coordinator.transcript == "what about next")
        await hear("The meeting is at 5:30 in the main building what about next Monday")
        #expect(coordinator.transcript == "what about next Monday")
    }

    @Test func tryAgainOverTheErrorSentenceIsAQuestion() async {
        _ = await askUntilTheAnswerPlays()
        await hear("and Spain")
        await wait(300)
        await wait(2_200)
        await waitUntil { coordinator.state == .thinking }
        gateway.finish(throwing: GatewayError(code: .unknown, message: "x"))
        await waitUntil { coordinator.state == .speaking && transcriber.isTranscribing }
        await hear("try again please")
        await wait(300)
        await wait(2_200)
        #expect(gateway.requests.last?.text == "try again please")
    }

    @Test func wordsOverTheErrorOfTheFirstQuestionAreAQuestion() async {
        await firstQuestionFails()
        await hear("what about Spain then")
        await wait(1_000)
        #expect(coordinator.state == .listening)
        await wait(2_200)
        #expect(gateway.requests.last?.text == "what about Spain then")
    }

    /// The question before went on with the recognition of an answer. That must not look like words over the error.
    @Test func anErrorThatNobodySpeaksOverEndsTheTurn() async {
        let end = await askUntilTheAnswerPlays()
        end.open()
        await waitUntil { coordinator.state == .listening && startCues == 2 }
        await hear("and Spain")
        await wait(2_200)
        await waitUntil { coordinator.state == .thinking }
        speaker.finishGate = nil
        gateway.finish(throwing: GatewayError(code: .unknown, message: "x"))
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure != nil)
    }

    private func firstQuestionFails() async {
        await voice.setArmed(true)
        let end = Gate()
        speaker.finishGate = end
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("A question"))
        await waitUntil { coordinator.state == .thinking }
        gateway.finish(throwing: GatewayError(code: .unknown, message: "x"))
        await waitUntil { coordinator.state == .speaking && end.isWaiting && transcriber.isTranscribing }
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

    @Test func wordsJustBeforeTheEndOfTheGoodbyeGoOnToo() async {
        let end = await askUntilTheAnswerPlays("Very good, sir.", stopReason: "end_conversation")
        await hear("one more thing")
        end.open()
        await settle()
        #expect(coordinator.state == .listening)
        #expect(coordinator.transcript == "one more thing")
    }

    @Test func wordsOverTheGoodbyeGoOnWithTheConversation() async {
        _ = await askUntilTheAnswerPlays("Very good, sir.", stopReason: "end_conversation")
        await hear("wait one more thing about Spain")
        await wait(300)
        await wait(2_200)
        #expect(gateway.requests.last?.text == "wait one more thing about Spain")
    }
}
