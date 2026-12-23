import Observation

/// The step of the audio test on the Home screen.
public enum AudioCheckPhase: Sendable, Equatable {
    case idle
    /// Asking for the microphone and activating the session.
    case starting
    case recording
    case playingBack
    /// The last test played the recording to the end.
    case finished
    case failed(AudioCheckFailure)

    /// True while a test runs.
    public var isRunning: Bool {
        switch self {
        case .starting, .recording, .playingBack: true
        case .idle, .finished, .failed: false
        }
    }
}

/// Why the audio test stopped early.
public enum AudioCheckFailure: Sendable, Equatable {
    /// The user did not allow the microphone.
    case microphoneDenied
    /// iOS refused the audio session. The text is the system error.
    case sessionFailed(String)
    /// The device in use went away during the test, for example the glasses were folded.
    case routeLost
    /// A phone call or another app took the audio.
    case interrupted
    /// Recording or playback failed. The text is the system error.
    case audioFailed(String)
    /// iOS did not release the audio session, so it is still active. The text is the system error.
    case releaseFailed(String)
}

/// The Milestone 2 audio check: shows the current audio route and runs the
/// record-and-play-back test. See "Milestone 2: Audio path proof" in docs/PLAN.md.
///
/// The session lifetime follows the plan's "on demand" mode: the test activates the
/// session and deactivates it at the end. The user can also hold the session active,
/// to see the Bluetooth HFP route and how it changes when the glasses are folded.
///
/// While a test runs or the user holds the session, the audio check owns the audio, so no voice turn can start.
/// While voice owns the audio, a test and the hold do nothing (ADR 0033).
@MainActor
@Observable
public final class AudioCheck {
    /// The route iOS uses for this app's audio.
    public private(set) var route: AudioRoute = .none
    /// The reason of the last route change, or nil before the first change.
    public private(set) var lastRouteChange: AudioRouteChangeReason?
    public private(set) var phase: AudioCheckPhase = .idle
    /// True while the user holds the session active.
    public private(set) var isSessionActive = false
    /// The mode for the next activation.
    public private(set) var mode: AudioSessionMode = .standard
    /// True while the hold switch or a mode change waits for iOS.
    public private(set) var isChangingSession = false

    /// True while a test runs or the session changes. Every action is ignored then,
    /// and the Home screen disables its controls.
    public var isBusy: Bool {
        phase.isRunning || isChangingSession
    }

    @ObservationIgnored private let session: any AudioSessionManaging
    @ObservationIgnored private let loopback: any AudioLoopback
    @ObservationIgnored private let cues: any CuePlaying
    @ObservationIgnored private let permission: any MicrophonePermission
    @ObservationIgnored private let ownership: AudioOwnership
    @ObservationIgnored private let recordDuration: Duration
    @ObservationIgnored private var testTask: Task<Void, Never>?
    /// Set when a session event stops the test, so the test can report why.
    @ObservationIgnored private var stopReason: AudioCheckFailure?

    public init(
        session: any AudioSessionManaging,
        loopback: any AudioLoopback,
        cues: any CuePlaying,
        permission: any MicrophonePermission,
        ownership: AudioOwnership,
        recordDuration: Duration = .seconds(5)
    ) {
        self.session = session
        self.loopback = loopback
        self.cues = cues
        self.permission = permission
        self.ownership = ownership
        self.recordDuration = recordDuration
    }

    /// Shows the current route, then follows route changes and interruptions
    /// until the calling task is cancelled. Start it once, for example in `.task`.
    public func observeSession() async {
        // Subscribe first, so a change during the route read is not lost.
        let events = session.events
        route = await session.currentRoute()
        for await event in events {
            handle(event)
        }
    }

