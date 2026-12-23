import Foundation
import Observation

/// What armed mode does now. See "Audio session" in docs/PLAN.md and ADR 0035.
public enum ArmedState: Sendable, Equatable {
    /// The switch is off. The session is active only while a turn runs.
    case off
    /// The app asks iOS for the session, or a turn runs and armed mode follows at its end.
    case starting
    /// The session is active and the engine runs, so a trigger works while the phone is locked.
    case armed
    /// A call, Siri or another app has the audio. Armed mode comes back when it ends (ADR 0040).
    case paused
    /// The switch is on, but the app could not get or keep the audio. Opening the app tries again.
    case stopped(ArmedStop)
}

/// Why armed mode stopped.
public enum ArmedStop: Sendable, Equatable {
    /// The user did not allow the microphone.
    case microphoneDenied
    /// The audio check uses the audio (ADR 0033).
    case audioInUse
    /// iOS refused the session or the engine. The text is the system error.
    case refused(String)
}

/// iOS took the session away while the app waited for it.
private struct SessionLostError: Error, CustomStringConvertible {
    let description = "Another app or a call took the audio."
}

/// Owns the life of the audio session for voice. `TurnCoordinator` asks it to begin and to end a turn, and
/// does not call the audio session itself (ADR 0034). See "Audio session" in docs/PLAN.md.
///
/// - On demand: the session is active only while a turn runs, so music keeps its normal quality between turns.
/// - Armed: the session stays active and the engine keeps running between turns. iOS then keeps the app awake
///   in the background, and a turn can start while the phone is locked (ADR 0035).
///
/// Changes of the session take time, and a turn, the switch and iOS can all ask for one. So they run one at a
/// time, in the order they were asked for (`inOrder`). Each looks at the flags when it runs, not when it was asked for.
@MainActor
@Observable
public final class VoiceSession {
    /// How often a change is tried before it counts as refused, and the wait between two attempts. iOS refuses while
    /// Siri or a call still has the audio, and the input has no format for a moment while the route changes.
    private static let attempts = 10
    private static let retryDelay = Duration.milliseconds(500)

    public private(set) var armedState = ArmedState.off
    /// Since when armed mode holds the audio without a break. Nil when the state is not `.armed`.
    public private(set) var armedSince: Date?
    /// Called when the user turns armed mode on or off. It follows the switch, not the state: a call does not call it.
    @ObservationIgnored public var onArmedSwitch: (@MainActor (Bool) -> Void)?

    @ObservationIgnored private let session: any AudioSessionManaging
    @ObservationIgnored private let engine: any EngineKeeping
    @ObservationIgnored private let microphone: any MicrophonePermission
    @ObservationIgnored private let ownership: AudioOwnership
    @ObservationIgnored private let clock: any TurnClock
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The switch for armed mode.
    @ObservationIgnored private var isOn = false
    /// True from `claimForTurn()` until the turn has ended. The turn then has the session, and armed mode waits.
    @ObservationIgnored private var isTurnRunning = false
    /// True while our session is active, as far as the app knows.
    @ObservationIgnored private var isSessionHeld = false
    /// True from the start of an interruption until its end, or until iOS gives the session back.
    @ObservationIgnored private var isInterrupted = false
    /// How often iOS has taken the session away. A step that waits for iOS compares it before and after the wait.
    @ObservationIgnored private var lossCount = 0
    /// The ID of the microphone that the engine was built for.
    @ObservationIgnored private var microphoneID: String?
    /// iOS ends the app when the user takes the permission away, so a yes stays true.
    @ObservationIgnored private var isMicrophoneAllowed = false
    /// The last change of the session. The next one waits for it.
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    /// The changes that arm, waiting or running, so they can be cancelled.
    @ObservationIgnored private var armings: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastArmingID = 0

