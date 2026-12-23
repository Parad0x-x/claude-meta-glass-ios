import CMGCore
import Foundation
import Testing

/// Tests of armed mode: the session and the engine stay on between turns, so a trigger can start a turn while the
/// phone is locked (ADR 0035), and they come back after a phone call (ADR 0040).
///
/// The events reach `VoiceSession` through the coordinator, so the tests use both, as the app does.
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct ArmedModeTests {
    private nonisolated static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )
    private static let glassesRoute = AudioRoute(
        inputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)],
        outputs: [AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)]
    )
    /// The glasses were folded, so the audio moved to the phone.
    private static let routeLost = AudioSessionEvent.routeChanged(phoneRoute, reason: .oldDeviceUnavailable)
    private static let refusal = FakeAudioError(message: "no")
    private static let armedAt = Date(timeIntervalSince1970: 1_000)

    private let log = CallLog()
    private let session: FakeAudioSession
    private let engine: FakeEngine
    private let microphone: FakeMicrophonePermission
    private let ownership = AudioOwnership()
    private let transcriber: FakeTranscriber
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: .none)
        engine = FakeEngine(log: log)
        microphone = FakeMicrophonePermission(log: log)
        transcriber = FakeTranscriber(log: log)
        gateway = FakeGateway(log: log)
        voice = VoiceSession(
            session: session,
            engine: engine,
            microphone: microphone,
            ownership: ownership,
            clock: clock,
            now: { Self.armedAt }
        )
        coordinator = TurnCoordinator(
            voice: voice,
            cues: FakeCues(log: log),
            microphone: microphone,
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: FakeSpeaker(log: log),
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

    /// Turns armed mode on. Returns the number of log entries so far, for `entries(after:)`.
    private func arm() async -> Int {
        await voice.setArmed(true)
        #expect(voice.armedState == .armed)
        return log.entries.count
    }

    private func entries(after count: Int) -> [String] {
        Array(log.entries.dropFirst(count))
    }

    private func activations(after count: Int) -> Int {
        entries(after: count).filter { $0 == "activate(default)" }.count
    }

    private func startListening() async {
        coordinator.trigger(from: .appIntent)
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
    }

    /// Lets `count` waits between two attempts pass.
    private func passRetryWaits(_ count: Int) async {
        for _ in 0..<count {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .milliseconds(500))
            await waitUntil { clock.sleeperCount == 0 }
        }
    }

    // MARK: The switch

    @Test func armedModeIsOffAtFirst() {
        #expect(voice.armedState == .off)
        #expect(voice.armedSince == nil)
    }

    @Test func armingKeepsTheSessionAndTheEngine() async {
        await voice.setArmed(true)

        #expect(log.entries == ["permission", "activate(default)", "engine.keepRunning"])
        #expect(voice.armedState == .armed)
        #expect(voice.armedSince == Self.armedAt)
        #expect(ownership.owner == .voice)
    }

    @Test func turningArmedOffReleasesEverything() async {
        let start = await arm()

        await voice.setArmed(false)

        #expect(entries(after: start) == ["engine.stop", "deactivate"])
        #expect(voice.armedState == .off)
        #expect(voice.armedSince == nil)
        #expect(ownership.owner == nil)
    }

    @Test func theSwitchCallbackFollowsTheSwitchAndNotTheState() async {
        var calls: [Bool] = []
        voice.onArmedSwitch = { calls.append($0) }
        session.activationError = Self.refusal

        let arming = Task { await voice.setArmed(true) }
        await passRetryWaits(9)
        await arming.value
        #expect(voice.armedState == .stopped(.refused(String(describing: Self.refusal))))
        #expect(calls == [true])

        await voice.setArmed(false)
        #expect(calls == [true, false])
    }

    @Test func aDeniedMicrophoneStopsArmedMode() async {
        microphone.granted = false

        await voice.setArmed(true)

        #expect(log.entries == ["permission"])
        #expect(voice.armedState == .stopped(.microphoneDenied))
        #expect(ownership.owner == nil)
    }

    @Test func armedModeDoesNotTakeTheAudioFromTheAudioCheck() async {
        ownership.claim(.audioCheck)

        await voice.setArmed(true)

        #expect(voice.armedState == .stopped(.audioInUse))
        #expect(!log.entries.contains("activate(default)"))
        #expect(ownership.owner == .audioCheck)
    }

    @Test func turningArmedOffEndsTheRetries() async {
        session.activationError = Self.refusal
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { clock.sleeperCount == 1 }

        await voice.setArmed(false)
        await arming.value

        #expect(clock.sleeperCount == 0)
        #expect(voice.armedState == .off)
        #expect(activations(after: 0) == 1)
        #expect(ownership.owner == nil)
    }

    // MARK: Turns

    @Test func anArmedTurnNeitherActivatesNorDeactivates() async {
        let start = await arm()

        await startListening()
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }

        #expect(entries(after: start) == [
            "permission",
            "speech-permission",
            "cue(start)",
            "transcribe(en-US)",
            "transcriber.cancel",
            "cue(end)",
            "engine.keepRunning",
        ])
        #expect(voice.armedState == .armed)
        #expect(ownership.owner == .voice)
    }

    @Test func aTriggerWhileArmingStartsOneTurnAfterOneActivation() async {
        let gate = Gate()
        session.activationGate = gate
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { gate.isWaiting }

        coordinator.trigger(from: .appIntent)
        await settle()
        #expect(!transcriber.isTranscribing)
        session.activationGate = nil
        gate.open()

        await waitUntil { transcriber.isTranscribing }
        await arming.value
        #expect(coordinator.state == .listening)
        #expect(activations(after: 0) == 1)
        #expect(voice.armedState == .armed)
    }

    @Test func turningArmedOnDuringATurnArmsAtItsEnd() async {
        await startListening()

        await voice.setArmed(true)
        #expect(voice.armedState == .starting)
        coordinator.trigger()

        // The turn does not wait for armed mode, so the two can end in either order.
        await waitUntil { coordinator.state == .idle && voice.armedState == .armed }
        #expect(activations(after: 0) == 1)
        #expect(!log.entries.contains("deactivate"))
    }

    @Test func turningArmedOffDuringATurnReleasesTheSessionAtItsEnd() async {
        let start = await arm()
        await startListening()

        await voice.setArmed(false)
        #expect(coordinator.state == .listening)
        #expect(!entries(after: start).contains("deactivate"))
        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        #expect(entries(after: start).suffix(2) == ["engine.stop", "deactivate"])
        #expect(voice.armedState == .off)
        #expect(ownership.owner == nil)
    }

    @Test func anEngineThatFailsAtTheEndOfATurnIsTriedAgain() async {
        _ = await arm()
        await startListening()
        engine.keepRunningErrors = [Self.refusal, Self.refusal]
        coordinator.trigger()

        // The turn does not wait for the retries.
        await waitUntil { coordinator.state == .idle }
        await passRetryWaits(1)

        await waitUntil { engine.keepRunningErrors.isEmpty && voice.armedState == .armed }
        #expect(log.entries.last == "engine.keepRunning")
    }

    // MARK: Interruptions

    @Test func aCallWhileIdlePausesAndComesBackByItself() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()

        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        #expect(voice.armedSince == nil)
        // Voice keeps the audio, so the audio check cannot take it during the call.
        #expect(ownership.owner == .voice)
        // iOS does not always recommend to resume. A press of a button later would be too late, so the app tries.
        session.send(.interruptionEnded(shouldResume: false))

        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start) == ["engine.stop", "activate(default)", "engine.keepRunning"])
    }

    @Test func aCallDuringATurnStopsItAndTheTurnDoesNotResume() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        await startListening()

        session.send(.interruptionBegan)
        await waitUntil { coordinator.state == .idle }
        #expect(voice.armedState == .paused)
        session.send(.interruptionEnded(shouldResume: true))

        await waitUntil { voice.armedState == .armed }
        await settle()
        #expect(coordinator.state == .idle)
        #expect(entries(after: start).filter { $0 == "transcribe(en-US)" }.count == 1)
        #expect(!entries(after: start).contains("deactivate"))
        #expect(coordinator.failure == nil)
    }

    @Test func aRefusedReturnStopsAfterTenAttemptsAndOpeningTheAppTriesAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        session.activationError = Self.refusal

        session.send(.interruptionBegan)
        session.send(.interruptionEnded(shouldResume: true))
        await passRetryWaits(9)

        await waitUntil { voice.armedState == .stopped(.refused(String(describing: Self.refusal))) }
        #expect(activations(after: start) == 10)
        #expect(clock.sleeperCount == 0)
        #expect(ownership.owner == nil)

        session.activationError = nil
        await voice.rearmIfNeeded()

        #expect(voice.armedState == .armed)
        #expect(ownership.owner == .voice)
    }

    @Test func aSecondCallDuringTheRetriesPausesAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.activationError = Self.refusal
        session.send(.interruptionBegan)
        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { clock.sleeperCount == 1 }

        session.send(.interruptionBegan)

        await waitUntil { voice.armedState == .paused }
        await waitUntil { clock.sleeperCount == 0 }
    }

    @Test func rearmDoesNothingWhenItIsNotNeeded() async {
        await voice.rearmIfNeeded()
        #expect(log.entries.isEmpty)

        let start = await arm()
        await voice.rearmIfNeeded()
        #expect(entries(after: start).isEmpty)
    }

    /// Siri takes the audio, starts the App Intent, and gives the audio back a moment later.
    @Test func aTriggerWhileSiriHoldsTheAudioWaitsForIt() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationError = Self.refusal

        #expect(coordinator.trigger(from: .appIntent) == .accepted)
        await passRetryWaits(1)
        await waitUntil { clock.sleeperCount == 1 }
        session.activationError = nil
        clock.advance(by: .milliseconds(500))

        await waitUntil { transcriber.isTranscribing }
        #expect(activations(after: start) == 3)
        #expect(coordinator.state == .listening)
        #expect(coordinator.failure == nil)
        #expect(voice.armedState == .armed)
    }

    @Test func aTurnThatNeverGetsTheAudioFailsAndArmedModeStops() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationError = Self.refusal

        coordinator.trigger(from: .appIntent)
        await passRetryWaits(9)

        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == .audio(String(describing: Self.refusal)))
        #expect(voice.armedState == .stopped(.refused(String(describing: Self.refusal))))
        #expect(ownership.owner == nil)
    }

    @Test func stoppingATurnThatWaitsForTheAudioSetsNoFailure() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationError = Self.refusal
        coordinator.trigger(from: .appIntent)
        await waitUntil { clock.sleeperCount == 1 }

        coordinator.trigger(from: .appIntent)

        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == nil)
        #expect(clock.sleeperCount == 0)
        // The call still has the audio, and armed mode still waits for its end.
        #expect(voice.armedState == .paused)
        #expect(ownership.owner == .voice)
    }

    /// The end of the interruption comes while the turn waits for the audio. It comes only once, so when the turn
    /// is stopped before it gets the audio, armed mode must come back without another event.
    @Test func armedModeComesBackWhenTheInterruptionEndedDuringATurnThatWasStopped() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationError = Self.refusal
        coordinator.trigger(from: .appIntent)
        await waitUntil { clock.sleeperCount == 1 }
        session.send(.interruptionEnded(shouldResume: true))
        await settle()
        session.activationError = nil

        coordinator.trigger(from: .appIntent)

        await waitUntil { coordinator.state == .idle && voice.armedState == .armed }
        #expect(log.entries.last == "engine.keepRunning")
        #expect(ownership.owner == .voice)
    }

    /// The call begins while iOS still starts the session. The answer "active" comes after the event and is not true any more.
    @Test func aCallThatBeginsWhileTheSessionStartsIsNotForgotten() async {
        let observer = observe()
        defer { observer.cancel() }
        let gate = Gate()
        session.activationGate = gate
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { gate.isWaiting }
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.activationGate = nil
        gate.open()
        await arming.value
        #expect(voice.armedState == .paused)
        let start = log.entries.count

        // No end event comes, so the user opens the app.
        await voice.rearmIfNeeded()

        #expect(entries(after: start) == ["activate(default)", "engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    @Test func aCallThatBeginsWhileATurnTakesTheSessionLeavesArmedModePaused() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        let gate = Gate()
        session.activationGate = gate
        coordinator.trigger(from: .appIntent)
        await waitUntil { gate.isWaiting }
        let start = log.entries.count

        session.send(.interruptionBegan)
        await settle()
        session.activationGate = nil
        gate.open()

        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(voice.armedState == .paused)
        #expect(!entries(after: start).contains("engine.keepRunning"))
        #expect(coordinator.failure == nil)

        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start).suffix(2) == ["activate(default)", "engine.keepRunning"])
    }

    // MARK: Route changes

    @Test func foldingTheGlassesWhileIdleStartsTheEngineAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        // While the route changes, the input has no format for a moment.
        engine.keepRunningErrors = [Self.refusal, Self.refusal]

        session.send(Self.routeLost)
        await passRetryWaits(2)

        await waitUntil { entries(after: start).count == 5 }
        // After a failed start, the session is activated again: iOS may have taken it away with no event (ADR 0040).
        #expect(entries(after: start) == [
            "engine.keepRunning",
            "activate(default)",
            "engine.keepRunning",
            "activate(default)",
            "engine.keepRunning",
        ])
        #expect(voice.armedState == .armed)
        // The session was never gone, so the time does not start again.
        #expect(voice.armedSince == Self.armedAt)
    }

    @Test func anEngineThatNeverStartsAgainReleasesTheSession() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        engine.keepRunningErrors = Array(repeating: Self.refusal, count: 10)

        session.send(Self.routeLost)
        await passRetryWaits(9)

        await waitUntil { voice.armedState == .stopped(.refused(String(describing: Self.refusal))) }
        await waitUntil { ownership.owner == nil }
        #expect(entries(after: start).suffix(2) == ["engine.stop", "deactivate"])
    }

    @Test func anEngineThatIOSStoppedStartsAgain() async {
        let start = await arm()

        engine.simulateStop()

        await waitUntil { entries(after: start) == ["engine.keepRunning"] }
        #expect(voice.armedState == .armed)
    }

    /// A turn cancels the retries of armed mode. When the turn stops before it begins, the retries must go on,
    /// or the state says armed while the engine does not run and iOS suspends the app.
    @Test func aTurnThatStopsBeforeItBeginsDoesNotEndTheRetries() async {
        _ = await arm()
        engine.keepRunningErrors = [Self.refusal]
        engine.simulateStop()
        await waitUntil { clock.sleeperCount == 1 }
        let start = log.entries.count

        coordinator.trigger()
        coordinator.trigger()

        await waitUntil { coordinator.state == .idle }
        await waitUntil { entries(after: start).last == "engine.keepRunning" }
        #expect(voice.armedState == .armed)
    }

    @Test func aStoppedEngineDuringATurnIsLeftToTheTurn() async {
        _ = await arm()
        await startListening()
        let start = log.entries.count

        engine.simulateStop()
        await settle()

        #expect(entries(after: start).isEmpty)
    }

    @Test func aRouteChangeWithArmedModeOffTouchesNothing() async {
        let observer = observe()
        session.send(Self.routeLost)
        session.send(.interruptionBegan)
        session.send(.interruptionEnded(shouldResume: true))
        session.finishEvents()
        await observer.value
        await settle()

        #expect(log.entries.isEmpty)
        #expect(voice.armedState == .off)
    }

    // MARK: The microphone of the glasses (ADR 0042)

    /// Armed mode started before the glasses were on. iOS may stay on the phone, so the app asks for the glasses.
    @Test(arguments: [
        AudioSessionEvent.routeChanged(phoneRoute, reason: .newDeviceAvailable),
        .inputsChanged,
    ])
    func glassesThatConnectWhileArmedBecomeTheMicrophone(event: AudioSessionEvent) async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        let start = await arm()
        session.routeAfterPreferring = Self.glassesRoute

        session.send(event)

        // The engine was built for the phone, so it is built again. The session stays active the whole time.
        await waitUntil { entries(after: start) == ["engine.stop", "engine.keepRunning"] }
        #expect(session.preferCount == 1)
        #expect(voice.armedState == .armed)
        #expect(voice.armedSince == Self.armedAt)
    }

    /// iOS answers the request first and moves to the glasses a moment later, with another route change.
    @Test func theEngineFollowsWhenTheMicrophoneChangesLater() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        let start = await arm()
        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        await waitUntil { entries(after: start) == ["engine.keepRunning"] }

        session.routeAfterPreferring = Self.glassesRoute
        session.send(.routeChanged(Self.glassesRoute, reason: .override))

        await waitUntil { entries(after: start) == ["engine.keepRunning", "engine.stop", "engine.keepRunning"] }
    }

    @Test func aRouteChangeWithTheSameMicrophoneKeepsTheEngine() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.glassesRoute
        let start = await arm()

        session.send(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))

        await waitUntil { !entries(after: start).isEmpty }
        await settle()
        #expect(entries(after: start) == ["engine.keepRunning"])
    }

    @Test func foldedGlassesMoveTheEngineToThePhoneAndBack() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.glassesRoute
        let start = await arm()

        session.routeAfterPreferring = Self.phoneRoute
        session.send(Self.routeLost)
        await waitUntil { entries(after: start) == ["engine.stop", "engine.keepRunning"] }

        session.routeAfterPreferring = Self.glassesRoute
        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        await waitUntil { entries(after: start).count == 4 }
        #expect(entries(after: start).suffix(2) == ["engine.stop", "engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    /// The turn goes on. The engine goes, so the owner of the tap starts a new one on the glasses.
    @Test func glassesThatConnectDuringATurnBecomeTheMicrophone() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        _ = await arm()
        await startListening()
        let start = log.entries.count
        session.routeAfterPreferring = Self.glassesRoute

        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))

        await waitUntil { entries(after: start) == ["engine.stop"] }
        #expect(coordinator.state == .listening)
    }

    @Test func aRouteChangeWithArmedModeOffDoesNotAskForTheGlasses() async {
        let observer = observe()
        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        session.finishEvents()
        await observer.value
        await settle()

        #expect(session.preferCount == 0)
    }

    /// The call begins while the app looks for the glasses. The engine must not start again under the call.
    @Test func aCallThatBeginsWhileTheAppLooksForTheGlassesPausesArmedMode() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        let start = await arm()
        let gate = Gate()
        session.preferGate = gate
        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        await waitUntil { gate.isWaiting }

        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.preferGate = nil
        gate.open()
        await settle()

        #expect(entries(after: start) == ["engine.stop"])
        #expect(voice.armedState == .paused)
    }

    // MARK: A reset of the media services

    @Test func aResetWhileIdleBuildsTheAudioAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()

        session.send(.mediaServicesReset)

        await waitUntil { entries(after: start).last == "engine.keepRunning" }
        #expect(entries(after: start) == ["speaker.rebuild", "engine.stop", "activate(default)", "engine.keepRunning"])
        #expect(voice.armedState == .armed)
        #expect(ownership.owner == .voice)
    }

    @Test func aResetDuringATurnStopsItAndArmsAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        await startListening()

        session.send(.mediaServicesReset)

        await waitUntil { coordinator.state == .idle && voice.armedState == .armed }
        await waitUntil { log.entries.last == "engine.keepRunning" }
        #expect(activations(after: start) == 1)
        #expect(!entries(after: start).contains("deactivate"))
        #expect(coordinator.failure == nil)
    }

    @Test func aResetLeavesTheEngineToTheAudioCheck() async {
        let observer = observe()
        defer { observer.cancel() }
        ownership.claim(.audioCheck)
        await voice.setArmed(true)
        #expect(voice.armedState == .stopped(.audioInUse))

        session.send(.mediaServicesReset)
        await waitUntil { log.entries.contains("speaker.rebuild") }
        await settle()

        #expect(!log.entries.contains("engine.stop"))
        #expect(ownership.owner == .audioCheck)
    }

    // MARK: Music of another app

    @Test func openingTheAppLeavesPlayingMusicAlone() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.otherAudioPlays = true
        let start = log.entries.count

        await voice.rearmIfNeeded()

        #expect(entries(after: start).isEmpty)
        #expect(voice.armedState == .paused)

        // The music has stopped, and iOS sent no end event.
        session.otherAudioPlays = false
        await voice.rearmIfNeeded()
        #expect(voice.armedState == .armed)
    }

    @Test func aPressTakesTheAudioFromPlayingMusic() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        session.otherAudioPlays = true

        coordinator.trigger()

        await waitUntil { transcriber.isTranscribing }
        #expect(voice.armedState == .armed)
    }

    @Test func aCallThatBeginsWhileTheAppLooksForMusicKeepsArmedModePaused() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        let gate = Gate()
        session.otherAudioGate = gate
        let start = log.entries.count
        let opening = Task { await voice.rearmIfNeeded() }
        await waitUntil { gate.isWaiting }

        session.send(.interruptionBegan)
        await waitUntil { entries(after: start).contains("engine.stop") }
        gate.open()
        await opening.value

        #expect(voice.armedState == .paused)
        #expect(activations(after: start) == 0)
    }

    // MARK: Starting in the background

    @Test func canStartInBackgroundFollowsTheTurnAndTheArmedState() async {
        let observer = observe()
        defer { observer.cancel() }
        #expect(!coordinator.canStartInBackground)

        // A press during a turn stops or interrupts it. That needs no new session.
        await startListening()
        #expect(coordinator.canStartInBackground)
        coordinator.trigger()
        await waitUntil { coordinator.state == .idle }
        #expect(!coordinator.canStartInBackground)

        _ = await arm()
        #expect(coordinator.canStartInBackground)
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }
        #expect(coordinator.canStartInBackground)

        session.activationError = Self.refusal
        session.send(.interruptionEnded(shouldResume: true))
        await passRetryWaits(9)
        await waitUntil { voice.armedState == .stopped(.refused(String(describing: Self.refusal))) }
        #expect(!coordinator.canStartInBackground)
    }
}