    /// Plays the start cue, records for the record duration, plays the confirm cue,
    /// plays the recording back and plays the end cue. Does nothing while a test runs, or while voice uses the audio.
    public func runLoopbackTest() async {
        guard !isBusy, testTask == nil, ownership.claim(.audioCheck) else {
            return
        }
        phase = .starting
        stopReason = nil
        // The task body starts only after this method suspends, so `testTask` is set first.
        let task = Task { await performLoopbackTest() }
        testTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Holds the session active, or releases it. Does nothing while busy, or while voice uses the audio.
    public func setSessionActive(_ active: Bool) async {
        guard !isBusy, active != isSessionActive, ownership.claim(.audioCheck) else {
            return
        }
        isChangingSession = true
        defer {
            isChangingSession = false
            releaseAudioWhenUnused()
        }
        if active {
            do {
                route = try await session.activate(mode: mode, sharing: .exclusive)
                isSessionActive = true
            } catch {
                // `activate` throws before the session becomes active, so it stays inactive.
                phase = .failed(.sessionFailed(String(describing: error)))
            }
        } else {
            do {
                try await session.deactivate()
                isSessionActive = false
            } catch {
                phase = .failed(.releaseFailed(String(describing: error)))
            }
        }
    }

    /// Chooses the mode. A held session changes to the new mode at once.
    /// If iOS refuses the new mode, the held session keeps the old one. Does nothing while busy.
    public func setMode(_ newMode: AudioSessionMode) async {
        guard !isBusy, newMode != mode else {
            return
        }
        guard isSessionActive else {
            mode = newMode
            return
        }
        isChangingSession = true
        defer {
            isChangingSession = false
        }
        do {
            route = try await session.activate(mode: newMode, sharing: .exclusive)
            mode = newMode
        } catch {
            phase = .failed(.sessionFailed(String(describing: error)))
        }
    }

    /// Runs the test and its cleanup. The phase stays "running" until the cleanup has ended,
    /// so no other action can start while the engine stops and the session is deactivated.
    private func performLoopbackTest() async {
        let outcome = await runStepsAndCleanUp()
        testTask = nil
        phase = outcome
        releaseAudioWhenUnused()
    }

    /// Gives the audio back when no test runs and the user does not hold the session.
    private func releaseAudioWhenUnused() {
        guard !isBusy, !isSessionActive else {
            return
        }
        ownership.release(.audioCheck)
    }

    /// Returns the final phase of the test.
    private func runStepsAndCleanUp() async -> AudioCheckPhase {
        guard await permission.request() else {
            return .failed(.microphoneDenied)
        }
        let ownsSession = !isSessionActive
        if ownsSession {
            do {
                route = try await session.activate(mode: mode, sharing: .exclusive)
            } catch {
                return .failed(.sessionFailed(String(describing: error)))
            }
        }

        let outcome: AudioCheckPhase
        do {
            try await recordAndPlayBack()
            outcome = .finished
        } catch is CancellationError {
            outcome = .failed(stopReason ?? .interrupted)
        } catch {
            outcome = .failed(stopReason ?? .audioFailed(String(describing: error)))
        }

        loopback.stop()
        if ownsSession {
            do {
                try await session.deactivate()
            } catch {
                // The test result stays on screen. The switch shows that the session is still
                // active, so the user can turn it off to try the release again.
                isSessionActive = true
            }
        }
        return outcome
    }

    private func recordAndPlayBack() async throws {
        // "Speak now" appears only after the start cue, when the recording really starts.
        try await cues.play(.start)
        try Task.checkCancellation()
        phase = .recording
        try await loopback.record(for: recordDuration)
        try Task.checkCancellation()
        try await cues.play(.confirm)
        try Task.checkCancellation()
        phase = .playingBack
        try await loopback.playRecording()
        try Task.checkCancellation()
        try await cues.play(.end)
    }

    private func handle(_ event: AudioSessionEvent) {
        switch event {
        case let .routeChanged(newRoute, reason):
            route = newRoute
            lastRouteChange = reason
            if reason == .oldDeviceUnavailable {
                stopTest(because: .routeLost)
            }
        case .interruptionBegan, .mediaServicesReset:
            // iOS has already deactivated the session.
            isSessionActive = false
            stopTest(because: .interrupted)
            // A running test gives the audio back at its end.
            releaseAudioWhenUnused()
        case .interruptionEnded, .inputsChanged:
            // Milestone 2 does not restart audio by itself. The user starts a new test. A new test also looks for the glasses.
            break
        }
    }

    private func stopTest(because reason: AudioCheckFailure) {
        guard let testTask else {
            return
        }
        stopReason = reason
        testTask.cancel()
    }
}
