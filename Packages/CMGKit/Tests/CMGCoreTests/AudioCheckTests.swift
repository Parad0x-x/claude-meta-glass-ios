import CMGCore
import Testing

// The time limit turns a test that waits forever (a stop that never comes) into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AudioCheckTests {
    private static let glasses = AudioPort(id: "glasses-hfp", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )

    private let log = CallLog()
    private let session: FakeAudioSession
    private let loopback: FakeLoopback
    private let cues: FakeCues
    private let permission: FakeMicrophonePermission
    private let ownership = AudioOwnership()
    private let check: AudioCheck

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        loopback = FakeLoopback(log: log)
        cues = FakeCues(log: log)
        permission = FakeMicrophonePermission(log: log)
        check = AudioCheck(
            session: session,
            loopback: loopback,
            cues: cues,
            permission: permission,
            ownership: ownership,
            recordDuration: .seconds(5)
        )
    }

    // MARK: Loopback test

    @Test func loopbackTestRunsTheStepsInOrder() async {
        await check.runLoopbackTest()

        #expect(log.entries == [
            "permission",
            "activate(default, exclusive)",
            "cue(start)",
            "record(5.0 seconds)",
            "cue(confirm)",
            "play",
            "cue(end)",
            "stop",
            "deactivate",
        ])
        #expect(check.phase == .finished)
    }

    @Test func speakNowAppearsOnlyAfterTheStartCue() async {
        var phaseDuringStartCue: AudioCheckPhase?
        var phaseDuringRecording: AudioCheckPhase?
        cues.onPlay = { cue in
            if cue == .start {
                phaseDuringStartCue = check.phase
            }
        }
        loopback.onRecord = { phaseDuringRecording = check.phase }

        await check.runLoopbackTest()

        #expect(phaseDuringStartCue == .starting)
        #expect(phaseDuringRecording == .recording)
    }

    @Test func loopbackTestShowsTheRouteOfTheActiveSession() async {
        await check.runLoopbackTest()

        #expect(check.route == Self.glassesRoute)
    }

    @Test func loopbackTestUsesTheChosenMode() async {
        await check.setMode(.voiceChat)
        await check.runLoopbackTest()

        #expect(log.entries.contains("activate(voiceChat, exclusive)"))
        #expect(!log.entries.contains("activate(default, exclusive)"))
    }

    @Test func deniedMicrophoneStopsBeforeTheSessionStarts() async {
        permission.granted = false

        await check.runLoopbackTest()

        #expect(log.entries == ["permission"])
        #expect(check.phase == .failed(.microphoneDenied))
    }

    @Test func failedActivationStopsTheTest() async {
        session.activationError = FakeAudioError(message: "no route")

        await check.runLoopbackTest()

        #expect(log.entries == ["permission", "activate(default, exclusive)"])
        guard case .failed(.sessionFailed) = check.phase else {
            Issue.record("Expected sessionFailed, got \(check.phase)")
            return
        }
    }

    @Test func failedRecordingStillEndsTheSession() async {
        loopback.recordError = FakeAudioError(message: "engine")

        await check.runLoopbackTest()

        #expect(log.entries.suffix(2) == ["stop", "deactivate"])
        #expect(!log.entries.contains("play"))
        guard case .failed(.audioFailed) = check.phase else {
            Issue.record("Expected audioFailed, got \(check.phase)")
            return
        }
    }

    @Test func secondStartWhileTheTestRunsIsIgnored() async {
        loopback.recordWaitsUntilCancelled = true
        let first = Task { await check.runLoopbackTest() }
        await waitUntil { check.phase == .recording && log.entries.contains("record(5.0 seconds)") }

        await check.runLoopbackTest()

        #expect(log.entries.filter { $0 == "permission" }.count == 1)
        first.cancel()
        await first.value
    }

    // MARK: Cleanup

    @Test func testStaysRunningUntilTheSessionIsDeactivated() async {
        let gate = Gate()
        session.deactivationGate = gate
        let test = Task { await check.runLoopbackTest() }
        await waitUntil { gate.isWaiting }

        #expect(check.phase.isRunning)

        gate.open()
        await test.value
        #expect(check.phase == .finished)
    }

    @Test func newTestDuringCleanupIsIgnored() async {
        let gate = Gate()
        session.deactivationGate = gate
        let test = Task { await check.runLoopbackTest() }
        await waitUntil { gate.isWaiting }

        await check.runLoopbackTest()

        #expect(log.entries.filter { $0 == "permission" }.count == 1)
        gate.open()
        await test.value
    }

    @Test func holdDuringCleanupIsIgnored() async {
        let gate = Gate()
        session.deactivationGate = gate
        let test = Task { await check.runLoopbackTest() }
        await waitUntil { gate.isWaiting }

        await check.setSessionActive(true)

        #expect(log.entries.filter { $0.hasPrefix("activate") }.count == 1)
        gate.open()
        await test.value
        #expect(!check.isSessionActive)
    }

    // MARK: Busy while the session changes

    @Test func testDuringHeldActivationIsIgnored() async {
        let gate = Gate()
        session.activationGate = gate
        let hold = Task { await check.setSessionActive(true) }
        await waitUntil { gate.isWaiting }

        #expect(check.isBusy)
        await check.runLoopbackTest()

        #expect(!log.entries.contains("permission"))
        gate.open()
        await hold.value
        #expect(check.isSessionActive)
        #expect(!check.isBusy)
    }

    @Test func modeChangeDuringHeldActivationIsIgnored() async {
        let gate = Gate()
        session.activationGate = gate
        let hold = Task { await check.setSessionActive(true) }
        await waitUntil { gate.isWaiting }

        await check.setMode(.voiceChat)

        #expect(check.mode == .standard)
        gate.open()
        await hold.value
        #expect(log.entries == ["activate(default, exclusive)"])
    }

    @Test func failedModeChangeKeepsTheHeldSessionAndTheOldMode() async {
        await check.setSessionActive(true)
        session.activationError = FakeAudioError(message: "busy")

        await check.setMode(.voiceChat)

        #expect(check.isSessionActive)
        #expect(check.mode == .standard)
        guard case .failed(.sessionFailed) = check.phase else {
            Issue.record("Expected sessionFailed, got \(check.phase)")
            return
        }
    }

    // MARK: Session events

    @Test func observingStartsWithTheCurrentRoute() async {
        session.routeNow = Self.phoneRoute
        let observer = Task { await check.observeSession() }
        await waitUntil { check.route == Self.phoneRoute }
        observer.cancel()
    }

    @Test func routeChangeUpdatesTheRouteAndTheReason() async {
        let observer = Task { await check.observeSession() }

        session.send(.routeChanged(Self.phoneRoute, reason: .oldDeviceUnavailable))

        await waitUntil { check.route == Self.phoneRoute }
        #expect(check.lastRouteChange == .oldDeviceUnavailable)
        observer.cancel()
    }

    @Test func removedDeviceDuringTheTestStopsItAndEndsTheSession() async {
        loopback.recordWaitsUntilCancelled = true
        let observer = Task { await check.observeSession() }
        let test = Task { await check.runLoopbackTest() }
        await waitUntil { log.entries.contains("record(5.0 seconds)") }

        session.send(.routeChanged(Self.phoneRoute, reason: .oldDeviceUnavailable))
        await test.value

        #expect(check.phase == .failed(.routeLost))
        #expect(log.entries.suffix(2) == ["stop", "deactivate"])
        #expect(!log.entries.contains("play"))
        observer.cancel()
    }

    @Test func newDeviceDuringTheTestDoesNotStopIt() async {
        let observer = Task { await check.observeSession() }
        session.send(.routeChanged(Self.glassesRoute, reason: .newDeviceAvailable))
        await waitUntil { check.lastRouteChange == .newDeviceAvailable }

        await check.runLoopbackTest()

        #expect(check.phase == .finished)
        observer.cancel()
    }

    @Test func interruptionDuringTheTestStopsIt() async {
        loopback.recordWaitsUntilCancelled = true
        let observer = Task { await check.observeSession() }
        let test = Task { await check.runLoopbackTest() }
        await waitUntil { log.entries.contains("record(5.0 seconds)") }

        session.send(.interruptionBegan)
        await test.value

        #expect(check.phase == .failed(.interrupted))
        observer.cancel()
    }

    @Test func interruptionMarksAHeldSessionAsInactive() async {
        let observer = Task { await check.observeSession() }
        await check.setSessionActive(true)

        session.send(.interruptionBegan)

        await waitUntil { !check.isSessionActive }
        observer.cancel()
    }

    // MARK: Held session

    @Test func holdingTheSessionActivatesItAndShowsTheRoute() async {
        await check.setSessionActive(true)

        #expect(check.isSessionActive)
        #expect(check.route == Self.glassesRoute)
        #expect(log.entries == ["activate(default, exclusive)"])
    }

    @Test func releasingTheSessionDeactivatesIt() async {
        await check.setSessionActive(true)
        await check.setSessionActive(false)

        #expect(!check.isSessionActive)
        #expect(log.entries == ["activate(default, exclusive)", "deactivate"])
    }

    @Test func failedReleaseKeepsTheSessionActiveAndSaysSo() async {
        await check.setSessionActive(true)
        session.deactivationError = FakeAudioError(message: "busy")

        await check.setSessionActive(false)

        #expect(check.isSessionActive)
        guard case .failed(.releaseFailed) = check.phase else {
            Issue.record("Expected releaseFailed, got \(check.phase)")
            return
        }
    }

    @Test func failedReleaseAfterTheTestShowsTheSessionAsActive() async {
        session.deactivationError = FakeAudioError(message: "busy")

        await check.runLoopbackTest()

        #expect(check.phase == .finished)
        #expect(check.isSessionActive)
    }

    @Test func failedHoldLeavesTheSessionInactive() async {
        session.activationError = FakeAudioError(message: "busy")

        await check.setSessionActive(true)

        #expect(!check.isSessionActive)
        guard case .failed(.sessionFailed) = check.phase else {
            Issue.record("Expected sessionFailed, got \(check.phase)")
            return
        }
    }

    @Test func heldSessionStaysActiveAfterTheTest() async {
        await check.setSessionActive(true)

        await check.runLoopbackTest()

        #expect(log.entries.filter { $0.hasPrefix("activate") }.count == 1)
        #expect(log.entries.last == "stop")
        #expect(!log.entries.contains("deactivate"))
        #expect(check.isSessionActive)
    }

    @Test func changingTheModeOfAHeldSessionAppliesItAtOnce() async {
        await check.setSessionActive(true)

        await check.setMode(.voiceChat)

        #expect(check.mode == .voiceChat)
        #expect(log.entries == ["activate(default, exclusive)", "activate(voiceChat, exclusive)"])
    }

    @Test func changingTheModeWithoutASessionOnlyStoresIt() async {
        await check.setMode(.voiceChat)

        #expect(check.mode == .voiceChat)
        #expect(log.entries.isEmpty)
    }

    // MARK: Who uses the audio

    @Test func nothingStartsWhileVoiceOwnsTheAudio() async {
        ownership.claim(.voice)

        await check.runLoopbackTest()
        await check.setSessionActive(true)

        #expect(check.phase == .idle)
        #expect(!check.isSessionActive)
        #expect(log.entries.isEmpty)
        #expect(ownership.owner == .voice)
    }

    @Test func theTestOwnsTheAudioUntilItsCleanupHasEnded() async {
        var ownerDuringRecording: AudioOwnership.Owner?
        loopback.onRecord = { ownerDuringRecording = ownership.owner }

        await check.runLoopbackTest()

        #expect(ownerDuringRecording == .audioCheck)
        #expect(ownership.owner == nil)
    }

    @Test func aHeldSessionOwnsTheAudioUntilTheSwitchIsOff() async {
        await check.setSessionActive(true)
        #expect(ownership.owner == .audioCheck)
        // A test on a held session does not give the audio away.
        await check.runLoopbackTest()
        #expect(ownership.owner == .audioCheck)

        await check.setSessionActive(false)

        #expect(ownership.owner == nil)
    }

    @Test func anInterruptionOfAHeldSessionFreesTheAudio() async {
        let observer = Task { await check.observeSession() }
        defer { observer.cancel() }
        await check.setSessionActive(true)

        session.send(.interruptionBegan)

        await waitUntil { !check.isSessionActive }
        #expect(ownership.owner == nil)
    }

    @Test func aResetOfTheMediaServicesFreesTheAudioOfAHeldSession() async {
        let observer = Task { await check.observeSession() }
        defer { observer.cancel() }
        await check.setSessionActive(true)

        session.send(.mediaServicesReset)

        await waitUntil { !check.isSessionActive }
        #expect(ownership.owner == nil)
    }

    @Test func aFailedHoldFreesTheAudio() async {
        session.activationError = FakeAudioError(message: "no")

        await check.setSessionActive(true)

        #expect(ownership.owner == nil)
    }

    @Test func aSessionThatIOSDoesNotReleaseKeepsTheAudio() async {
        session.deactivationError = FakeAudioError(message: "busy")

        await check.runLoopbackTest()

        #expect(check.isSessionActive)
        #expect(ownership.owner == .audioCheck)
    }
}
