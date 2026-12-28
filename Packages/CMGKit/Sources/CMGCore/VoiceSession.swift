import Foundation
import Observation

/// What armed mode does now. See "Audio session" in docs/PLAN.md and ADR 0035.
public enum ArmedState: Sendable, Equatable {
    /// The switch is off. The session is active only while a turn runs.
    case off
    /// The app asks iOS for the session, or a turn runs and armed mode follows at its end.
    case starting
    /// The session is active and the engine runs on the glasses microphone, so a trigger works while the phone is locked.
    /// The wake phrase listener runs only in this state, so it never hears the microphone of the phone (ADR 0044).
    case armed
    /// A call, Siri or another app has the audio. Armed mode comes back when it ends (ADR 0043).
    case paused
    /// The switch is on, but the app does not have the audio. Opening the app tries again.
    case stopped(ArmedStop)
}

/// Why armed mode stopped.
public enum ArmedStop: Sendable, Equatable {
    /// The user did not allow the microphone.
    case microphoneDenied
    /// The audio check uses the audio (ADR 0033).
    case audioInUse
    /// The glasses are not connected. Armed mode starts by itself when they come back (ADR 0044).
    /// `VoiceSession.otherHeadset` tells if another headset is there.
    case noGlasses
    /// iOS refused the session or the engine. The text is the system error.
    case refused(String)
}

/// The glasses are not connected, so there is nothing to wait for with the session active.
private struct NoGlassesError: Error {}

/// iOS lists the glasses but still uses another microphone.
private struct OtherMicrophoneError: Error, CustomStringConvertible {
    let description = "iOS did not switch to the microphone of the glasses."
}

/// iOS took the session away while the app waited for it.
private struct SessionLostError: Error, CustomStringConvertible {
    let description = "Another app or a call took the audio."
}

