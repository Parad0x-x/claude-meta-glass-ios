@testable import CMGCore
import Foundation
import Testing

/// Tests of a turn that Aternis starts, with news and without a question (ADR 0066).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct NewsTurnTests {
    private static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )
    private static let gatewayError = GatewayError(code: .upstreamError, message: "broken")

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

    @MainActor
    private final class FakeListener: TriggerSource {
        let events: AsyncStream<TriggerKind>
        private let continuation: AsyncStream<TriggerKind>.Continuation
        private(set) var isListening = false

        init() {
            (events, continuation) = AsyncStream.makeStream()
        }

        func start() {
            isListening = true
        }

        func stop() {
            isListening = false
        }

        func hearPhrase() {
            stop()
            continuation.yield(.wakePhrase)
        }
    }

    /// What `tell` returned. Nil while it runs.
    @MainActor
    private final class Telling {
        var outcome: NewsOutcome?
        var task: Task<Void, Never>?
    }

    /// If nobody talks. The test can change it while the news is on its way.
    @MainActor
    private final class Moment {
        var isGood = true
    }

    private let moment = Moment()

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
            camera: FakeCamera(),
            clock: clock,
            locale: { "en-US" },
            sessionID: "session-1"
        )
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { true })
    }

    private func arm() async {
        await voice.setArmed(true)
        await waitUntil { listener.isListening }
    }

    private func tell(_ id: String = "n12") -> Telling {
        let telling = Telling()
        telling.task = Task { [coordinator, moment] in
            telling.outcome = await coordinator.tell(id) { moment.isGood }
        }
        return telling
    }

    /// Arms, and returns when the request is out.
    private func fetch() async -> Telling {
        await arm()
        let telling = tell()
        await waitUntil { gateway.requests.count == 1 }
        return telling
    }

    private func done(_ stopReason: String = "end_turn") {
        gateway.send(.done(TurnSummary(stopReason: stopReason, firstTokenMilliseconds: 20, totalMilliseconds: 100)))
        gateway.finish()
    }

    private func entries(after count: Int) -> [String] {
        Array(log.entries.dropFirst(count))
    }

    @Test func newsIsSpokenAfterASoftCueAndTheUserCanAnswerIt() async {
        await arm()
        let start = log.entries.count
        let telling = tell()
        await waitUntil { gateway.requests.count == 1 }
        // Until there is something to say, nothing changes: the wake phrase and the button work as always.
        #expect(coordinator.state == .idle)
        #expect(listener.isListening)

        gateway.send(.turnStarted(id: "turn-1"))
        gateway.send(.delta("The landing page is done, sir."))
        done()

        await waitUntil { log.entries.last == "cue(start)" }
        #expect(coordinator.state == .listening)
        #expect(transcriber.isTranscribing)
        #expect(entries(after: start).filter { !$0.hasPrefix("trans") } == [
            "startTurn(news n12)", "cue(news)", "speak(The landing page is done, sir.)", "speaker.wait", "cue(start)",
        ])
        let request = gateway.requests[0]
        #expect(request.sessionID == "session-1")
        #expect(request.news == "n12")
        #expect(request.text == nil)
        #expect(request.locale == "en-US")
        #expect(request.camera == true)
        #expect(request.voice == TurnVoice(data: Data(), wearing: voice.wearing))

        // The answer to the news is an ordinary question.
        #expect(telling.outcome == nil)
        transcriber.send(.final("Publish it"))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests[1].text == "Publish it")
        #expect(gateway.requests[1].news == nil)
        done("end_conversation")
        await waitUntil { telling.outcome == .told }
        #expect(coordinator.state == .idle)
    }

    @Test func aGoodbyeAfterTheNewsGoesStraightBackToArmed() async {
        let telling = await fetch()
        gateway.send(.delta("Good night, sir."))
        done("end_conversation")

        await waitUntil { telling.outcome == .told }
        #expect(coordinator.state == .idle)
        #expect(!log.entries.contains("cue(start)"))
        await waitUntil { listener.isListening }
        #expect(voice.armedState == .armed)
    }

    /// Somebody else has told it already, for example the Siri shortcut.
    @Test func whenThereIsNothingToSayAnyMoreNothingIsHeard() async {
        let telling = await fetch()
        let calls = log.entries
        gateway.send(.turnStarted(id: "turn-1"))
        gateway.send(.delta(" "))
        done()

        await waitUntil { telling.outcome == .nothingToSay }
        #expect(log.entries == calls)
        #expect(coordinator.state == .idle)
        #expect(coordinator.failure == nil)
        #expect(listener.isListening)
    }

    /// Nobody asked, so nobody hears that something went wrong.
    @Test(arguments: [0, 1, 2, 3])
    func aFailureBeforeTheFirstWordIsSilent(kind: Int) async {
        let telling = await fetch()
        let calls = log.entries
        switch kind {
        case 0: gateway.finish(throwing: GatewayError(code: .unreachable, message: "no connection"))
        case 1: gateway.send(.failed(Self.gatewayError))
        case 2: gateway.finish()
        // News cannot ask for the camera.
        default: gateway.send(.look(LookRequest(kind: .photo, duration: .seconds(1))))
        }

        await waitUntil { telling.outcome == .failed }
        #expect(log.entries == calls)
        #expect(coordinator.state == .idle)
        #expect(coordinator.failure == nil)
        #expect(listener.isListening)
    }

    @Test func aFailureInTheMiddleSpeaksNoErrorAndEndsTheTurn() async {
        let telling = await fetch()
        gateway.send(.delta("The landing page is done. It has"))
        gateway.finish(throwing: Self.gatewayError)

        await waitUntil { telling.outcome == .told }
        #expect(speaker.sentences == ["The landing page is done."])
        #expect(!log.entries.contains("speaker.stop"))
        #expect(!log.entries.contains("cue(start)"))
        #expect(coordinator.failure == nil)
        #expect(coordinator.state == .idle)
    }

    // MARK: The question of the user goes first

    @Test(arguments: [true, false])
    func aQuestionThatComesWhileTheNewsIsFetchedWins(isPhrase: Bool) async {
        let telling = await fetch()
        if isPhrase {
            listener.hearPhrase()
        } else {
            coordinator.trigger()
        }

        await waitUntil { telling.outcome == .waits }
        #expect(gateway.lastStreamWasCancelled)
        await waitUntil { transcriber.isTranscribing }
        #expect(!log.entries.contains("cue(news)"))
        transcriber.send(.final("What time is it"))
        await waitUntil { gateway.requests.last?.text == "What time is it" }
    }

    @Test func aPressDuringTheCueWinsAndTheNewsWaits() async {
        cues.onPlay = { [coordinator] cue in
            if cue == .news {
                coordinator.trigger()
            }
        }
        let telling = await fetch()
        gateway.send(.delta("The landing page is done."))

        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        #expect(gateway.lastStreamWasCancelled)
        #expect(speaker.sentences.isEmpty)
        coordinator.trigger()
        await waitUntil { telling.outcome == .waits }
    }

    /// The session needs a moment, for example to pause the music. A press then must not get lost.
    @Test(arguments: [true, false])
    func aPressBeforeTheCueWinsAndTheNewsWaits(isInBeginTurn: Bool) async {
        let telling = await fetch()
        let gate = Gate()
        if isInBeginTurn {
            session.preferGate = gate
        } else {
            session.otherAudioGate = gate
        }
        gateway.send(.delta("The landing page is done."))
        await waitUntil { gate.isWaiting }
        #expect(coordinator.trigger() == .accepted)
        session.preferGate = nil
        session.otherAudioGate = nil
        gate.open()

        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        #expect(gateway.lastStreamWasCancelled)
        #expect(!log.entries.contains("cue(news)"))
        #expect(speaker.sentences.isEmpty)
        coordinator.trigger()
        await waitUntil { telling.outcome == .waits }
    }

    /// The news was on its way when somebody began to talk.
    @Test func newsWaitsWhenTheMomentIsGone() async {
        let telling = await fetch()
        let calls = log.entries
        moment.isGood = false
        gateway.send(.delta("The landing page is done."))

        await waitUntil { telling.outcome == .waits }
        #expect(gateway.lastStreamWasCancelled)
        #expect(log.entries == calls)
        #expect(coordinator.state == .idle)
    }

    /// The glasses were folded while the request was on its way, and its caller has not noticed yet.
    @Test func newsWaitsWhenArmedModeHasEnded() async {
        let telling = await fetch()
        await voice.setArmed(false)
        gateway.send(.delta("The landing page is done."))

        await waitUntil { telling.outcome == .waits }
        #expect(gateway.lastStreamWasCancelled)
        #expect(coordinator.state == .idle)
        #expect(!log.entries.contains("cue(news)"))
    }

    @Test func newsInterruptsNoTurn() async {
        await arm()
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }

        #expect(await coordinator.tell("n12") { true } == .waits)
        #expect(gateway.requests.isEmpty)
    }

    @Test func newsIsOnlyForArmedMode() async {
        #expect(await coordinator.tell("n12") { true } == .waits)
        #expect(gateway.requests.isEmpty)
    }

    @Test func wordsOverTheNewsAreTheNextQuestion() async {
        let end = Gate()
        speaker.finishGate = end
        let telling = await fetch()
        gateway.send(.delta("The landing page is done, sir."))
        done()
        await waitUntil { end.isWaiting && transcriber.isTranscribing }
        // The glasses do not hear the app.
        clock.advance(by: .milliseconds(2_500))
        await settle()

        transcriber.send(.partial("what about the footer"))
        await settle()
        clock.advance(by: .milliseconds(300))
        await waitUntil { coordinator.state == .listening }
        #expect(!log.entries.contains("cue(start)"))
        transcriber.send(.final("what about the footer"))
        await waitUntil { gateway.requests.last?.text == "what about the footer" }
        done("end_conversation")
        await waitUntil { telling.outcome == .told }
    }

    // MARK: Glasses, calls and music

    @Test(arguments: [true, false])
    func foldedGlassesStopTheNews(isHeard: Bool) async {
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        speaker.finishGate = Gate()
        speaker.startsSentencesAtOnce = isHeard
        let telling = await fetch()
        gateway.send(.delta("The landing page is done, sir."))
        done()
        await waitUntil { speaker.finishGate?.isWaiting == true }

        session.routeAfterActivation = Self.phoneRoute
        session.send(.routeChanged(Self.phoneRoute, reason: .oldDeviceUnavailable))

        // News that nobody has heard comes again when the glasses are back.
        await waitUntil { telling.outcome == (isHeard ? .told : .waits) }
        #expect(coordinator.state == .idle)
        #expect(coordinator.failure == nil)
        #expect(!log.entries.contains("cue(start)"))
        await waitUntil { voice.armedState == .stopped(.noGlasses) }
    }

    /// The caller stops waiting when armed mode ends.
    @Test func aCancelledFetchClosesTheRequest() async {
        let telling = await fetch()
        telling.task?.cancel()

        await waitUntil { telling.outcome == .waits }
        #expect(gateway.lastStreamWasCancelled)
        #expect(coordinator.state == .idle)
    }

    @Test func aSessionThatIOSRefusesIsNoErrorOnTheScreen() async {
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        let telling = await fetch()
        let gate = Gate()
        session.preferGate = gate
        gateway.send(.delta("The landing page is done."))
        await waitUntil { gate.isWaiting }
        // A call comes while the turn takes the session.
        session.send(.interruptionBegan)
        await settle()
        session.preferGate = nil
        gate.open()

        await waitUntil { telling.outcome == .waits }
        #expect(gateway.lastStreamWasCancelled)
        #expect(coordinator.failure == nil)
        #expect(speaker.sentences.isEmpty)
        #expect(voice.armedState == .paused)
    }

    @Test func musicPausesBeforeTheCue() async {
        session.otherAudioPlays = true
        _ = await fetch()
        gateway.send(.delta("The landing page is done."))
        done("end_conversation")

        await waitUntil { log.entries.contains("speaker.wait") }
        let steps = log.entries.filter { ["activate(default, exclusive)", "cue(news)", "speak(The landing page is done.)"].contains($0) }
        #expect(steps == ["activate(default, exclusive)", "cue(news)", "speak(The landing page is done.)"])
    }

    /// Without a sound of the PC the phone speaks. That the voice never started is no reason to say it all again.
    @Test func newsThatWasNotStoppedCountsAsTold() async {
        speaker.startsSentencesAtOnce = false
        let telling = await fetch()
        gateway.send(.delta("The landing page is done."))
        done("end_conversation")
        await waitUntil { telling.outcome == .told }
    }

    /// The times on the Home screen are the ones of an answer.
    @Test func newsKeepsTheTimesOfTheLastAnswer() async {
        let telling = await fetch()
        gateway.send(.delta("The landing page is done."))
        done("end_conversation")
        await waitUntil { telling.outcome == .told }
        #expect(coordinator.lastAnswerTimings == nil)
        #expect(coordinator.answer == "The landing page is done.")
    }
}