    /// - Parameters:
    ///   - engine: The app's one audio engine. It stops before the session is released (ADR 0014).
    ///   - ownership: Who uses the audio. Voice takes it for a turn and for armed mode (ADR 0033).
    ///   - clock: Waits between two attempts.
    ///   - now: The time for `armedSince`.
    public init(
        session: any AudioSessionManaging,
        engine: any EngineKeeping,
        microphone: any MicrophonePermission,
        ownership: AudioOwnership,
        clock: any TurnClock,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.session = session
        self.engine = engine
        self.microphone = microphone
        self.ownership = ownership
        self.clock = clock
        self.now = now
        engine.onEngineStopped = { [weak self] in
            self?.keepArmed()
        }
    }

    /// The route changes and interruptions of the audio session. Each read returns a new stream.
    var events: AsyncStream<AudioSessionEvent> {
        session.events
    }

    // MARK: Armed mode

    /// Turns armed mode on or off. Returns when the session has followed, or when iOS has refused it.
    ///
    /// Turn it on while the app is on the screen: iOS does not let an app start to record from the background.
    /// A turn that runs goes on. Armed mode starts, or the session is released, at its end.
    public func setArmed(_ on: Bool) async {
        guard on != isOn else {
            return
        }
        isOn = on
        onArmedSwitch?(on)
        if on {
            // The user holds the phone, so an interruption that never reported its end is over.
            isInterrupted = false
            setState(.starting)
            await requestArming().value
        } else {
            cancelArmings()
            setState(.off)
            await inOrder { await self.releaseWhenOff() }.value
        }
    }

    /// Tries again when armed mode is on but has lost the audio. Call it when the app comes to the foreground.
    ///
    /// While armed mode is paused and another app plays, it does nothing: to open the app is not a request to stop
    /// the music (ADR 0040). A trigger is one, and the turn then takes the audio.
    public func rearmIfNeeded() async {
        switch armedState {
        case .paused:
            let lossesBefore = lossCount
            guard await !session.isOtherAudioPlaying() else {
                return
            }
            // During the wait a call can begin, or armed mode can come back by itself.
            guard lossCount == lossesBefore, armedState == .paused else {
                return
            }
        case .stopped:
            break
        case .off, .starting, .armed:
            return
        }
        isInterrupted = false
        await requestArming().value
    }

    /// True when a turn can start without opening the app: the session is active, or it comes back by itself.
    var canStartInBackground: Bool {
        armedState == .armed || armedState == .paused
    }

    /// Follows an event of the audio session. The coordinator calls it after it has stopped its own turn.
    func handle(_ event: AudioSessionEvent) {
        switch event {
        case .interruptionBegan:
            // iOS has deactivated the session.
            lossCount += 1
            isInterrupted = true
            isSessionHeld = false
            guard isOn else {
                return
            }
            cancelArmings()
            setState(.paused)
            if !isTurnRunning {
                engine.stop()
            }
        case .interruptionEnded:
            // `shouldResume` is only a hint, and the app has no better moment to try (ADR 0040).
            isInterrupted = false
            guard isOn, !isTurnRunning else {
                // The end of the turn arms again.
                return
            }
            isSessionHeld = false
            requestArming()
        case .routeChanged, .inputsChanged:
            // The glasses may be back, or gone. iOS may not return to them by itself (ADR 0042).
            if isTurnRunning {
                followMicrophoneDuringTurn()
            } else {
                keepArmed()
            }
        case .mediaServicesReset:
            // iOS has restarted its audio services. The session is not active any more, and the engine is dead.
            lossCount += 1
            isSessionHeld = false
            // A turn stops the engine and arms again at its end. The audio check looks after the engine itself.
            guard isOn, !isTurnRunning, ownership.owner == .voice else {
                return
            }
            engine.stop()
            if armedState == .armed {
                // The audio had a break, so `armedSince` starts again.
                setState(.starting)
            }
            requestArming()
        }
    }

    /// Starts the engine again after iOS stopped it, when armed mode needs it. A turn looks after the engine itself.
    private func keepArmed() {
        guard armedState == .armed, !isTurnRunning else {
            return
        }
        requestArming()
    }

    @discardableResult
    private func requestArming() -> Task<Void, Never> {
        lastArmingID += 1
        let id = lastArmingID
        let task = inOrder {
            await self.arm()
            self.armings[id] = nil
        }
        armings[id] = task
        return task
    }

