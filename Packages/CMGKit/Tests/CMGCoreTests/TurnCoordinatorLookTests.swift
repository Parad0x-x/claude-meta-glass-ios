import CMGCore
import Foundation
import Testing

@MainActor
final class FakeCamera: GlassesCamera {
    var problem: CameraProblem?
    var onWorn: (@MainActor (Bool?) -> Void)?
    var failure: (any Error)?
    var waits = false
    var stopGate: Gate?
    /// A complete recording. Then the glasses are slow to confirm the stop, and a cancel changes nothing any more.
    var finishesAfter: Duration?
    var clock: TestClock?
    /// When set, the camera stays on until the gate opens.
    var offGate: Gate?
    var recordingError: String?
    private(set) var durations: [Duration] = []
    private(set) var isRecording = false
    let recording = CameraRecording(hevc: Data([1, 2, 3]), duration: .milliseconds(1_040))

    func record(for duration: Duration) async throws -> CameraRecording {
        durations.append(duration)
        isRecording = true
        defer { isRecording = false }
        if let failure {
            throw failure
        }
        if let finishesAfter {
            try await clock?.sleep(for: finishesAfter)
            await stopGate?.wait()
        }
        if waits {
            // A stalled camera. Only cancellation can end this wait.
            do {
                try await TestClock().sleep(for: .seconds(60))
            } catch {
                await stopGate?.wait()
                throw error
            }
        }
        return recording
    }