/// Owns the life of the audio session for voice. `TurnCoordinator` asks it to begin and to end a turn, and
/// does not call the audio session itself (ADR 0034). See "Audio session" in docs/PLAN.md.
///
/// Music of other apps plays on while the user asks, and pauses for the answer (ADR 0043).
///
/// - On demand: the session is active only while a turn runs, so music keeps its normal quality between turns.
/// - Armed: the session stays active and the engine keeps running between turns. iOS then keeps the app awake
///   in the background, and a turn can start while the phone is locked (ADR 0035). Only with the glasses: without them
///   the session is released, and armed mode waits until they come back (ADR 0044).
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
    /// The name of the Bluetooth headset that was there when armed mode last looked for the glasses and did not find them.
    /// Nil when there was none (ADR 0050).
    public private(set) var otherHeadset: String?
    /// Called after every change of `armedState`.
    @ObservationIgnored public var onArmedState: (@MainActor (ArmedState) -> Void)?
    /// Called when the user turns armed mode on or off. It follows the switch, not the state: a call does not call it.
    @ObservationIgnored public var onArmedSwitch: (@MainActor (Bool) -> Void)?
    /// Names one wearing of the glasses for the gateway: a new random value each time they come or go (ADR 0063), and each time
    /// they are taken off (ADR 0065).
    @ObservationIgnored private(set) var wearing = UUID().uuidString
    /// If somebody wears the glasses, as far as they have told. Nil until they do.
    @ObservationIgnored private var areGlassesWorn: Bool?

    @ObservationIgnored private let session: any AudioSessionManaging
    @ObservationIgnored private let engine: any EngineKeeping
    @ObservationIgnored private let microphone: any MicrophonePermission
    @ObservationIgnored private let ownership: AudioOwnership
    @ObservationIgnored private let clock: any TurnClock
    @ObservationIgnored private let glasses: @MainActor () -> GlassesRule
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The switch for armed mode.
    @ObservationIgnored private var isOn = false
    /// True from `claimForTurn()` until the turn has ended. The turn then has the session, and armed mode waits.
    @ObservationIgnored private var isTurnRunning = false
    /// True while our session is active, as far as the app knows.
    @ObservationIgnored private var isSessionHeld = false
    /// What the held session does to the audio of other apps. Nil after iOS refused a change: nobody knows what it kept.
    @ObservationIgnored private var sharing: AudioSharing?
    /// True from the start of an interruption until its end, or until iOS gives the session back.
    @ObservationIgnored private var isInterrupted = false
    /// How often iOS has taken the session away. A step that waits for iOS compares it before and after the wait.
    @ObservationIgnored private var lossCount = 0
    /// The ID of the microphone that the engine was built for.
    @ObservationIgnored private var microphoneID: String?
    /// The last route that iOS told.
    @ObservationIgnored private var route = AudioRoute.none
    /// If the glasses are connected, as far as the app knows. They can be connected while iOS uses another microphone.
    @ObservationIgnored private var areGlassesConnected = false {
        didSet {
            if areGlassesConnected != oldValue {
                wearing = UUID().uuidString
            }
        }
    }
    /// How often the route or the list of microphones has changed. An answer of iOS from before a change is old.
    @ObservationIgnored private var routeChangeCount = 0
    /// True after the engine stopped in the middle of its work, until a turn has started it again.
    @ObservationIgnored private var isEngineMissing = false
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
    ///   - glasses: Tells which headset is the glasses. It is read for every look, because the user can change it.
    ///   - now: The time for `armedSince`.
    public init(
        session: any AudioSessionManaging,
        engine: any EngineKeeping,
        microphone: any MicrophonePermission,
        ownership: AudioOwnership,
        clock: any TurnClock,
        glasses: @escaping @MainActor () -> GlassesRule = { GlassesRule() },
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.session = session
        self.engine = engine
        self.microphone = microphone
        self.ownership = ownership
        self.clock = clock
        self.glasses = glasses
        self.now = now
        engine.onEngineStopped = { [weak self] in
            self?.engineStopped()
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
    /// Music goes on, because armed mode mixes with it (ADR 0043). During a call iOS refuses, and the end of the call arms again.
    public func rearmIfNeeded() async {
        switch armedState {
        case .paused, .stopped:
            break
        case .off, .starting, .armed:
            return
        }
        isInterrupted = false
        await requestArming().value
    }

    /// Turns armed mode on for an intent that may record without the screen, and returns what came of it (ADR 0061).
    ///
    /// iOS can run that intent the moment the glasses connect, and lists their microphone only a little later. Afterwards iOS may
    /// suspend the app, and then nothing looks again. So this looks once a second, `looks` times. With the attempts before and after
    /// that it stays under 20 seconds: iOS does not let an intent run for long.
    public func armWithoutScreen(looks: Int = 8) async -> ArmedState {
        // An attempt from before the intent may still run, and iOS may have refused it for that reason.
        await lastChange?.value
        if !isOn {
            await setArmed(true)
        } else if case .stopped = armedState, isTurnRunning {
            // The turn has the audio, for example with the microphone of the phone. Armed mode follows at its end.
            setState(.starting)
        } else if armedState != .paused {
            // During a call iOS refuses, and the end of the call arms again.
            await rearmIfNeeded()
        }
        for _ in 1..<looks {
            // The user can turn armed mode off meanwhile.
            guard armedState == .stopped(.noGlasses) || armedState == .paused else {
                break
            }
            do {
                try await clock.sleep(for: .seconds(1))
            } catch {
                break
            }
            if armedState == .stopped(.noGlasses) {
                await rearmIfNeeded()
            }
        }
        return armedState
    }

    /// Looks for the glasses again. Call it when the user chose other glasses in Settings.
    public func followGlassesChoice() {
        // As after a route change: the headset in use may not count any more.
        noteMicrophone(of: route)
        if !isTurnRunning {
            requestArming()
        }
    }

    /// The Bluetooth headsets with a microphone that are there now, for the list in Settings.
    public func connectedHeadsets() async -> [AudioPort] {
        await session.bluetoothInputs()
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
            // `shouldResume` is only a hint, and the app has no better moment to try (ADR 0043).
            isInterrupted = false
            guard isOn, !isTurnRunning else {
                // The end of the turn arms again.
                return
            }
            isSessionHeld = false
            requestArming()
        case .routeChanged, .inputsChanged:
            routeChangeCount += 1
            // The glasses may be back, or gone. iOS may not return to them by itself (ADR 0042).
            if isTurnRunning {
                followMicrophoneDuringTurn()
            } else if case .stopped(.refused) = armedState, case .routeChanged(_, reason: .newDeviceAvailable) = event {
                // Only a device that connects is worth another try. The app's own attempts change the route too, and
                // following those would try for ever.
                requestArming()
            } else if armings.isEmpty {
                // One that waits or runs sees the change itself. Its own attempts change the route too, and each change
                // would add another round of attempts.
                keepArmed()
            }
            if case let .routeChanged(route, reason) = event {
                noteMicrophone(of: route)
                // Only this reason says that a device is gone. After every other change the glasses are only not in use, for example
                // because another headset came, and the same person still wears them.
                if reason == .oldDeviceUnavailable, !isOnGlasses {
                    areGlassesConnected = false
                }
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

    /// Takes what the glasses say about being worn, or nil when they do not know. It can come late or never, so it changes nothing
    /// but `wearing`: the turn and armed mode go on (ADR 0065).
    func glassesReported(isWorn: Bool?) {
        guard let isWorn, isWorn != areGlassesWorn else {
            return
        }
        areGlassesWorn = isWorn
        if !isWorn {
            wearing = UUID().uuidString
        }
    }

    /// iOS stopped the engine, for example because the sharing or the route changed.
    private func engineStopped() {
        isEngineMissing = true
        if isTurnRunning {
            keepEngineDuringTurn()
        } else {
            keepArmed()
        }
    }

    /// Looks for the glasses, and starts the engine again when it does not run, when armed mode has the audio or waits
    /// for the glasses.
    private func keepArmed() {
        guard armedState == .armed || armedState == .stopped(.noGlasses), !isTurnRunning else {
            return
        }
        requestArming()
    }

    @discardableResult
    private func requestArming() -> Task<Void, Never> {
        lastArmingID += 1
        let id = lastArmingID
        let task = inOrder {
            let changesBefore = self.routeChangeCount
            await self.arm()
            self.armings[id] = nil
            // The glasses came or went while iOS answered, and that event comes only once.
            if self.routeChangeCount != changesBefore {
                self.keepArmed()
            }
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
        // While it waits for the glasses, every look for them keeps the state.
        if armedState != .armed, armedState != .stopped(.noGlasses) {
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
            await stopArmed(because: error is NoGlassesError ? .noGlasses : .refused(String(describing: error)))
        }
    }

    /// Gives up until the glasses come back or the app is opened again. The session is released, so the microphone is
    /// off and other apps get their quality back.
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
            onArmedState?(state)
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
        case .starting, .armed, .paused, .stopped(.noGlasses):
            // The claim of the turn cancelled a start of armed mode, or the retries of a stopped engine. Or the
            // interruption ended, or the glasses came, while the turn waited for the audio: that event comes only once.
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
                    // A turn may use the phone or another headset. Armed mode then follows at its end, when the glasses are there.
                    self.setState(self.isOnGlasses ? .armed : .starting)
                }
                return .success(())
            } catch {
                // A session that armed mode still holds must not stay active when armed mode stops below.
                if !Task.isCancelled {
                    await self.releaseSession()
                }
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
        // A turn that fails while armed mode waits for the glasses does not end the wait.
        if isOn, !Task.isCancelled, armedState != .stopped(.noGlasses) {
            setState(.stopped(.refused(String(describing: error))))
        }
        cancelTurn()
        throw error
    }

    /// Pauses the audio of other apps before the answer is spoken. It stays paused for the follow-up questions, until the
    /// turn ends (ADR 0043). Does nothing when no other app plays.
    ///
    /// iOS can refuse, because in the background only the "Now Playing" app may pause others. The answer then plays over the music.
    func beginAnswer() async {
        await inOrder {
            // A call can begin during each wait. It has stopped the turn, so there is nothing to do.
            guard await self.session.isOtherAudioPlaying(), self.isSessionHeld, self.sharing != .exclusive else {
                return
            }
            do {
                try await self.holdSession(.exclusive)
            } catch {
                if self.isSessionHeld {
                    try? await self.holdSession(.mixed)
                }
            }
            self.keepEngineDuringTurn()
        }.value
    }

    /// Releases what the turn used, or keeps it for armed mode.
    ///
    /// - Parameter interrupted: True when an interruption stopped the turn. iOS has deactivated the session then.
    func endTurn(interrupted: Bool) async {
        await inOrder {
            self.isTurnRunning = false
            if self.isOn {
                await self.keepAfterTurn()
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

    /// The end of a turn in armed mode.
    ///
    /// The session is released only when it may have paused other apps, because only that lets them play on. Without music
    /// it stays active and the engine keeps running: iOS may refuse a new recording while the phone is locked (ADR 0043).
    private func keepAfterTurn() async {
        if !isSessionHeld || sharing != .mixed {
            if armedState == .armed {
                // The wake phrase listener waits for `.armed`, so it does not start an engine without a session.
                setState(.starting)
            }
            engine.stop()
            await deactivateWhenHeld()
        }
        // The end of the turn does not wait for it. During an interruption it does nothing, and its end arms again.
        requestArming()
    }

    /// Starts the engine again in the middle of a turn. While the gateway thinks nothing plays, and in the background iOS
    /// suspends an app without a running engine: the answer would never come.
    private func keepEngineDuringTurn() {
        guard isSessionHeld, isEngineMissing else {
            return
        }
        do {
            try engine.keepRunning()
            isEngineMissing = false
        } catch {
            // The input may have no format while the route changes. The next route change, cue or question tries again.
        }
    }

    /// Looks for the glasses while a turn runs.
    private func followMicrophoneDuringTurn() {
        _ = inOrder {
            guard self.isTurnRunning, self.isSessionHeld else {
                return
            }
            // It throws when a call has taken the session. Then the turn has stopped already.
            try? await self.holdSession(self.sharing ?? .mixed)
            self.keepEngineDuringTurn()
            // The glasses are back, so the wake phrase can interrupt the answer again (ADR 0049).
            if self.isOn, self.isOnGlasses, self.isSessionHeld, self.armedState == .starting {
                self.setState(.armed)
            }
        }
    }

    // MARK: The session

    /// Activates the session, or changes its sharing. When it is active like that already, and `again` is false, it only
    /// looks for the glasses. The engine then follows the microphone (ADR 0042).
    private func holdSession(_ newSharing: AudioSharing, again: Bool = false) async throws {
        let lossesBefore = lossCount
        var changesBefore = routeChangeCount
        var route: AudioRoute
        if isSessionHeld, sharing == newSharing, !again {
            route = await session.preferBluetoothInput()
        } else {
            sharing = nil
            route = try await session.activate(mode: .standard, sharing: newSharing)
        }
        // The route changed while iOS answered, so the answer is old: it may name glasses that are gone.
        while routeChangeCount != changesBefore {
            changesBefore = routeChangeCount
            route = await session.preferBluetoothInput()
        }
        // An interruption can begin during the wait. Then iOS has the session again, whatever it answered.
        guard lossCount == lossesBefore else {
            throw SessionLostError()
        }
        isSessionHeld = true
        isInterrupted = false
        sharing = newSharing
        follow(route)
    }

    /// Stops the engine when iOS uses another microphone now: an engine keeps reading the one it was built for.
    /// The next step builds a new engine. The owner of the tap hears that the tap is gone, and starts a new one.
    private func follow(_ route: AudioRoute) {
        noteMicrophone(of: route)
        // Between two devices there is no microphone for a moment.
        guard let current = route.inputs.first?.id, current != microphoneID else {
            return
        }
        if microphoneID != nil {
            engine.stop()
            isEngineMissing = true
        }
        microphoneID = current
    }

    /// Without the glasses armed mode is not armed any more, also while a turn runs. The wake phrase listener then stops at
    /// once, before the app has looked for the glasses again (ADR 0044).
    private func noteMicrophone(of route: AudioRoute) {
        self.route = route
        if isOnGlasses {
            areGlassesConnected = true
        } else if armedState == .armed {
            setState(.starting)
        }
    }

    /// True when iOS uses the microphone of the glasses. Glasses that iOS only lists do not count (ADR 0050).
    private var isOnGlasses: Bool {
        route.usesGlasses(glasses())
    }

    /// Looks for the glasses, and notes which other headset is there without them.
    private func areGlassesThere() async -> Bool {
        let headsets = await session.bluetoothInputs()
        let areThere = headsets.contains(where: glasses().matches)
        areGlassesConnected = areThere
        otherHeadset = areThere ? nil : headsets.first?.name
        return areThere
    }

    /// Activates the session when it is not active, and starts the engine when asked to. After an engine that did not
    /// start, it activates the session again: iOS may have taken it away with no event (ADR 0043). It does the same while
    /// another headset keeps the route, because only an activation asks again for glasses that iOS was asked for before (ADR 0050).
    /// The engine starts only on the glasses microphone, and nothing is tried while they are away (ADR 0044).
    /// Throws the last error after the last attempt, or `CancellationError` when the task is cancelled while it waits.
    private func takeSession(startsEngine: Bool) async throws {
        var attempt = 1
        var activatesAgain = false
        while true {
            do {
                if startsEngine, await !areGlassesThere() {
                    throw NoGlassesError()
                }
                try await holdSession(.mixed, again: activatesAgain)
                if startsEngine {
                    try Task.checkCancellation()
                    guard isOnGlasses else {
                        // Not at every attempt: iOS needs a moment to change the route after each request.
                        activatesAgain = route.hasBluetoothHFPInput && attempt.isMultiple(of: 3)
                        throw OtherMicrophoneError()
                    }
                    // Counts only when the next line throws. `isSessionHeld` stays as it is, so that the session
                    // is released when every attempt fails.
                    activatesAgain = true
                    try engine.keepRunning()
                }
                return
            } catch {
                guard attempt < Self.attempts, !Task.isCancelled, !(error is NoGlassesError) else {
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
