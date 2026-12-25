import CMGCore
import Foundation
import Testing

/// Tests of armed mode: the session and the engine stay on between turns, so a trigger can start a turn while the
/// phone is locked (ADR 0035), and they come back after a phone call (ADR 0043).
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
    private static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let airPods = AudioPort(id: "airpods", name: "AirPods Pro", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let airPodsRoute = AudioRoute(inputs: [airPods], outputs: [airPods])
    /// The glasses were folded, so the audio moved to the phone.
    private static let routeLost = AudioSessionEvent.routeChanged(phoneRoute, reason: .oldDeviceUnavailable)
    /// The glasses were unfolded. iOS tells it before it moves to their microphone.
    private nonisolated static let glassesConnected = AudioSessionEvent.routeChanged(phoneRoute, reason: .newDeviceAvailable)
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
    private let choice = Choice()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator

    /// What the user chose in Settings.
    @MainActor
    private final class Choice {
        var rule = GlassesRule()
    }

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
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
            glasses: { [choice] in choice.rule },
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

    /// Turns armed mode on without the glasses.
    private func waitForGlasses() async {
        await voice.setArmed(true)
        #expect(voice.armedState == .stopped(.noGlasses))
    }

    private func entries(after count: Int) -> [String] {
        Array(log.entries.dropFirst(count))
    }

    private func activations(after count: Int) -> Int {
        entries(after: count).filter { $0 == "activate(default, mixed)" }.count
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

        #expect(log.entries == ["permission", "activate(default, mixed)", "engine.keepRunning"])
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
        #expect(!log.entries.contains("activate(default, mixed)"))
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
        #expect(entries(after: start) == ["engine.stop", "activate(default, mixed)", "engine.keepRunning"])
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

        #expect(entries(after: start) == ["activate(default, mixed)", "engine.keepRunning"])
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
        #expect(entries(after: start).suffix(2) == ["activate(default, mixed)", "engine.keepRunning"])
    }

    // MARK: Route changes

    @Test func aRouteChangeWhileIdleStartsTheEngineAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        // While the route changes, the input has no format for a moment.
        engine.keepRunningErrors = [Self.refusal, Self.refusal]

        session.send(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))
        await passRetryWaits(2)

        await waitUntil { entries(after: start).count == 5 }
        // After a failed start, the session is activated again: iOS may have taken it away with no event (ADR 0043).
        #expect(entries(after: start) == [
            "engine.keepRunning",
            "activate(default, mixed)",
            "engine.keepRunning",
            "activate(default, mixed)",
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

        session.send(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))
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

    /// While the gateway thinks nothing plays, so only the engine keeps the app awake in the background (ADR 0043).
    @Test func anEngineThatIOSStoppedDuringATurnStartsAgain() async {
        _ = await arm()
        await startListening()
        let start = log.entries.count

        engine.simulateStop()
        await settle()

        #expect(entries(after: start) == ["engine.keepRunning"])
        #expect(coordinator.state == .listening)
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

    /// The turn goes on. The engine goes, so the owner of the tap starts a new one on the glasses.
    @Test func glassesThatConnectDuringATurnBecomeTheMicrophone() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        await startListening()
        let start = log.entries.count
        session.routeAfterPreferring = Self.glassesRoute

        session.send(Self.glassesConnected)

        await waitUntil { entries(after: start) == ["engine.stop", "engine.keepRunning"] }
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

        // The app knows that iOS has the session, so it does not release it.
        await voice.setArmed(false)
        #expect(!entries(after: start).contains("deactivate"))
    }

    /// The engine must run while the gateway thinks. The input has no format for a moment, so the first start fails.
    @Test func anEngineThatFailsDuringATurnStartsWithTheNextRouteChange() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        await startListening()
        let start = log.entries.count
        engine.keepRunningErrors = [Self.refusal]
        session.routeAfterPreferring = Self.glassesRoute

        session.send(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        await waitUntil { entries(after: start) == ["engine.stop", "engine.keepRunning"] }
        session.send(.routeChanged(Self.glassesRoute, reason: .override))

        await waitUntil { entries(after: start) == ["engine.stop", "engine.keepRunning", "engine.keepRunning"] }
        #expect(coordinator.state == .listening)
    }

    // MARK: Without the glasses (ADR 0044)

    /// The phone microphone never listens for the wake phrase, so the app does not even take the session.
    @Test func withoutTheGlassesArmedModeWaitsAndLeavesTheMicrophoneAlone() async {
        session.routeAfterActivation = Self.phoneRoute

        await waitForGlasses()

        #expect(log.entries == ["permission"])
        #expect(voice.armedSince == nil)
        // The audio check can have the audio, and a trigger must open the app: iOS refuses to record from the background.
        #expect(ownership.owner == nil)
        #expect(!coordinator.canStartInBackground)
    }

    @Test(arguments: [glassesConnected, .inputsChanged])
    func glassesThatConnectStartArmedModeWithNoTap(event: AudioSessionEvent) async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        let start = log.entries.count

        session.routeAfterActivation = Self.glassesRoute
        session.send(event)

        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start) == ["activate(default, mixed)", "engine.keepRunning"])
        #expect(ownership.owner == .voice)
    }

    @Test func foldedGlassesReleaseTheMicrophoneAndUnfoldedOnesTakeItAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        var switches: [Bool] = []
        voice.onArmedSwitch = { switches.append($0) }

        session.routeAfterActivation = Self.phoneRoute
        session.send(Self.routeLost)
        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(entries(after: start) == ["engine.stop", "deactivate"])

        session.routeAfterActivation = Self.glassesRoute
        session.send(Self.glassesConnected)
        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start).suffix(2) == ["activate(default, mixed)", "engine.keepRunning"])
        // The switch stays on the whole time.
        #expect(switches.isEmpty)
    }

    /// The wake phrase listener follows `.armed`, so the state changes with the event and not after the next answer of iOS.
    @Test func theStateIsNotArmedFromTheMomentTheRouteLeavesTheGlasses() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        let gate = Gate()
        session.availabilityGate = gate

        session.send(Self.routeLost)

        await waitUntil { gate.isWaiting }
        #expect(voice.armedState == .starting)
        session.availabilityGate = nil
        gate.open()
    }

    /// iOS lists the glasses first and moves to them a moment later. The engine never runs on the phone in between.
    @Test func armedModeWaitsUntilIOSUsesTheGlasses() async {
        session.routeAfterActivation = Self.phoneRoute
        session.listedHeadsets = [Self.glasses]
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { clock.sleeperCount == 1 }
        #expect(log.entries == ["permission", "activate(default, mixed)"])
        #expect(voice.armedState == .starting)

        session.routeAfterPreferring = Self.glassesRoute
        clock.advance(by: .milliseconds(500))
        await arming.value

        #expect(log.entries == ["permission", "activate(default, mixed)", "engine.stop", "engine.keepRunning"])
        #expect(voice.armedState == .armed)
    }

    @Test func glassesThatGoAwayWhileArmedModeStartsReleaseTheSession() async {
        session.routeAfterActivation = Self.phoneRoute
        session.listedHeadsets = [Self.glasses]
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { clock.sleeperCount == 1 }

        session.listedHeadsets = []
        clock.advance(by: .milliseconds(500))
        await arming.value

        #expect(voice.armedState == .stopped(.noGlasses))
        #expect(log.entries.suffix(2) == ["engine.stop", "deactivate"])
        #expect(!log.entries.contains("engine.keepRunning"))
        #expect(clock.sleeperCount == 0)
    }

    /// iOS lists the glasses but stays on the phone. The app gives up and does not try for ever (ADR 0035).
    @Test func glassesThatIOSNeverUsesStopArmedMode() async {
        session.routeAfterActivation = Self.phoneRoute
        session.listedHeadsets = [Self.glasses]
        let arming = Task { await voice.setArmed(true) }
        await passRetryWaits(9)
        await arming.value

        guard case .stopped(.refused) = voice.armedState else {
            Issue.record("Expected a refusal, got \(voice.armedState)")
            return
        }
        #expect(!log.entries.contains("engine.keepRunning"))
        #expect(log.entries.last == "deactivate")
    }

    /// The glasses connect while iOS still answers "no glasses". The event comes only once.
    @Test func glassesThatConnectDuringTheAnswerOfIOSAreNotMissed() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        let gate = Gate()
        session.availabilityGate = gate
        let arming = Task { await voice.setArmed(true) }
        await waitUntil { gate.isWaiting }

        session.routeAfterActivation = Self.glassesRoute
        session.send(Self.glassesConnected)
        await settle()
        session.availabilityGate = nil
        gate.open()
        await arming.value

        await waitUntil { voice.armedState == .armed }
    }

    /// The glasses go away after iOS has answered "glasses", and before the app reads the answer.
    @Test func anOldAnswerOfIOSDoesNotArmThePhone() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        let gate = Gate()
        session.preferGate = gate
        session.send(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))
        await waitUntil { gate.isWaiting }

        session.routeAfterActivation = Self.phoneRoute
        session.send(Self.routeLost)
        await waitUntil { voice.armedState == .starting }
        session.preferGate = nil
        gate.open()
        // The app asks again, hears "phone", and looks for the glasses once more after the wait.
        await passRetryWaits(1)

        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(!entries(after: start).contains("engine.keepRunning"))
    }

    /// The question by hand gets no audio. Armed mode still waits for the glasses.
    @Test func aTurnThatFailsWhileWaitingDoesNotEndTheWait() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        session.activationError = Self.refusal
        coordinator.trigger()
        await passRetryWaits(9)
        await waitUntil { coordinator.state == .idle }
        #expect(coordinator.failure == .audio(String(describing: Self.refusal)))
        #expect(voice.armedState == .stopped(.noGlasses))

        session.activationError = nil
        session.routeAfterActivation = Self.glassesRoute
        session.send(Self.glassesConnected)

        await waitUntil { voice.armedState == .armed }
    }

    /// Only a device that connects tries again after a refusal. The changes that the app itself causes must not, or it
    /// would try for ever.
    @Test func glassesThatConnectAfterARefusalStartArmedMode() async {
        let observer = observe()
        defer { observer.cancel() }
        session.activationError = Self.refusal
        let arming = Task { await voice.setArmed(true) }
        await passRetryWaits(9)
        await arming.value
        #expect(voice.armedState == .stopped(.refused(String(describing: Self.refusal))))
        session.activationError = nil
        let start = log.entries.count

        session.send(.routeChanged(Self.glassesRoute, reason: .categoryChange))
        session.send(.inputsChanged)
        await settle()
        #expect(entries(after: start).isEmpty)

        session.send(Self.glassesConnected)
        await waitUntil { voice.armedState == .armed }
    }

    /// The talk button works on the phone. At the end the state is not `.armed`, or the listener would use the phone.
    @Test func aTurnOnThePhoneNeverArmsThePhone() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        let start = log.entries.count

        await startListening()
        #expect(voice.armedState == .starting)
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }
        #expect(voice.armedState != .armed)

        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(entries(after: start).suffix(2) == ["engine.stop", "deactivate"])
    }

    @Test func glassesFoldedDuringATurnLeaveArmedModeWaiting() async {
        let observer = observe()
        defer { observer.cancel() }
        _ = await arm()
        await startListening()

        session.routeAfterActivation = Self.phoneRoute
        session.send(Self.routeLost)

        await waitUntil { coordinator.state == .idle }
        #expect(voice.armedState != .armed)
        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(log.entries.suffix(2) == ["engine.stop", "deactivate"])
    }

    /// The press takes the audio and is stopped before it has it. The glasses connected in between.
    @Test func glassesThatConnectDuringATurnThatNeverBeganStartArmedMode() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        session.activationError = Self.refusal
        coordinator.trigger()
        await waitUntil { clock.sleeperCount == 1 }
        session.activationError = nil
        session.routeAfterActivation = Self.glassesRoute
        session.send(Self.glassesConnected)
        await settle()

        coordinator.trigger()

        await waitUntil { coordinator.state == .idle && voice.armedState == .armed }
    }

    /// The app was suspended while it waited, so it may have missed the glasses. Opening it looks again.
    @Test func openingTheAppLooksForTheGlassesAgain() async {
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        await voice.rearmIfNeeded()
        #expect(voice.armedState == .stopped(.noGlasses))

        session.routeAfterActivation = Self.glassesRoute
        await voice.rearmIfNeeded()

        #expect(voice.armedState == .armed)
    }

    @Test func turningArmedOffWhileWaitingStaysOffWhenTheGlassesConnect() async {
        let observer = observe()
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        await voice.setArmed(false)
        #expect(voice.armedState == .off)

        session.routeAfterActivation = Self.glassesRoute
        session.send(Self.glassesConnected)
        session.finishEvents()
        await observer.value
        await settle()

        #expect(log.entries == ["permission"])
        #expect(voice.armedState == .off)
    }

    // MARK: Another headset (ADR 0050)

    @Test func anotherHeadsetDoesNotArm() async {
        session.routeAfterActivation = Self.airPodsRoute

        await waitForGlasses()

        #expect(log.entries == ["permission"])
        #expect(voice.otherHeadset == "AirPods Pro")
        #expect(ownership.owner == nil)
        #expect(!coordinator.canStartInBackground)
    }

    /// iOS keeps the phone as the microphone while the AirPods only play music. The user still wants to know what is connected.
    @Test func anotherHeadsetThatConnectsOrGoesAwayWhileWaitingIsNamed() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        #expect(voice.otherHeadset == nil)

        session.listedHeadsets = [Self.airPods]
        session.send(.inputsChanged)
        await waitUntil { voice.otherHeadset == "AirPods Pro" }

        session.listedHeadsets = []
        session.send(.inputsChanged)
        await waitUntil { voice.otherHeadset == nil }
        #expect(voice.armedState == .stopped(.noGlasses))
        #expect(log.entries == ["permission"])
    }

    /// The glasses are folded and iOS moves to the AirPods, not to the phone.
    @Test func anotherHeadsetInPlaceOfTheGlassesReleasesTheMicrophoneUntilTheyAreBack() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()

        session.routeAfterActivation = Self.airPodsRoute
        session.send(.routeChanged(Self.airPodsRoute, reason: .oldDeviceUnavailable))
        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(entries(after: start) == ["engine.stop", "deactivate"])
        #expect(voice.otherHeadset == "AirPods Pro")

        // Both are connected now. Armed mode takes the glasses.
        session.listedHeadsets = [Self.airPods, Self.glasses]
        session.routeAfterActivation = Self.glassesRoute
        session.send(.routeChanged(Self.airPodsRoute, reason: .newDeviceAvailable))
        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start).suffix(2) == ["activate(default, mixed)", "engine.keepRunning"])
        #expect(voice.otherHeadset == nil)
    }

    /// iOS gives the route to a headset that connects. It still remembers the request for the glasses, so only a new
    /// activation asks for them again. It comes after 1.5 seconds, because iOS may still be on its way to the glasses.
    /// The engine never runs on the AirPods in between.
    @Test func anotherHeadsetThatTakesTheRouteGivesItBackToTheGlasses() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        session.listedHeadsets = [Self.glasses, Self.airPods]
        session.routeAfterPreferring = Self.airPodsRoute

        session.send(.routeChanged(Self.airPodsRoute, reason: .newDeviceAvailable))
        await waitUntil { voice.armedState == .starting && clock.sleeperCount == 1 }
        await passRetryWaits(2)
        #expect(entries(after: start) == ["engine.stop"])
        await passRetryWaits(1)

        await waitUntil { voice.armedState == .armed }
        #expect(entries(after: start) == ["engine.stop", "activate(default, mixed)", "engine.stop", "engine.keepRunning"])
    }

    @Test func anotherHeadsetThatKeepsTheRouteStopsArmedMode() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        session.listedHeadsets = [Self.glasses, Self.airPods]
        session.routeAfterActivation = Self.airPodsRoute

        session.send(.routeChanged(Self.airPodsRoute, reason: .newDeviceAvailable))
        await passRetryWaits(9)

        await waitUntil { ownership.owner == nil }
        guard case .stopped(.refused) = voice.armedState else {
            Issue.record("Expected a refusal, got \(voice.armedState)")
            return
        }
        #expect(!entries(after: start).contains("engine.keepRunning"))
        #expect(log.entries.last == "deactivate")
    }

    /// The attempts of the app change the route too. Each change must not add another round of attempts.
    @Test func routeChangesDuringTheAttemptsDoNotAddAttempts() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.airPodsRoute
        await waitForGlasses()
        session.listedHeadsets = [Self.airPods, Self.glasses]
        let start = log.entries.count

        session.send(.routeChanged(Self.airPodsRoute, reason: .newDeviceAvailable))
        for _ in 0..<9 {
            await waitUntil { clock.sleeperCount == 1 }
            session.send(.routeChanged(Self.airPodsRoute, reason: .categoryChange))
            await settle()
            await passRetryWaits(1)
        }

        await waitUntil { ownership.owner == nil }
        await settle()
        // The first attempt, and every third one after it.
        #expect(activations(after: start) == 4)
        #expect(clock.sleeperCount == 0)
    }

    /// The talk button works with every microphone (ADR 0044). The listener stays off after it.
    @Test func aTurnOnAnotherHeadsetWorksAndDoesNotArm() async {
        let observer = observe()
        defer { observer.cancel() }
        session.routeAfterActivation = Self.airPodsRoute
        await waitForGlasses()

        await startListening()
        #expect(coordinator.state == .listening)
        #expect(voice.armedState == .starting)
        clock.advance(by: .seconds(6))
        await waitUntil { coordinator.state == .idle }

        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(log.entries.suffix(2) == ["engine.stop", "deactivate"])
    }

    @Test func glassesChosenWhileWaitingStartArmedMode() async {
        let sunnies = AudioPort(id: "sunnies", name: "Sunnies", kind: .bluetoothHFP)
        session.routeAfterActivation = AudioRoute(inputs: [sunnies], outputs: [sunnies])
        await waitForGlasses()
        #expect(voice.otherHeadset == "Sunnies")

        choice.rule = GlassesRule(chosenID: "sunnies")
        voice.followGlassesChoice()

        await waitUntil { voice.armedState == .armed }
        #expect(voice.otherHeadset == nil)
    }

    @Test func choosingOtherGlassesWhileArmedStopsAtOnce() async {
        let start = await arm()

        choice.rule = GlassesRule(chosenID: "sunnies")
        voice.followGlassesChoice()
        #expect(voice.armedState == .starting)

        await waitUntil { voice.armedState == .stopped(.noGlasses) && ownership.owner == nil }
        #expect(entries(after: start) == ["engine.stop", "deactivate"])
        #expect(voice.otherHeadset == "Ray-Ban Meta")
    }

    @Test func choosingGlassesWithArmedModeOffTouchesNothing() async {
        voice.followGlassesChoice()
        await settle()

        #expect(log.entries.isEmpty)
        #expect(voice.armedState == .off)
    }

    /// The Settings screen shows them.
    @Test func theConnectedHeadsetsAreTheOnesOfTheSession() async {
        session.listedHeadsets = [Self.airPods, Self.glasses]
        #expect(await voice.connectedHeadsets() == [Self.airPods, Self.glasses])
        #expect(log.entries.isEmpty)
    }

    // MARK: A reset of the media services

    @Test func aResetWhileIdleBuildsTheAudioAgain() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()

        session.send(.mediaServicesReset)

        await waitUntil { entries(after: start).last == "engine.keepRunning" }
        #expect(entries(after: start) == ["speaker.rebuild", "engine.stop", "activate(default, mixed)", "engine.keepRunning"])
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

    // MARK: Starting in the background

    /// Lets `count` waits for the glasses pass.
    private func passLooks(_ count: Int) async {
        for _ in 0..<count {
            await waitUntil { clock.sleeperCount == 1 }
            clock.advance(by: .seconds(1))
            await waitUntil { clock.sleeperCount == 0 }
        }
    }

    @Test func anIntentArmsWithNoScreen() async {
        #expect(await voice.armWithoutScreen() == .armed)
        #expect(log.entries == ["permission", "activate(default, mixed)", "engine.keepRunning"])

        // Bluetooth can connect again while it listens.
        #expect(await voice.armWithoutScreen() == .armed)
        #expect(log.entries.count == 3)
    }

    @Test func anIntentWaitsForGlassesThatIOSListsLater() async {
        session.listedHeadsets = []
        session.routeAfterActivation = Self.phoneRoute
        let intent = Task { await voice.armWithoutScreen() }
        await passLooks(3)
        await waitUntil { clock.sleeperCount == 1 }
        #expect(voice.armedState == .stopped(.noGlasses))
        #expect(activations(after: 0) == 0)

        session.listedHeadsets = nil
        session.routeAfterActivation = Self.glassesRoute
        await passLooks(1)

        #expect(await intent.value == .armed)
        #expect(activations(after: 0) == 1)
    }

    @Test func anIntentWithNoGlassesStopsLooking() async {
        session.routeAfterActivation = Self.airPodsRoute
        let intent = Task { await voice.armWithoutScreen(looks: 3) }
        await passLooks(2)

        #expect(await intent.value == .stopped(.noGlasses))
        #expect(voice.otherHeadset == Self.airPods.name)
        #expect(activations(after: 0) == 0)
        #expect(ownership.owner == nil)
    }

    /// iOS refuses the app until its intent runs.
    @Test func anIntentTriesAgainAfterARefusalFromBefore() async {
        session.activationError = Self.refusal
        let early = Task { await voice.setArmed(true) }
        await waitUntil { clock.sleeperCount == 1 }
        let intent = Task { await voice.armWithoutScreen() }
        await passRetryWaits(8)
        await waitUntil { clock.sleeperCount == 1 }
        clock.advance(by: .milliseconds(500))
        await early.value
        session.activationError = nil
        await waitUntil { voice.armedState == .armed || clock.sleeperCount == 1 }
        if clock.sleeperCount == 1 {
            await passRetryWaits(1)
        }

        #expect(await intent.value == .armed)
    }

    @Test func anIntentThatIOSRefusesReturnsTheRefusal() async {
        session.activationError = Self.refusal
        let intent = Task { await voice.armWithoutScreen() }
        await passRetryWaits(9)

        #expect(await intent.value == .stopped(.refused(String(describing: Self.refusal))))
        #expect(ownership.owner == nil)
    }

    @Test func anIntentDoesNotUndoTheSwitch() async {
        session.listedHeadsets = []
        session.routeAfterActivation = Self.phoneRoute
        let intent = Task { await voice.armWithoutScreen() }
        await waitUntil { clock.sleeperCount == 1 }

        await voice.setArmed(false)
        session.listedHeadsets = nil
        session.routeAfterActivation = Self.glassesRoute
        await passLooks(1)

        #expect(await intent.value == .off)
        #expect(activations(after: 0) == 0)
    }

    @Test func anIntentDuringACallLeavesItToTheEndOfTheCall() async {
        let observer = observe()
        defer { observer.cancel() }
        let start = await arm()
        session.send(.interruptionBegan)
        await waitUntil { voice.armedState == .paused }

        let intent = Task { await voice.armWithoutScreen() }
        await passLooks(2)
        await waitUntil { clock.sleeperCount == 1 }
        #expect(voice.armedState == .paused)
        #expect(activations(after: start) == 0)

        session.send(.interruptionEnded(shouldResume: true))
        await waitUntil { voice.armedState == .armed }
        await passLooks(1)
        #expect(await intent.value == .armed)
    }

    @Test func anIntentDuringATurnOnThePhoneArmsAtItsEnd() async {
        session.routeAfterActivation = Self.phoneRoute
        await waitForGlasses()
        await startListening()

        #expect(await voice.armWithoutScreen() == .starting)

        session.routeAfterActivation = Self.glassesRoute
        session.routeAfterPreferring = Self.glassesRoute
        coordinator.trigger()
        await waitUntil { voice.armedState == .armed }
    }

    @Test func theStateCallbackFollowsEveryChange() async {
        var states: [ArmedState] = []
        voice.onArmedState = { states.append($0) }

        await voice.setArmed(true)
        await voice.setArmed(true)
        await voice.setArmed(false)

        #expect(states == [.starting, .armed, .off])
    }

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