    func waitUntilOff() async {
        await offGate?.wait()
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorLookTests {
    private let log = CallLog()
    private let clock = TestClock()
    private let camera = FakeCamera()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator
    private let look = LookRequest(kind: .photo, duration: .seconds(1))
    private let listener = Listener()

    @MainActor
    private final class Listener: TriggerSource {
        let events = AsyncStream<TriggerKind> { _ in }
        var listening = false
        func start() { listening = true }
        func stop() { listening = false }
    }

    init() {
        let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
        session = FakeAudioSession(log: log, routeAfterActivation: AudioRoute(inputs: [glasses], outputs: [glasses]))
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        voice = makeVoiceSession(log: log, session: session, clock: clock)
        coordinator = TurnCoordinator(
            voice: voice, cues: FakeCues(log: log), microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log), transcriber: transcriber, speaker: speaker,
            gateway: gateway, camera: camera, clock: clock, locale: { "en-US" },
            wantsAnswerAudio: { true }, sessionID: "session-1"
        )
    }

    private func ask() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("What is this?"))
        await waitUntil { gateway.requests.count == 1 }
    }

    private func done(_ reason: String) {
        gateway.send(.done(TurnSummary(stopReason: reason, firstTokenMilliseconds: 20, totalMilliseconds: 100)))
        gateway.finish()
    }

    private func askToLook() {
        gateway.send(.delta("Let me look, sir."))
        gateway.send(.look(look))
        done("look")
    }

    private func expectInvalidResponse() async {
        await waitUntil { coordinator.state == .idle }
        guard case let .gateway(error) = coordinator.failure else {
            Issue.record("Expected a gateway failure.")
            return
        }
        #expect(error.code == .invalidResponse)
    }

    @Test func playsTheNoticeRecordsOnceAndAnswersTheSameQuestion() async {
        session.otherAudioPlays = true
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        #expect(gateway.requests.first?.camera == true)
        #expect(gateway.requests.first?.cameraProblem == nil)
        #expect(gateway.requests.first?.voice != nil)
        clock.advance(by: .seconds(1))
        gateway.send(.delta("Recording, sir."))
        await waitUntil { coordinator.answer == "Recording, sir." }
        clock.advance(by: .seconds(1))
        gateway.send(.audio(AnswerAudio(text: "Recording, sir.", pcm: Data(count: 4))))
        gateway.send(.look(LookRequest(kind: .clip, duration: .seconds(10))))
        done("look")
        await waitUntil { gate.isWaiting }
        #expect(camera.durations.isEmpty)
        #expect(log.entries.contains("play(Recording, sir., 4 bytes)"))
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        #expect(camera.durations == [.seconds(10)])
        #expect(!camera.isRecording)
        #expect(coordinator.state == .thinking)
        #expect(coordinator.answer.isEmpty)
        #expect(gateway.requests.last == TurnRequest(
            sessionID: "session-1", text: "What is this?", locale: "en-US", audio: AnswerAudio.requestFormat,
            media: TurnMedia(kind: .clip, result: .success(camera.recording))
        ))
        clock.advance(by: .seconds(12))
        gateway.send(.delta("A blue door."))
        gateway.send(.audio(AnswerAudio(text: "A blue door.", pcm: Data(count: 8))))
        done("end_turn")
        await waitUntil { gate.isWaiting }
        #expect(coordinator.answer == "A blue door.")
        #expect(log.entries.contains("play(A blue door., 8 bytes)"))
        gate.open()
        await waitUntil { coordinator.state == .listening }
        #expect(coordinator.lastAnswerTimings == TurnTimings(endOfSpeech: .zero, firstText: .seconds(1), firstSound: .seconds(2)))
        #expect(log.entries.filter { $0 == "activate(default, exclusive)" }.count == 1)
    }

    @Test func aGatewayThatIgnoresTheOfferAnswersNormally() async {
        await ask()
        gateway.send(.delta("Paris."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening }
        #expect(speaker.sentences == ["Paris."])
        #expect(camera.durations.isEmpty)
    }

    @Test func anUnreadyCameraIsNotOfferedOrUsed() async {
        camera.problem = CameraProblem(step: .permission, detail: "noDevice")
        await ask()
        #expect(gateway.requests.first?.camera == nil)
        #expect(gateway.requests.first?.cameraProblem == .permission)
        #expect(gateway.requests.first?.cameraDetail == "noDevice")
        camera.problem = nil
        askToLook()
        await expectInvalidResponse()
        #expect(camera.durations.isEmpty)
    }

    @Test func losingReadinessBeforeRecordingSendsAFailure() async {
        // From an earlier look, so it does not explain this one.
        camera.recordingError = "thermalHot"
        await ask()
        camera.problem = CameraProblem(step: .permission, detail: "noDevice")
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.media?.error == "failed")
        #expect(gateway.requests.last?.media?.detail == "noDevice")
        #expect(gateway.requests.last?.cameraProblem == nil)
        #expect(camera.durations.isEmpty)
    }

    @Test(arguments: CameraFailure.allCases)
    func aCameraFailureGoesBackToTheGateway(failure: CameraFailure) async {
        camera.failure = failure
        camera.recordingError = "The words of Meta"
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.media == TurnMedia(kind: .photo, result: .failure(failure), detail: "The words of Meta"))
        gateway.send(.delta("I can't look."))
        done("end_turn")
        await waitUntil { coordinator.state == .listening }
        #expect(speaker.sentences == ["Let me look, sir.", "I can't look."])
    }

    @Test func anUnknownFailureGivesNoDetailsToTheGateway() async {
        camera.failure = FakeAudioError(message: "internal")
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.media?.error == "failed")
    }

    private func startRecording() async {
        camera.waits = true
        await ask()
        askToLook()
        await waitUntil { camera.isRecording && clock.sleeperCount == 1 }
        #expect(coordinator.state == .capturing)
    }

    @Test func theTimeoutWaitsForTheCameraToStopBeforeSending() async {
        let gate = Gate()
        camera.stopGate = gate
        await startRecording()
        clock.advance(by: .milliseconds(30_999))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .milliseconds(1))
        await waitUntil { gate.isWaiting }
        #expect(gateway.requests.count == 1)
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        #expect(!camera.isRecording)
        #expect(gateway.requests.last?.media?.error == "timeout")
    }

    /// The first picture can take 16 seconds, and the glasses may confirm the stop only after the time has run out (ADR 0060).
    @Test func aCompleteRecordingIsSentWhenOnlyTheStopIsLate() async {
        let gate = Gate()
        camera.stopGate = gate
        camera.clock = clock
        camera.finishesAfter = .seconds(29)
        await ask()
        askToLook()
        await waitUntil { clock.sleeperCount == 2 }
        clock.advance(by: .seconds(29))
        await waitUntil { gate.isWaiting }
        clock.advance(by: .seconds(5))
        await settle()
        #expect(gateway.requests.count == 1)
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.media == TurnMedia(kind: .photo, result: .success(camera.recording)))
        #expect(clock.sleeperCount == 0)
    }

    /// The glasses play no sound of the app while the camera runs. The answer must not be lost in that silence (ADR 0060).
    @Test func theAnswerWaitsUntilTheCameraIsOff() async {
        let gate = Gate()
        camera.offGate = gate
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 && gate.isWaiting }
        gateway.send(.delta("A blue door."))
        gateway.send(.audio(AnswerAudio(text: "A blue door.", pcm: Data(count: 8))))
        done("end_turn")
        await settle()
        #expect(coordinator.state == .thinking)
        #expect(!log.entries.contains("play(A blue door., 8 bytes)"))
        gate.open()
        await waitUntil { coordinator.state == .listening }
        #expect(log.entries.contains("play(A blue door., 8 bytes)"))
    }

    @Test func aPressEndsTheTurnWhileTheAnswerWaitsForTheCamera() async {
        let gate = Gate()
        camera.offGate = gate
        await ask()
        askToLook()
        await waitUntil { gate.isWaiting }
        gateway.send(.delta("A blue door."))
        #expect(coordinator.trigger() == .accepted)
        gate.open()
        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(speaker.sentences == ["Let me look, sir."])
        #expect(coordinator.failure == nil)
    }

    /// Without a picture there is nothing to send, but the wait for a camera that is still on can last 10 seconds.
    @Test(arguments: [TriggerKind.button, .appIntent, .mediaButton])
    func aPressEndsTheWaitAfterAFailedLook(kind: TriggerKind) async {
        let gate = Gate()
        camera.offGate = gate
        camera.failure = CameraFailure.timeout
        await ask()
        askToLook()
        await waitUntil { gate.isWaiting }
        #expect(coordinator.trigger(from: kind) == .accepted)
        gate.open()
        await waitUntil { coordinator.state == .idle }
        #expect(gateway.lastStreamWasCancelled)
        #expect(coordinator.failure == nil)
    }

    @Test(arguments: [TriggerKind.button, .appIntent, .mediaButton])
    func aPressStopsRecordingAndEndsTheTurn(kind: TriggerKind) async {
        await startRecording()
        #expect(coordinator.trigger(from: .pauseCommand) == .ignoredCommand)
        #expect(coordinator.trigger(from: kind) == .accepted)
        await waitUntil { coordinator.state == .idle }
        #expect(!camera.isRecording)
        #expect(gateway.requests.count == 1)
        #expect(clock.sleeperCount == 0)
        #expect(coordinator.failure == nil)
    }

    /// A slow upload can take minutes, and the user must be able to end it (ADR 0057).
    @Test(arguments: [TriggerKind.button, .appIntent, .mediaButton])
    func aPressStopsSendingTheRecording(kind: TriggerKind) async {
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        #expect(coordinator.state == .thinking)
        #expect(coordinator.trigger(from: kind) == .accepted)
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == nil)
        // The next question thinks as usual, so a press does nothing there.
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("What is that?"))
        await waitUntil { gateway.requests.count == 3 }
        #expect(coordinator.trigger() == .ignoredWhileThinking)
    }

    @Test func aPressWhileACameraFailureIsSentDoesNothing() async {
        camera.failure = CameraFailure.hot
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        #expect(coordinator.trigger() == .ignoredWhileThinking)
    }

    @Test func aWakePhraseHeardJustBeforeRecordingDoesNotStopIt() async {
        await startRecording()
        #expect(coordinator.trigger(from: .wakePhrase) == .ignoredCommand)
        await settle()
        #expect(coordinator.state == .capturing)
        #expect(camera.isRecording)
    }

    /// The voice of the answer starts late, and then the microphone hears it. The sound of the notice must not make the app
    /// believe that the microphone is deaf to it.
    @Test func aSlowVoiceAfterALookIsNotTakenForTheUser() async {
        speaker.startsSentencesAtOnce = false
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { true })
        await voice.setArmed(true)
        await ask()
        let gate = Gate()
        speaker.finishGate = gate
        askToLook()
        await waitUntil { gate.isWaiting }
        speaker.startSentence()
        gate.open()
        await waitUntil { gateway.requests.count == 2 }
        speaker.finishGate = Gate()
        gateway.send(.delta("The capital of France is Paris, a very large city."))
        done("end_turn")
        await waitUntil { coordinator.state == .speaking && transcriber.isTranscribing }
        clock.advance(by: .seconds(1))
        speaker.startSentence()
        clock.advance(by: .milliseconds(1_500))
        transcriber.send(.partial("The capital of"))
        await waitUntil { coordinator.heardOverAnswer == "The capital of" }
        await settle()
        clock.advance(by: .milliseconds(400))
        await settle()
        #expect(coordinator.state == .speaking)
        speaker.finishGate?.open()
    }

    @Test(arguments: [AudioSessionEvent.interruptionBegan, .routeChanged(.none, reason: .oldDeviceUnavailable)])
    func aCallOrFoldWaitsForTheCameraToStop(event: AudioSessionEvent) async {
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        let gate = Gate()
        camera.stopGate = gate
        await startRecording()
        session.send(event)
        await waitUntil { gate.isWaiting }
        #expect(coordinator.state == .capturing)
        gate.open()
        await waitUntil { coordinator.state == .idle }
        #expect(!camera.isRecording)
        #expect(gateway.requests.count == 1)
        #expect(coordinator.failure == nil)
    }

    @Test(arguments: [false, true])
    func wordsOverTheNoticeBecomeTheNextQuestion(evenAtTheEnd: Bool) async {
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { true })
        await voice.setArmed(true)
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        askToLook()
        await waitUntil { gate.isWaiting && transcriber.isTranscribing }
        transcriber.send(.partial("Let me look sir"))
        await waitUntil { coordinator.heardOverAnswer == "Let me look sir" }
        #expect(clock.sleeperCount == 0)
        transcriber.send(.partial("Let me look sir how about tomorrow"))
        await waitUntil { clock.sleeperCount == 1 }
        if evenAtTheEnd {
            gate.open()
        } else {
            clock.advance(by: .seconds(1))
        }
        await waitUntil { coordinator.state == .listening && coordinator.transcript == "how about tomorrow" }
        transcriber.send(.final("Let me look sir how about tomorrow"))
        await waitUntil { gateway.requests.count == 2 }
        #expect(gateway.requests.last?.text == "how about tomorrow")
        #expect(camera.durations.isEmpty)
    }

    @Test(arguments: [false, true])
    func listeningStopsDuringRecordingAndReturnsForTheAnswer(talk: Bool) async {
        followWakePhrase(listener, voice: voice, coordinator: coordinator, interruptsByTalking: { talk })
        await voice.setArmed(true)
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        askToLook()
        await waitUntil { gate.isWaiting && (talk ? transcriber.isTranscribing : listener.listening) }
        camera.waits = true
        gate.open()
        await waitUntil { camera.isRecording && clock.sleeperCount == 1 }
        #expect(!listener.listening)
        #expect(!transcriber.isTranscribing)
        clock.advance(by: .seconds(31))
        await waitUntil { gateway.requests.count == 2 }
        gateway.send(.delta("The camera timed out."))
        gateway.send(.audio(AnswerAudio(text: "The camera timed out.", pcm: Data(count: 4))))
        await waitUntil { coordinator.state == .speaking && (talk ? transcriber.isTranscribing : listener.listening) }
        if talk {
            transcriber.send(.partial("What time is it"))
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .seconds(1))
        } else {
            #expect(coordinator.trigger(from: .wakePhrase) == .accepted)
        }
        await waitUntil { coordinator.state == .listening }
        #expect(gateway.lastStreamWasCancelled)
        #expect(camera.durations.count == 1)
    }

    @Test func aPressDuringTheNoticeSkipsRecording() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        askToLook()
        await waitUntil { gate.isWaiting }
        #expect(coordinator.trigger() == .accepted)
        await waitUntil { coordinator.state == .listening }
        #expect(gateway.requests.count == 1)
        #expect(camera.durations.isEmpty)
    }

    @Test func aCutStreamAfterLookDoesNotStartRecording() async {
        await ask()
        gateway.send(.delta("Let me look, sir."))
        gateway.send(.look(look))
        gateway.finish()
        await expectInvalidResponse()
        #expect(camera.durations.isEmpty)
    }

    @Test func aSecondLookCannotStartASecondRecording() async {
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        askToLook()
        await expectInvalidResponse()
        #expect(camera.durations.count == 1)
        #expect(gateway.requests.count == 2)
    }

    @Test func twoLooksBeforeDoneCannotStartRecording() async {
        await ask()
        gateway.send(.look(look))
        askToLook()
        await expectInvalidResponse()
        #expect(camera.durations.isEmpty)
    }

    @Test(arguments: [false, true])
    func theLookAndItsStopReasonMustAgree(hasLook: Bool) async {
        await ask()
        if hasLook { gateway.send(.look(look)) }
        done(hasLook ? "end_turn" : "look")
        await expectInvalidResponse()
        #expect(camera.durations.isEmpty)
    }

    @Test func goodbyeAfterRecordingEndsTheTurn() async {
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        gateway.send(.delta("Goodbye."))
        done("end_conversation")
        await waitUntil { coordinator.state == .idle }
        #expect(speaker.sentences == ["Let me look, sir.", "Goodbye."])
        #expect(log.entries.contains("cue(end)"))
    }

    @Test func aFailureAfterRecordingIsSpoken() async {
        await ask()
        askToLook()
        await waitUntil { gateway.requests.count == 2 }
        let error = GatewayError(code: .unreachable, message: "offline")
        gateway.send(.failed(error))
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == .gateway(error))
        #expect(speaker.sentences.last == TurnFailure.gateway(error).spokenSentence)
    }
}
