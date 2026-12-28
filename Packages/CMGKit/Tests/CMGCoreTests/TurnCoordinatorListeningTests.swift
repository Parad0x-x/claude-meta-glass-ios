@testable import CMGCore
import Foundation
import Observation
import Testing

/// Tests of the listening phase of `TurnCoordinator`: the rows of the "Turn state machine" table
/// in docs/PLAN.md that start in idle or listening, and the timers of "Speech to text".
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorListeningTests {
    /// The calls of a turn until the transcriber starts.
    private static let startCalls = ["permission", "speech-permission", "activate(default, mixed)", "cue(start)", "transcribe(en-US)"]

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

    /// Presses the talk button and waits until the transcriber runs and the no-speech timer waits.
    private func startListening() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    /// Sends a partial text that differs from the last one, and waits until the coordinator
    /// has restarted its timers for it: the silence timer and the longest-sentence timer.
    private func hear(_ text: String) async {
        transcriber.send(.partial(text))
        await waitUntil { coordinator.transcript == text && clock.sleeperCount == 2 }
    }

    // MARK: idle + trigger

    @Test func triggerStartsListening() async {
        coordinator.trigger()

        // At once, so a second press cannot start a second turn.
        #expect(coordinator.state == .listening)
        #expect(coordinator.isBusy)
        await waitUntil { transcriber.isTranscribing }
        #expect(log.entries == Self.startCalls)
    }

    @Test func aNewTurnClearsTheLastOne() async {
        await startListening()
        await hear("What is")
        transcriber.fail(FakeAudioError(message: "recognition failed"))
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure != nil)

        coordinator.trigger()

        #expect(coordinator.failure == nil)
        #expect(coordinator.transcript == "")
        #expect(coordinator.answer == "")
        #expect(coordinator.timings == TurnTimings())
    }

    @Test func theLimits() {
        let limits = ListeningLimits()
        #expect(limits.silence == .milliseconds(2_200))
        #expect(limits.unfinishedExtra == .milliseconds(1_800))
        #expect(limits.voiceHold == .seconds(5))
        #expect(limits.longestSentence == .seconds(120))
        #expect(limits.noSpeech == .seconds(6))
    }

    // MARK: listening + final text

    @Test func silenceAfterTheWordsSendsTheQuestion() async {
        await startListening()
        await hear("Status update")

        clock.advance(by: .milliseconds(2_199))
        // No timer has fired.
        #expect(clock.sleeperCount == 2)

        clock.advance(by: .milliseconds(1))
        await waitUntil { coordinator.state == .thinking }
        #expect(log.entries == Self.startCalls + ["transcriber.cancel", "cue(confirm)", "startTurn(Status update)"])
        // Nobody made a sound that could be kept.
        let voice = TurnVoice(data: Data(), wearing: gateway.requests.first?.voice?.wearing ?? "")
        #expect(gateway.requests == [TurnRequest(sessionID: "session-1", text: "Status update", locale: "en-US", voice: voice)])
        // Every timer has stopped.
        #expect(clock.sleeperCount == 0)
    }

    /// Only the voice of this question goes with it, and nothing of it stays (ADR 0063).
    @Test func aQuestionTakesItsVoiceAlong() async {
        await startListening()
        transcriber.speak(0.25)
        await hear("Status update")
        transcriber.speak(0.5)
        clock.advance(by: .milliseconds(2_200))
        await waitUntil { !gateway.requests.isEmpty }

        #expect(gateway.requests.first?.voice?.data == pcm(0.25) + pcm(0.5))
        #expect(gateway.requests.first?.voice?.overAnswer == nil)
        #expect(transcriber.voice.isEmpty)
    }

    @Test func aChangedPartialRestartsTheSilenceTimer() async {
        await startListening()
        await hear("Status")
        clock.advance(by: .seconds(2))
        await hear("Status update")

        clock.advance(by: .seconds(2))
        // 4 s after "Status", but only 2 s after "Status update".
        #expect(clock.sleeperCount == 2)
        #expect(coordinator.state == .listening)

        clock.advance(by: .milliseconds(200))
        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Status update"])
    }

    @Test func anUnfinishedSentenceWaitsLonger() async {
        await startListening()
        await hear("Yeah, the bill I'm talking about is")

        clock.advance(by: .milliseconds(3_999))
        #expect(clock.sleeperCount == 2)
        #expect(coordinator.state == .listening)

        clock.advance(by: .milliseconds(1))
        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Yeah, the bill I'm talking about is"])
    }

    @Test func punctuationDoesNotRestartTheSilenceTimer() async {
        await startListening()
        await hear("Status update")
        clock.advance(by: .seconds(2))
        // Apple adds the full stop while the user is silent.
        await hear("Status update.")

        clock.advance(by: .milliseconds(200))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Status update."])
    }

    @Test func aCorrectionThatEndsTheSentenceEndsTheLongWait() async {
        await startListening()
        await hear("Add milk,")
        clock.advance(by: .seconds(3))

        transcriber.send(.partial("Add milk."))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Add milk."])
    }

    // MARK: listening + a voice without words

    /// Moves the time to the end of the silence wait, and waits until the coordinator has started a new one.
    private func advanceToANewWait(by duration: Duration) async {
        clock.advance(by: duration)
        #expect(clock.sleeperCount == 1)
        await waitUntil { clock.sleeperCount == 2 }
        #expect(coordinator.state == .listening)
    }

    @Test func aVoiceWithoutWordsStartsTheWaitAgain() async {
        await startListening()
        await hear("Status update")
        // "Ummm", until 0.2 s before the end of the wait.
        transcriber.timeSinceVoice = .milliseconds(200)
        await advanceToANewWait(by: .milliseconds(2_200))

        // Nothing after it. The wait counts from the end of the sound.
        transcriber.timeSinceVoice = .milliseconds(2_200)
        clock.advance(by: .milliseconds(1_999))
        #expect(clock.sleeperCount == 2)
        clock.advance(by: .milliseconds(1))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Status update"])
    }

    @Test func aSoundThatNeverEndsHoldsTheQuestionForFiveSeconds() async {
        await startListening()
        await hear("Status update")
        // A television.
        transcriber.timeSinceVoice = .zero
        await advanceToANewWait(by: .milliseconds(2_200))
        await advanceToANewWait(by: .milliseconds(2_200))

        clock.advance(by: .milliseconds(600))

        await waitUntil { coordinator.state == .thinking }
        #expect(coordinator.timings?.endOfSpeech == .seconds(5))
    }

    @Test func newWordsStartTheFiveSecondsAgain() async {
        await startListening()
        await hear("I want")
        transcriber.timeSinceVoice = .zero
        await advanceToANewWait(by: .seconds(4))
        await hear("I want the bill")

        await advanceToANewWait(by: .milliseconds(2_200))
        await advanceToANewWait(by: .milliseconds(2_200))
        clock.advance(by: .milliseconds(600))

        await waitUntil { coordinator.state == .thinking }
        #expect(coordinator.timings?.endOfSpeech == .seconds(9))
    }

    @Test func theVoiceOfTheWordsDoesNotMakeTheWaitLonger() async {
        await startListening()
        await hear("Status update")
        // The recogniser writes the words a moment after they were said.
        transcriber.timeSinceVoice = .milliseconds(2_500)

        clock.advance(by: .milliseconds(2_200))

        await waitUntil { coordinator.state == .thinking }
    }

    @Test func aLongChosenWaitIsNotCutByTheFiveSeconds() {
        // 4 s chosen, and the sentence is not finished: 5.8 s, with or without a sound.
        let limits = ListeningLimits(silence: .seconds(4))
        for lastVoice in [nil, Duration.seconds(105)] {
            let end = limits.endOfQuestion("I want", locale: "en-US", lastWords: .seconds(100), lastVoice: lastVoice)
            #expect(end == .milliseconds(105_800))
        }
    }

    @Test func theUserChoosesTheSilenceWait() async {
        @MainActor final class Choice {
            var silence = Duration.seconds(1)
        }
        let choice = Choice()
        let coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session, clock: clock),
            cues: cues,
            microphone: microphone,
            speech: speech,
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            limits: { ListeningLimits(silence: choice.silence) }
        )
        // The user changes it in Settings while the app runs.
        choice.silence = .seconds(3)
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
        // Unfinished: 1.8 s longer than the chosen wait.
        transcriber.send(.partial("I want"))
        await waitUntil { coordinator.transcript == "I want" && clock.sleeperCount == 2 }

        clock.advance(by: .milliseconds(4_799))
        #expect(clock.sleeperCount == 2)
        clock.advance(by: .milliseconds(1))

        await waitUntil { coordinator.state == .thinking }
    }

    @Test func anUnchangedPartialDoesNotRestartTheSilenceTimer() async {
        await startListening()
        await hear("Status update")
        clock.advance(by: .seconds(2))
        transcriber.send(.partial("Status update"))
        await settle()

        clock.advance(by: .milliseconds(200))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Status update"])
    }

    @Test func aFinalTextEndsListeningAtOnce() async {
        await startListening()
        await hear("Hel")

        transcriber.send(.final("Hello"))

        await waitUntil { coordinator.state == .thinking }
        #expect(coordinator.transcript == "Hello")
        #expect(log.entries == Self.startCalls + ["transcriber.cancel", "cue(confirm)", "startTurn(Hello)"])
        #expect(gateway.requests.map(\.text) == ["Hello"])
        #expect(clock.sleeperCount == 0)
    }

    @Test func twoMinutesOfWordsEndListening() async {
        await startListening()
        // The 120 s count from the first words, not from the start of listening.
        clock.advance(by: .seconds(5))

        var text = ""
        for second in 1...120 {
            text = (1...second).map { "word\($0)" }.joined(separator: " ")
            await hear(text)
            clock.advance(by: .seconds(1))
        }

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == [text])
    }

    @Test func theEndOfTheTranscriptStreamSendsTheTextSoFar() async {
        await startListening()
        await hear("What is")

        transcriber.finish()

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["What is"])
    }

    @Test func theQuestionIsTrimmed() async {
        await startListening()

        transcriber.send(.final("  Hello \n"))

        await waitUntil { coordinator.state == .thinking }
        #expect(gateway.requests.map(\.text) == ["Hello"])
    }

    @Test func theEndOfSpeechIsMeasuredFromTheTrigger() async {
        await startListening()
        #expect(coordinator.timings == TurnTimings())
        clock.advance(by: .seconds(2))
        await hear("Status update")

        clock.advance(by: .milliseconds(2_200))

        await waitUntil { coordinator.state == .thinking }
        // The clock started at 100 s. A time not measured from the trigger would be 104.2 s.
        #expect(coordinator.timings == TurnTimings(endOfSpeech: .milliseconds(4_200)))
    }

    @Test func everyQuestionUsesTheSessionIDOfTheCoordinator() async {
        let coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session),
            cues: cues,
            microphone: microphone,
            speech: speech,
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" }
        )
        let done = TurnEvent.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: nil, totalMilliseconds: 10))

        // The first turn: a question, its answer, a follow-up question, its answer, then silence.
        coordinator.trigger()
        for question in ["One", "Two"] {
            await waitUntil { transcriber.isTranscribing }
            transcriber.send(.final(question))
            await waitUntil { coordinator.state == .thinking }
            gateway.send(done)
            gateway.finish()
            await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
        }
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }

        // The second turn.
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("Three"))
        await waitUntil { coordinator.state == .thinking }

        #expect(gateway.requests.map(\.text) == ["One", "Two", "Three"])
        let ids = gateway.requests.map(\.sessionID)
        #expect(Set(ids).count == 1)
        #expect(UUID(uuidString: ids[0]) != nil)
    }

    // MARK: listening + no text

    @Test func sixSecondsWithoutWordsEndTheTurn() async {
        await startListening()

        clock.advance(by: .milliseconds(5_999))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + ["transcriber.cancel", "cue(end)", "engine.stop", "deactivate"])
        #expect(gateway.requests.isEmpty)
        #expect(coordinator.failure == nil)
    }

    @Test func aSoundWithoutAnyWordDoesNotHoldTheTurn() async {
        await startListening()
        transcriber.timeSinceVoice = .zero

        clock.advance(by: .seconds(6))

        await waitUntil { coordinator.state == .idle }
        #expect(gateway.requests.isEmpty)
    }

    @Test func aBlankPartialDoesNotStartTheSilenceTimer() async {
        await startListening()
        transcriber.send(.partial(" "))
        await waitUntil { coordinator.transcript == " " }
        await settle()
        // Only the no-speech timer waits.
        #expect(clock.sleeperCount == 1)

        clock.advance(by: .milliseconds(2_200))
        await settle()
        #expect(coordinator.state == .listening)

        clock.advance(by: .milliseconds(3_800))

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + ["transcriber.cancel", "cue(end)", "engine.stop", "deactivate"])
        #expect(gateway.requests.isEmpty)
    }

    @Test func anEmptyFinalTextSendsNothing() async {
        await startListening()

        transcriber.send(.final("  "))

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + ["transcriber.cancel", "cue(end)", "engine.stop", "deactivate"])
        #expect(gateway.requests.isEmpty)
    }

    // MARK: listening + trigger

    @Test func triggerWhileListeningCancelsTheTurn() async {
        await startListening()
        await hear("What is")

        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        // The speaker stops first, so a trigger always cuts a sentence at once.
        #expect(log.entries == Self.startCalls + ["speaker.stop", "transcriber.cancel", "engine.stop", "deactivate"])
        #expect(gateway.requests.isEmpty)
        #expect(clock.sleeperCount == 0)
    }

    @Test func inputsQueuedBeforeACancelAreDropped() async {
        // The final text is queued behind the partial text only when the forwarding task was quicker than
        // the listening loop. That order changes from run to run, so the case runs 20 times. With correct
        // code no run can fail. Without the cancel check, a run with the final text queued fails.
        for _ in 1...20 {
            await startListening()
            let coordinator = coordinator
            withObservationTracking {
                _ = coordinator.transcript
            } onChange: {
                // Runs while the coordinator handles the partial text, before it reads the final text.
                MainActor.assumeIsolated {
                    _ = coordinator.trigger()
                }
            }

            transcriber.send(.partial("What is"))
            transcriber.send(.final("What is the time"))

            await waitUntil { coordinator.state == .idle }
            #expect(coordinator.transcript == "What is")
            #expect(coordinator.timings == TurnTimings())
        }
        #expect(gateway.requests.isEmpty)
    }

    @Test func triggerBeforeTheTranscriberStartsCancelsTheTurn() async {
        let gate = Gate()
        session.activationGate = gate
        coordinator.trigger()
        await waitUntil { gate.isWaiting }

        coordinator.trigger()
        gate.open()

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == ["permission", "speech-permission", "activate(default, mixed)", "speaker.stop", "engine.stop", "deactivate"])
    }

    @Test func triggerWhileTheSessionStartsSpeaksNoDeniedPermission() async {
        microphone.granted = false
        let gate = Gate()
        session.activationGate = gate
        coordinator.trigger()
        await waitUntil { gate.isWaiting }

        coordinator.trigger()
        gate.open()

        await waitUntil { coordinator.state == .idle }
        // The user stopped the turn, so the sentence of the denied permission is not spoken.
        #expect(log.entries == ["permission", "activate(default, mixed)", "speaker.stop", "engine.stop", "deactivate"])
        #expect(speaker.sentences.isEmpty)
        #expect(coordinator.failure == .microphoneDenied)
    }

    @Test func triggerStopsAFailureSentenceAtOnce() async {
        microphone.granted = false
        let gate = Gate()
        speaker.finishGate = gate
        coordinator.trigger()
        await waitUntil { gate.isWaiting }

        coordinator.trigger()

        // `stopNow()` ends the wait. The test does not open the gate.
        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == [
            "permission",
            "activate(default, mixed)",
            "speak(\(TurnFailure.microphoneDenied.spokenSentence))",
            "speaker.wait",
            "speaker.stop",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .microphoneDenied)
    }

    // MARK: Failures

    @Test func deniedSpeechRecognitionIsSpoken() async {
        speech.granted = false
        let gate = Gate()
        speaker.finishGate = gate
        coordinator.trigger()

        await waitUntil { gate.isWaiting }
        // The session stays active until the sentence has been spoken.
        #expect(log.entries == [
            "permission",
            "speech-permission",
            "activate(default, mixed)",
            "speak(\(TurnFailure.speechDenied.spokenSentence))",
            "speaker.wait",
        ])

        gate.open()
        await waitUntil { coordinator.state == .idle }
        #expect(log.entries.suffix(2) == ["engine.stop", "deactivate"])
        #expect(coordinator.failure == .speechDenied)
        #expect(gateway.requests.isEmpty)
    }

    @Test func deniedMicrophoneIsSpoken() async {
        microphone.granted = false

        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == [
            "permission",
            "activate(default, mixed)",
            "speak(\(TurnFailure.microphoneDenied.spokenSentence))",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == .microphoneDenied)
    }

    @Test func aTranscriberErrorIsSpoken() async {
        let error = FakeAudioError(message: "recognition failed")
        let failure = TurnFailure.transcriber(String(describing: error))
        await startListening()

        transcriber.fail(error)

        await waitUntil { coordinator.state == .idle }
        #expect(log.entries == Self.startCalls + [
            "transcriber.cancel",
            "speak(\(failure.spokenSentence))",
            "speaker.wait",
            "engine.stop",
            "deactivate",
        ])
        #expect(coordinator.failure == failure)
        #expect(gateway.requests.isEmpty)
    }

    @Test func aSessionThatCannotStartEndsTheTurn() async {
        let error = FakeAudioError(message: "session refused")
        session.activationError = error

        coordinator.trigger()
        for _ in 0..<9 {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(500))
            await waitUntil { clock.sleeperCount == 0 }
        }

        await waitUntil { coordinator.state == .idle }
        // Nothing can be spoken without an active session.
        #expect(log.entries == ["permission", "speech-permission"] + Array(repeating: "activate(default, mixed)", count: 10))
        #expect(coordinator.failure == .audio(String(describing: error)))
    }

    @Test func aPressWhileTheTurnWaitsForTheSessionEndsItWithNoFailure() async {
        session.activationError = FakeAudioError(message: "session refused")
        coordinator.trigger()
        await waitUntil { clock.sleeperCount == 1 }

        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == nil)
        #expect(clock.sleeperCount == 0)
        #expect(log.entries.filter { $0 == "activate(default, mixed)" }.count == 1)
    }

    // MARK: Audio session

    @Test func observingTheSessionEndsWhenCancelled() async {
        let observer = Task { await coordinator.observeAudioSession() }

        observer.cancel()

        // The suite's time limit fails the test if this never returns.
        await observer.value
    }
}