    private func cancelArmings() {
        for task in armings.values {
            task.cancel()
        }
    }

    /// Takes the session and keeps the engine running. Does nothing when the switch, a turn or an interruption says no.
    private func arm() async {
        guard isOn, !isTurnRunning, !isInterrupted, !Task.isCancelled else {
            return
        }
        if armedState != .armed {
            setState(.starting)
        }
        if !isMicrophoneAllowed {
            isMicrophoneAllowed = await microphone.request()
            guard !Task.isCancelled else {
                return
            }
        }
        guard isMicrophoneAllowed else {
            await stopArmed(because: .microphoneDenied)
            return
        }
        guard ownership.claim(.voice) else {
            await stopArmed(because: .audioInUse)
            return
        }
        do {
            try await takeSession(startsEngine: true)
            setState(.armed)
        } catch {
            // Whoever cancelled it has set the state.
            guard !Task.isCancelled else {
                return
            }
            await stopArmed(because: .refused(String(describing: error)))
        }
    }

    /// Gives up until the app is opened again. The session is released, so other apps get their quality back.
    private func stopArmed(because reason: ArmedStop) async {
        setState(.stopped(reason))
        await releaseSession()
        releaseAudioWhenUnused()
    }

    /// Runs after the switch went off. The switch can be on again by now.
    private func releaseWhenOff() async {
        guard !isOn, !isTurnRunning else {
            return
        }
        await releaseSession()
        releaseAudioWhenUnused()
    }

    private func setState(_ state: ArmedState) {
        if state != .armed {
            armedSince = nil
        } else if armedSince == nil {
            armedSince = now()
        }
        if armedState != state {
            armedState = state
        }
    }

    // MARK: A turn

    // The order of the calls for a turn: `claimForTurn()`, then `beginTurn()`, then `endTurn(interrupted:)`.
    // After a `beginTurn()` that throws there is nothing to end. A turn that stops before `beginTurn()`
    // calls `cancelTurn()`.

    /// Takes the audio for a turn. Returns false when the audio check uses it.
    func claimForTurn() -> Bool {
        guard ownership.claim(.voice) else {
            return false
        }
        isTurnRunning = true
        // The turn takes the session itself, so it does not wait for the retries of armed mode.
        cancelArmings()
        return true
    }

    /// Gives the audio back for a turn that stopped before `beginTurn()`.
    func cancelTurn() {
        isTurnRunning = false
        switch armedState {
        case .starting, .armed, .paused:
            // The claim of the turn cancelled a start of armed mode, or the retries of a stopped engine. Or the
            // interruption ended while the turn waited for the audio, and that event comes only once.
            // While the interruption still runs, `arm()` does nothing.
            requestArming()
        case .off, .stopped:
            break
        }
        releaseAudioWhenUnused()
    }

