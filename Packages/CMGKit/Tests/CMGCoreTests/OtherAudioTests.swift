import CMGCore
import Testing

/// Tests of what happens to the music of other apps (ADR 0043): it plays on while armed mode waits and while the user
/// asks, it pauses for the answer and the follow-up questions, and it plays on when the turn has ended. Calls always win.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct OtherAudioTests {
    private static let mixed = "activate(default, mixed)"
    private static let exclusive = "activate(default, exclusive)"
    private static let refusal = FakeAudioError(message: "no")
    private static let glassesRoute = AudioRoute(
        inputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)],
        outputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)]
    )

    private let log = CallLog()
    private let session: FakeAudioSession
    private let engine: FakeEngine
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        session.otherAudioPlays = true
        engine = FakeEngine(log: log)
        let microphone = FakeMicrophonePermission(log: log)
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        voice = VoiceSession(session: session, engine: engine, microphone: microphone, ownership: AudioOwnership(), clock: clock)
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
    }

    /// Reads the session events, as the app does. The test cancels the task at its end.
    private func observe() -> Task<Void, Never> {
        Task { await coordinator.observeAudioSession() }
    }

    private func arm() async {
        await voice.setArmed(true)
        #expect(voice.armedState == .armed)
    }

    private func entries(after count: Int) -> [String] {
        Array(log.entries.dropFirst(count))
    }

    /// The calls of the session and of the engine, without the other steps of a turn.
    private func audioSteps(after count: Int = 0) -> [String] {
        entries(after: count).filter { $0.hasPrefix("activate") || $0 == "deactivate" || $0.hasPrefix("engine") }
    }

    /// Waits until the coordinator listens and only the no-speech timer runs.
    private func waitForListening() async {
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    /// Asks a question and waits until it is sent.
    private func ask() async {
        coordinator.trigger()
        await waitForListening()
        transcriber.send(.final("Hello"))
        await waitUntil { coordinator.state == .thinking }
    }

    private func answer() {
        gateway.send(.delta("Hi."))
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
    }

    /// The user says nothing after an answer, so the turn ends.
    private func sayNothing() async {
        await waitForListening()
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }
    }

    /// Lets `count` waits between two attempts pass.
    private func passRetryWaits(_ count: Int) async {
        for _ in 0..<count {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(500))
            await waitUntil { clock.sleeperCount == 0 }
        }
    }

    // MARK: A turn

    @Test func armedMusicPlaysOnDuringTheQuestionAndPausesForTheAnswer() async {
        await arm()
        #expect(audioSteps() == [Self.mixed, "engine.keepRunning"])
        let start = log.entries.count

        await ask()
        await waitUntil { log.entries.last == Self.exclusive }
        // Music pauses after the question is sent, and before anything is spoken.
        #expect(entries(after: start) == [
            "permission",
            "speech-permission",
            "cue(start)",
            "transcribe(en-US)",
            "transcriber.cancel",
            "cue(confirm)",
            "startTurn(Hello)",
            Self.exclusive,
        ])
        #expect(coordinator.state == .thinking)

        answer()
        await waitForListening()
        #expect(speaker.sentences == ["Hi."])
    }

    /// The answer comes at once, but iOS needs a moment for the music. The answer waits, so nothing is spoken over the music.
    @Test func theAnswerWaitsUntilTheMusicHasPaused() async {
        await arm()
        // Before the question: the app pauses the music as soon as the question is sent.
        let gate = Gate()
        session.activationGate = gate
        await ask()
        await waitUntil { gate.isWaiting }

        answer()
        await settle()
        #expect(speaker.sentences.isEmpty)

        session.activationGate = nil
        gate.open()
        await waitUntil { speaker.sentences == ["Hi."] }
    }

    @Test func musicStaysPausedForTheFollowUpQuestion() async {
        await arm()
        await ask()
        answer()
        await waitForListening()
        let start = log.entries.count

        transcriber.send(.final("And now?"))
        await waitUntil { coordinator.state == .thinking }
        answer()
        await waitForListening()

        #expect(speaker.sentences == ["Hi.", "Hi."])
        #expect(audioSteps(after: start).isEmpty)
    }

    @Test func musicPlaysOnAfterTheTurnAndArmedModeComesBack() async {
        await arm()
        await ask()
        answer()
        await waitForListening()
        let start = log.entries.count
        let gate = Gate()
        session.deactivationGate = gate

        clock.advance(by: .seconds(6))
        await waitUntil { gate.isWaiting }
        // The wake phrase listener waits for `.armed`, so it leaves the audio alone until the session is back.
        #expect(voice.armedState == .starting)
        #expect(coordinator.state != .idle)
        gate.open()

        await waitUntil { coordinator.state == .idle && voice.armedState == .armed }
        #expect(audioSteps(after: start) == ["engine.stop", "deactivate", Self.mixed, "engine.keepRunning"])
    }

    @Test func aTurnOnDemandPausesTheMusicToo() async {
        await ask()
        answer()
        await sayNothing()

        #expect(audioSteps() == [Self.mixed, Self.exclusive, "engine.stop", "deactivate"])
        #expect(voice.armedState == .off)
    }

    /// iOS may refuse a new recording while the phone is locked, so armed mode never lets go without a reason.
    @Test func withoutMusicTheSessionDoesNotChange() async {
        session.otherAudioPlays = false
        await arm()
        let start = log.entries.count

        await ask()
        answer()
        await sayNothing()

        await waitUntil { log.entries.last == "engine.keepRunning" }
        #expect(audioSteps(after: start) == ["engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    /// In the background iOS may not let the app pause the music. The user still gets the answer, and armed mode goes on.
    @Test func whenIOSRefusesToPauseTheMusicTheAnswerPlaysOverIt() async {
        await arm()
        session.exclusiveError = Self.refusal
        let start = log.entries.count

        await ask()
        answer()
        await waitForListening()
        // Mixed again before the answer, and not only at the end of the turn.
        #expect(audioSteps(after: start) == [Self.exclusive, Self.mixed])
        #expect(speaker.sentences == ["Hi."])
        await sayNothing()

        #expect(coordinator.failure == nil)
        await waitUntil { log.entries.last == "engine.keepRunning" }
        #expect(audioSteps(after: start) == [Self.exclusive, Self.mixed, "engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    /// iOS refuses to give the audio back after the music was paused, for example while the phone is locked.
    @Test func armedModeStopsWhenTheAudioDoesNotComeBackAndOpeningTheAppTriesAgain() async {
        await arm()
        await ask()
        answer()
        await waitForListening()
        session.activationError = Self.refusal

        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }
        await passRetryWaits(9)
        await waitUntil { voice.armedState == .stopped(.refused(String(describing: Self.refusal))) }

        session.activationError = nil
        await voice.rearmIfNeeded()
        #expect(voice.armedState == .armed)
        #expect(audioSteps().suffix(2) == [Self.mixed, "engine.keepRunning"])
    }

    /// Nobody knows if the refused changes have paused the music, so the turn releases the session.
    @Test func whenIOSRefusesBothChangesTheTurnReleasesTheSession() async {
        await arm()
        session.activationError = Self.refusal
        let start = log.entries.count

        await ask()
        answer()
        await waitForListening()
        session.activationError = nil
        await sayNothing()

        await waitUntil { voice.armedState == .armed }
        #expect(audioSteps(after: start) == [Self.exclusive, Self.mixed, "engine.stop", "deactivate", Self.mixed, "engine.keepRunning"])
    }

    // MARK: Calls

    @Test func aCallDuringTheAnswerStopsItAndArmedModeComesBackMixed() async {
        let observer = observe()
        defer { observer.cancel() }
        await arm()
        speaker.finishGate = Gate()
        await ask()
        answer()
        await waitUntil { log.entries.last == "speaker.wait" }
        let start = log.entries.count

        session.send(.interruptionBegan)
        await waitUntil { coordinator.state == .idle }
        #expect(voice.armedState == .paused)
        // iOS has deactivated the session already.
        #expect(audioSteps(after: start) == ["engine.stop"])

        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { voice.armedState == .armed }
        #expect(audioSteps(after: start) == ["engine.stop", Self.mixed, "engine.keepRunning"])
    }

    @Test func aCallWhileTheMusicPausesStopsTheTurn() async {
        let observer = observe()
        defer { observer.cancel() }
        await arm()
        // Before the question: the app pauses the music as soon as the question is sent.
        let gate = Gate()
        session.activationGate = gate
        await ask()
        await waitUntil { gate.isWaiting }
        let start = log.entries.count

        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationGate = nil
        gate.open()
        answer()
        await waitUntil { coordinator.state == .idle }
        await settle()

        // The app does not ask for the audio again under the call, and says nothing.
        #expect(audioSteps(after: start) == ["engine.stop"])
        #expect(speaker.sentences.isEmpty)
        #expect(voice.armedState == .paused)
    }

    // MARK: Opening the app

    @Test func openingTheAppArmsAgainNextToTheMusic() async {
        let observer = observe()
        defer { observer.cancel() }
        await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        let start = log.entries.count

        await voice.rearmIfNeeded()

        #expect(audioSteps(after: start) == [Self.mixed, "engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    /// iOS refuses the session during a call. The end of the call arms again, also after the app gave up.
    @Test func openingTheAppDuringACallDoesNotEndArmedMode() async {
        let observer = observe()
        defer { observer.cancel() }
        await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationError = Self.refusal

        let opening = Task { await voice.rearmIfNeeded() }
        await passRetryWaits(9)
        await opening.value
        #expect(voice.armedState == .stopped(.refused(String(describing: Self.refusal))))

        session.activationError = nil
        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { voice.armedState == .armed }
    }
}
