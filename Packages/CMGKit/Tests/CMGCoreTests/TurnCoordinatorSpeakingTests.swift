import CMGCore
import Testing

/// Tests of the thinking and speaking phases of `TurnCoordinator`: the rows of the "Turn state machine" table
/// in docs/PLAN.md that start in thinking or speaking, the follow-up question, barge-in (the user interrupts
/// the answer), the failures of the answer, the times of "end of speech", "first text" and "first sound", and the
/// times of the last answer that stay while a follow-up question runs.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorSpeakingTests {
    /// The first sentence of the answer that `streamTheAnswer()` sends.
    private static let firstSentence = "Hello there, how are you today?"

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
        session = FakeAudioSession(log: log, routeAfterActivation: .none)
        cues = FakeCues(log: log)
        microphone = FakeMicrophonePermission(log: log)
        speech = FakeSpeechPermission(log: log)
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session),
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

    /// Presses the talk button, says `question` as a final text, and waits until the question is sent.
    private func ask(_ question: String = "Hello") async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final(question))
        await waitUntil { coordinator.state == .thinking }
    }

    /// Sends the answer in two pieces. The first sentence is complete after the second piece, and "I am" is left.
    private func streamTheAnswer() {
        gateway.send(.delta("Hello there, how are"))
        gateway.send(.delta(" you today? I am"))
    }

    /// Ends the answer as the gateway does: `done`, then the end of the stream.
    private func finishTheAnswer() {
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
    }

    /// Waits until the coordinator listens for the next question: the transcriber runs and the no-speech timer waits.
    private func waitForTheNextQuestion() async {
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    // MARK: thinking + first complete sentence

    @Test func theFirstCompleteSentenceStartsSpeaking() async {
        await ask()
        gateway.send(.turnStarted(id: "turn-1"))
        gateway.send(.delta("Hello there, how are"))
        await waitUntil { coordinator.answer == "Hello there, how are" }
        // No sentence is complete yet.
        #expect(coordinator.state == .thinking)
        #expect(speaker.sentences.isEmpty)

        gateway.send(.delta(" you today? I am"))

        await waitUntil { coordinator.state == .speaking }
        #expect(speaker.sentences == [Self.firstSentence])
        #expect(coordinator.answer == "Hello there, how are you today? I am")
    }

    // MARK: thinking + trigger

    @Test func triggerWhileThinkingDoesNothing() async {
        await ask()
        let entries = log.entries

        coordinator.trigger()
        await settle()

        // ADR 0032: the table has no row for it.
        #expect(coordinator.state == .thinking)
        #expect(log.entries == entries)
        #expect(!gateway.lastStreamWasCancelled)
    }

    // MARK: speaking + last sentence spoken and stream finished

    @Test func afterTheAnswerTheTurnListensForAFollowUp() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        streamTheAnswer()
        finishTheAnswer()

        await waitUntil { gate.isWaiting }
        // `done` sends the rest of the text to the speaker.
        #expect(speaker.sentences == [Self.firstSentence, "I am"])
        #expect(coordinator.state == .speaking)

        gate.open()

        await waitForTheNextQuestion()
        #expect(log.entries.suffix(5) == [
            "speak(\(Self.firstSentence))",
            "speak(I am)",
            "speaker.wait",
            "cue(start)",
            "transcribe(en-US)",
        ])
        // The session stays active for the follow-up question.
        #expect(!log.entries.contains("deactivate"))
        #expect(coordinator.transcript == "")
        #expect(coordinator.answer == "")
    }

    @Test func aFollowUpQuestionIsSent() async {
        await ask("Hello")
        streamTheAnswer()
        finishTheAnswer()
        await waitForTheNextQuestion()

        transcriber.send(.final("And tomorrow?"))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Hello", "And tomorrow?"])
        #expect(log.entries.suffix(3) == ["transcriber.cancel", "cue(confirm)", "startTurn(And tomorrow?)"])
    }

    @Test func aFollowUpWithoutWordsEndsTheTurn() async {
        await ask()
        streamTheAnswer()
        finishTheAnswer()
        await waitForTheNextQuestion()

        clock.advance(by: .seconds(6))

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(4) == ["transcriber.cancel", "cue(end)", "engine.stop", "deactivate"])
        #expect(coordinator.failure == nil)
    }

    @Test func aRecogniserErrorAfterTheAnswerEndsTheTurnWithoutAFailure() async {
        await ask()
        streamTheAnswer()
        finishTheAnswer()
        await waitForTheNextQuestion()

        transcriber.fail(FakeAudioError(message: "no speech"))

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(4) == ["transcriber.cancel", "cue(end)", "engine.stop", "deactivate"])
        #expect(coordinator.failure == nil)
        #expect(coordinator.lastTranscriberError != nil)
    }

    @Test func doneWithoutTextListensForAFollowUp() async {
        await ask()

        finishTheAnswer()

        await waitForTheNextQuestion()
        // There is nothing to speak, so the speaker is not used.
        #expect(log.entries.suffix(3) == ["startTurn(Hello)", "cue(start)", "transcribe(en-US)"])
    }

    // MARK: speaking + trigger (barge-in)

    @Test func triggerWhileSpeakingStopsTheVoiceAndListens() async {
        await ask()
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }

        coordinator.trigger()

        await waitForTheNextQuestion()
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries.suffix(4) == ["speak(\(Self.firstSentence))", "speaker.stop", "cue(start)", "transcribe(en-US)"])
        #expect(!log.entries.contains("deactivate"))
        // The next question starts new times.
        #expect(coordinator.timings == TurnTimings())
    }

    @Test func anAnswerPieceQueuedBeforeBargeInIsNotSpoken() async {
        await ask()
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }
        // The coordinator waits for the next event, so this piece is handed to it before the trigger below.
        gateway.send(.delta(" This is the second sentence. "))

        coordinator.trigger()

        await waitForTheNextQuestion()
        #expect(speaker.sentences == [Self.firstSentence])
    }

    @Test func triggerWhileTheLastSentencePlaysListensAtOnce() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        streamTheAnswer()
        finishTheAnswer()
        await waitUntil { gate.isWaiting }

        coordinator.trigger()

        // `stopNow()` ends the wait for the speaker. The test does not open the gate.
        await waitForTheNextQuestion()
        #expect(log.entries.suffix(4) == ["speaker.wait", "speaker.stop", "cue(start)", "transcribe(en-US)"])
    }

    // MARK: thinking or speaking + error

    @Test func aFailedEventWhileThinkingIsSpoken() async {
        let error = GatewayError(code: .unreachable, message: "offline")
        await ask()

        gateway.send(.failed(error))
        gateway.finish()

        await waitUntil { coordinator.state == .idle }
        // Nothing of the answer was queued, so the speaker is not stopped first.
        #expect(log.entries.suffix(5) == [
            "startTurn(Hello)",
            "speak(I can't reach the gateway.)",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .gateway(error))
        // The error sentence is not the first sound of an answer.
        #expect(coordinator.timings?.firstSound == nil)
    }

    @Test func aThrownGatewayErrorIsSpoken() async {
        let error = GatewayError(code: .unreachable, message: "offline")
        await ask()

        gateway.finish(throwing: error)

        await waitUntil { coordinator.state == .idle }
        // Nothing of the answer was queued, so the speaker is not stopped first.
        #expect(log.entries.suffix(5) == [
            "startTurn(Hello)",
            "speak(I can't reach the gateway.)",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .gateway(error))
    }

    @Test func aWrongTokenIsSpoken() async {
        let error = GatewayError(code: .unauthorized, message: "The token is wrong.")
        await ask()

        gateway.finish(throwing: error)

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.contains("speak(The gateway token is wrong. Check it in Settings.)"))
        #expect(coordinator.failure == .gateway(error))
    }

    @Test func anotherThrownErrorSpeaksTheGeneralSentence() async {
        let error = FakeAudioError(message: "broken")
        await ask()

        gateway.finish(throwing: error)

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.contains("speak(Something went wrong. Please try again.)"))
        #expect(coordinator.failure == .gateway(GatewayError(code: .unknown, message: String(describing: error))))
    }

    @Test func aStreamThatEndsWithoutDoneIsAFailure() async {
        await ask()
        streamTheAnswer()

        gateway.finish()

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(5) == [
            "speaker.stop",
            "speak(Something went wrong. Please try again.)",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        if case let .gateway(error) = coordinator.failure {
            #expect(error.code == .invalidResponse)
        } else {
            Issue.record("The failure is \(String(describing: coordinator.failure)), not a gateway error.")
        }
    }

    @Test func aCancellationErrorFromTheGatewayIsAFailure() async {
        await ask()

        // Something outside the app cancelled the request, for example iOS. The coordinator did not cancel it,
        // so the answer is lost and the user must hear that.
        gateway.finish(throwing: CancellationError())

        await waitUntil { coordinator.state == .idle }
        // Nothing of the answer was queued, so the speaker is not stopped first.
        #expect(log.entries.suffix(5) == [
            "startTurn(Hello)",
            "speak(Something went wrong. Please try again.)",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .gateway(GatewayError(code: .unknown, message: String(describing: CancellationError()))))
    }

    @Test func theButtonStopsTheErrorSentenceOfAFailureWhileThinking() async {
        let error = GatewayError(code: .unauthorized, message: "The token is wrong.")
        // The error sentence plays until the speaker is stopped, like a sentence that never ends.
        let gate = Gate()
        speaker.finishGate = gate
        await ask()

        gateway.finish(throwing: error)
        await waitUntil { gate.isWaiting }
        // A sentence plays, so the state is speaking, and a press stops it (ADR 0032).
        #expect(coordinator.state == .speaking)

        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(5) == [
            "speak(The gateway token is wrong. Check it in Settings.)",
            "speaker.wait",
            "speaker.stop",
            "engine.stop",
            "deactivate",
        ])
        // The turn still ends with the failure. It does not listen again.
        #expect(coordinator.failure == .gateway(error))
        #expect(gateway.requests.count == 1)
    }

    @Test func anErrorWhileSpeakingStopsTheAnswerAndIsSpoken() async {
        let error = GatewayError(code: .upstreamOverloaded, message: "overloaded")
        await ask()
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }

        gateway.send(.failed(error))
        gateway.finish()

        await waitUntil { coordinator.state == .idle }
        // The rest of the answer, "I am", is dropped.
        #expect(log.entries.suffix(6) == [
            "speak(\(Self.firstSentence))",
            "speaker.stop",
            "speak(Claude is busy right now. Try again in a moment.)",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .gateway(error))
        // A failed answer is not the last answer. Its times stay in `timings`.
        #expect(coordinator.lastAnswerTimings == nil)
    }

    // MARK: Times

    @Test func theTimesComeFromTheClock() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
        clock.advance(by: .seconds(2))
        transcriber.send(.partial("Hello"))
        await waitUntil { coordinator.transcript == "Hello" && clock.sleeperCount == 2 }
        clock.advance(by: .milliseconds(1_200))
        await waitUntil { coordinator.state == .thinking }

        clock.advance(by: .seconds(1))
        gateway.send(.delta("Hello there, how are"))
        await waitUntil { coordinator.answer == "Hello there, how are" }
        clock.advance(by: .milliseconds(500))
        gateway.send(.delta(" you today? I am"))
        await waitUntil { coordinator.state == .speaking }

        // The clock started at 100 s. A time not measured from the trigger would be 100 s too large.
        #expect(coordinator.timings == TurnTimings(
            endOfSpeech: .milliseconds(3_200),
            firstText: .milliseconds(4_200),
            firstSound: .milliseconds(4_700)
        ))
    }

    @Test func anErrorSentenceIsNotTheFirstSound() async {
        // The first sentence of the answer is queued, but its audio has not started when the error comes.
        speaker.startsSentencesAtOnce = false
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }
        gateway.send(.failed(GatewayError(code: .upstreamOverloaded, message: "overloaded")))
        // The coordinator waits for the error sentence.
        await waitUntil { gate.isWaiting }

        speaker.startSentence()
        gate.open()

        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.timings?.firstSound == nil)
    }

    @Test func aFollowUpQuestionHasItsOwnTimes() async {
        await ask()
        clock.advance(by: .seconds(1))
        streamTheAnswer()
        finishTheAnswer()
        await waitForTheNextQuestion()
        #expect(coordinator.timings == TurnTimings())

        clock.advance(by: .seconds(1))
        transcriber.send(.partial("And tomorrow"))
        await waitUntil { coordinator.transcript == "And tomorrow" && clock.sleeperCount == 2 }
        clock.advance(by: .milliseconds(1_200))

        await waitUntil { coordinator.state == .thinking }
        // Measured from the start of the follow-up listening. From the trigger it would be 3.2 s.
        #expect(coordinator.timings == TurnTimings(endOfSpeech: .milliseconds(2_200)))

        clock.advance(by: .seconds(1))
        gateway.send(.delta("Hello there, how are"))
        await waitUntil { coordinator.answer == "Hello there, how are" }
        clock.advance(by: .milliseconds(500))
        gateway.send(.delta(" you today? I am"))
        await waitUntil { coordinator.state == .speaking }

        // The first answer set its first text and first sound at 1 s. The follow-up records its own.
        #expect(coordinator.timings == TurnTimings(
            endOfSpeech: .milliseconds(2_200),
            firstText: .milliseconds(3_200),
            firstSound: .milliseconds(3_700)
        ))
    }

    @Test func aLateSentenceStartOfAStoppedAnswerIsNotTheFirstSoundOfTheFollowUp() async {
        // The audio of the first sentence has not started when barge-in stops the answer.
        speaker.startsSentencesAtOnce = false
        await ask()
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }
        coordinator.trigger()
        await waitForTheNextQuestion()

        // The start of the stopped sentence arrives late. The `Speaker` contract forbids this call,
        // so this checks that the coordinator ignores it anyway.
        speaker.onSentenceStarted?()
        #expect(coordinator.timings?.firstSound == nil)

        transcriber.send(.final("And tomorrow?"))
        await waitUntil { coordinator.state == .thinking }
        speaker.onSentenceStarted?()
        #expect(coordinator.timings?.firstSound == nil)
    }

    // MARK: The times of the last answer

    @Test func theTimesOfASpokenAnswerStayUntilTheNextAnswerEnds() async {
        await ask()
        clock.advance(by: .seconds(1))
        gateway.send(.delta("Hello there, how are"))
        await waitUntil { coordinator.answer == "Hello there, how are" }
        clock.advance(by: .milliseconds(500))
        gateway.send(.delta(" you today? I am"))
        await waitUntil { coordinator.state == .speaking }
        let firstAnswer = TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .milliseconds(1_500))
        #expect(coordinator.timings == firstAnswer)
        // The answer has not ended yet.
        #expect(coordinator.lastAnswerTimings == nil)

        finishTheAnswer()
        await waitForTheNextQuestion()

        // The follow-up question starts new times. The times of the answer stay.
        #expect(coordinator.timings == TurnTimings())
        #expect(coordinator.lastAnswerTimings == firstAnswer)

        transcriber.send(.final("And tomorrow?"))
        await waitUntil { coordinator.state == .thinking }
        clock.advance(by: .seconds(2))
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }
        // The second answer still plays.
        #expect(coordinator.lastAnswerTimings == firstAnswer)

        finishTheAnswer()
        await waitForTheNextQuestion()

        #expect(coordinator.lastAnswerTimings == TurnTimings(endOfSpeech: .zero, firstText: .seconds(2), firstSound: .seconds(2)))
    }

    @Test func theTimesOfAnAnswerStoppedByBargeInStay() async {
        await ask()
        clock.advance(by: .seconds(1))
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }

        coordinator.trigger()

        await waitForTheNextQuestion()
        #expect(coordinator.timings == TurnTimings())
        #expect(coordinator.lastAnswerTimings == TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .seconds(1)))
    }

    @Test func anAnswerStoppedBeforeItsFirstSoundKeepsTheTimesOfTheLastAnswer() async {
        await ask()
        clock.advance(by: .seconds(1))
        streamTheAnswer()
        finishTheAnswer()
        await waitForTheNextQuestion()
        let firstAnswer = TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .seconds(1))
        #expect(coordinator.lastAnswerTimings == firstAnswer)

        // The first sentence of the next answer is queued, but its audio has not started.
        speaker.startsSentencesAtOnce = false
        transcriber.send(.final("And tomorrow?"))
        await waitUntil { coordinator.state == .thinking }
        streamTheAnswer()
        await waitUntil { coordinator.state == .speaking }

        // Barge-in before the first sound: the user heard nothing of this answer.
        coordinator.trigger()

        await waitForTheNextQuestion()
        // ADR 0030: the times of the last answer that was heard stay.
        #expect(coordinator.lastAnswerTimings == firstAnswer)
    }
}