    /// Makes the session ready for the turn. Throws when iOS refuses, or when the task is cancelled while it waits.
    ///
    /// With armed mode on, the session is there already. When a call or Siri still has it, the turn tries for about
    /// 5 seconds, also on demand: Siri starts the App Intent just before it gives the audio back (ADR 0039).
    func beginTurn() async throws {
        let change = inOrder { () -> Result<Void, any Error> in
            do {
                try await self.takeSession(startsEngine: false)
                if self.isOn {
                    self.setState(.armed)
                }
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        let result = await withTaskCancellationHandler {
            await change.value
        } onCancel: {
            change.cancel()
        }
        guard case let .failure(error) = result else {
            return
        }
        if isOn, !Task.isCancelled {
            setState(.stopped(.refused(String(describing: error))))
        }
        cancelTurn()
        throw error
    }

    /// Releases what the turn used, or keeps it for armed mode.
    ///
    /// - Parameter interrupted: True when an interruption stopped the turn. iOS has deactivated the session then.
    func endTurn(interrupted: Bool) async {
        await inOrder {
            self.isTurnRunning = false
            if self.isOn {
                self.keepAfterTurn()
            } else {
                // After an interruption there is no session left to release, also when the app did not see the event.
                if interrupted {
                    self.isSessionHeld = false
                }
                self.engine.stop()
                await self.deactivateWhenHeld()
                self.releaseAudioWhenUnused()
            }
        }.value
    }

    /// The end of a turn in armed mode. The first attempt runs here. The retries do not hold up the end of the turn.
    private func keepAfterTurn() {
        if isSessionHeld, isMicrophoneAllowed {
            do {
                try engine.keepRunning()
                setState(.armed)
                return
            } catch {
                requestArming()
                return
            }
        }
        engine.stop()
        // During an interruption this does nothing. Its end arms again.
        requestArming()
    }

    /// Looks for the glasses while a turn runs.
    private func followMicrophoneDuringTurn() {
        _ = inOrder {
            guard self.isTurnRunning, self.isSessionHeld else {
                return
            }
            // It throws only when a call has taken the session. Then the turn has stopped already.
            try? await self.holdSession()
        }
    }

    // MARK: The session

    /// Activates the session when it is not active, or when `again` is true. Otherwise it only looks for the glasses.
    /// The engine then follows the microphone (ADR 0042).
    private func holdSession(again: Bool = false) async throws {
        let lossesBefore = lossCount
        let route = if isSessionHeld, !again {
            await session.preferBluetoothInput()
        } else {
            try await session.activate(mode: .standard)
        }
        // An interruption can begin during the wait. Then iOS has the session again, whatever it answered.
        guard lossCount == lossesBefore else {
            throw SessionLostError()
        }
        isSessionHeld = true
        isInterrupted = false
        follow(route)
    }

    /// Stops the engine when iOS uses another microphone now: an engine keeps reading the one it was built for.
    /// The next step builds a new engine. The owner of the tap hears that the tap is gone, and starts a new one.
    private func follow(_ route: AudioRoute) {
        // Between two devices there is no microphone for a moment.
        guard let current = route.inputs.first?.id, current != microphoneID else {
            return
        }
        if microphoneID != nil {
            engine.stop()
        }
        microphoneID = current
    }

    /// Activates the session when it is not active, and starts the engine when asked to. After an engine that did not
    /// start, it activates the session again: iOS may have taken it away with no event (ADR 0040).
    /// Throws the last error after the last attempt, or `CancellationError` when the task is cancelled while it waits.
    private func takeSession(startsEngine: Bool) async throws {
        var attempt = 1
        var hasEngineFailed = false
        while true {
            do {
                try await holdSession(again: hasEngineFailed)
                if startsEngine {
                    try Task.checkCancellation()
                    // Stays true only when the next line throws. `isSessionHeld` stays as it is, so that the session
                    // is released when every attempt fails.
                    hasEngineFailed = true
                    try engine.keepRunning()
                }
                return
            } catch {
                guard attempt < Self.attempts, !Task.isCancelled else {
                    throw error
                }
            }
            attempt += 1
            try await clock.sleep(for: Self.retryDelay)
        }
    }

    /// Stops the engine and deactivates the session, when it is active.
    private func releaseSession() async {
        guard isSessionHeld else {
            return
        }
        // The engine stops before the session is released (ADR 0014).
        engine.stop()
        await deactivateWhenHeld()
    }

    private func deactivateWhenHeld() async {
        guard isSessionHeld else {
            return
        }
        isSessionHeld = false
        // When iOS refuses, the session stays active. The next turn activates it again and
        // releases it at its end, so nothing else needs to happen here.
        try? await session.deactivate()
    }

    /// Gives the audio back when no turn runs and armed mode does not need it.
    private func releaseAudioWhenUnused() {
        guard !isTurnRunning else {
            return
        }
        switch armedState {
        case .off, .stopped:
            ownership.release(.voice)
        case .starting, .armed, .paused:
            break
        }
    }

    /// Runs `work` after every change that was asked for before it.
    private func inOrder<Value: Sendable>(_ work: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let previous = lastChange
        let task = Task {
            await previous?.value
            return await work()
        }
        lastChange = Task {
            _ = await task.value
        }
        return task
    }
}
