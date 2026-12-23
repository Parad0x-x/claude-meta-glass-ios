import CMGCore
import Testing

/// One ordered list of calls, shared by all audio fakes, so a test can check the order of steps.
@MainActor
final class CallLog {
    private(set) var entries: [String] = []

    func append(_ entry: String) {
        entries.append(entry)
    }
}

struct FakeAudioError: Error, Equatable {
    let message: String
}

/// Holds a fake call until the test opens it, like a slow system call.
/// It lets a test act while the code under test waits.
@MainActor
final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var isWaiting = false

    func wait() async {
        isWaiting = true
        await withCheckedContinuation { continuation = $0 }
        isWaiting = false
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
final class FakeAudioSession: AudioSessionManaging {
    nonisolated let events: AsyncStream<AudioSessionEvent>
    private let continuation: AsyncStream<AudioSessionEvent>.Continuation
    private let log: CallLog

    var routeAfterActivation: AudioRoute
    var routeNow: AudioRoute = .none
    /// What iOS answers when the app asks for the glasses. Nil: the route did not change since the activation.
    var routeAfterPreferring: AudioRoute?
    /// If iOS lists the glasses as a microphone. Nil: only when the route uses them.
    var listsGlasses: Bool?
    /// When set, `isBluetoothInputAvailable()` waits at this gate, after it has read the answer.
    var availabilityGate: Gate?
    /// How often the app asked for the glasses.
    private(set) var preferCount = 0
    /// When set, `preferBluetoothInput()` waits at this gate.
    var preferGate: Gate?
    var activationError: FakeAudioError?
    /// The error of an `exclusive` activation only: iOS does not let the app pause others.
    var exclusiveError: FakeAudioError?
    /// When set, `activate(mode:sharing:)` waits at this gate after logging the call.
    var activationGate: Gate?
    /// When set, `deactivate()` waits at this gate after logging the call.
    var deactivationGate: Gate?
    var deactivationError: FakeAudioError?
    /// True while another app plays music.
    var otherAudioPlays = false
    /// When set, `isOtherAudioPlaying()` waits at this gate.
    var otherAudioGate: Gate?

    init(log: CallLog, routeAfterActivation: AudioRoute) {
        (events, continuation) = AsyncStream.makeStream(of: AudioSessionEvent.self)
        self.log = log
        self.routeAfterActivation = routeAfterActivation
    }

    func send(_ event: AudioSessionEvent) {
        continuation.yield(event)
    }

    /// Ends the events stream. The reader of `events` stops after it has read every event sent before,
    /// so a test that waits for the reader knows that every event was handled.
    func finishEvents() {
        continuation.finish()
    }

    func currentRoute() async -> AudioRoute {
        routeNow
    }

    func isOtherAudioPlaying() async -> Bool {
        if let otherAudioGate {
            await otherAudioGate.wait()
        }
        return otherAudioPlays
    }

    func activate(mode: AudioSessionMode, sharing: AudioSharing) async throws -> AudioRoute {
        log.append("activate(\(mode.rawValue), \(sharing.rawValue))")
        // Read before the gate, as iOS does: the route can change before the caller gets the answer.
        let route = routeAfterActivation
        if let activationGate {
            await activationGate.wait()
        }
        if let error = activationError ?? (sharing == .exclusive ? exclusiveError : nil) {
            throw error
        }
        return route
    }

    /// Not in the log, as `preferBluetoothInput()`.
    func isBluetoothInputAvailable() async -> Bool {
        let isAvailable = listsGlasses ?? (routeAfterPreferring ?? routeAfterActivation).hasBluetoothHFPInput
        if let availabilityGate {
            await availabilityGate.wait()
        }
        return isAvailable
    }

    /// Not in the log: the app may look for the glasses as often as it likes.
    func preferBluetoothInput() async -> AudioRoute {
        preferCount += 1
        let route = routeAfterPreferring ?? routeAfterActivation
        if let preferGate {
            await preferGate.wait()
        }
        return route
    }

    func deactivate() async throws {
        log.append("deactivate")
        if let deactivationGate {
            await deactivationGate.wait()
        }
        if let deactivationError {
            throw deactivationError
        }
    }
}

@MainActor
final class FakeLoopback: AudioLoopback {
    private let log: CallLog
    /// When true, `record(for:)` waits until its task is cancelled, like a long recording.
    var recordWaitsUntilCancelled = false
    var recordError: FakeAudioError?
    /// Called when `record(for:)` starts, so a test can look at the state at that moment.
    var onRecord: (() -> Void)?

    init(log: CallLog) {
        self.log = log
    }

    func record(for duration: Duration) async throws {
        log.append("record(\(duration))")
        onRecord?()
        if let recordError {
            throw recordError
        }
        if recordWaitsUntilCancelled {
            try await Task.sleep(for: .seconds(3600))
        }
    }

    func playRecording() async throws {
        log.append("play")
    }

    func stop() {
        log.append("stop")
    }
}

@MainActor
final class FakeCues: CuePlaying {
    private let log: CallLog
    /// Called when a cue starts, so a test can look at the state at that moment.
    var onPlay: ((Cue) -> Void)?

    init(log: CallLog) {
        self.log = log
    }

    func play(_ cue: Cue) async throws {
        log.append("cue(\(cue.rawValue))")
        onPlay?(cue)
    }
}

/// The audio engine, as `VoiceSession` sees it.
@MainActor
final class FakeEngine: EngineKeeping {
    private let log: CallLog
    var onEngineStopped: (@MainActor () -> Void)?
    /// The errors of the next calls of `keepRunning()`, one per call. With none left, the calls succeed.
    var keepRunningErrors: [FakeAudioError] = []

    init(log: CallLog) {
        self.log = log
    }

    func keepRunning() throws {
        log.append("engine.keepRunning")
        guard keepRunningErrors.isEmpty else {
            throw keepRunningErrors.removeFirst()
        }
    }

    func stop() {
        log.append("engine.stop")
    }

    /// iOS stops the engine, for example because the route changed.
    func simulateStop() {
        onEngineStopped?()
    }
}

/// Makes the voice session of a test: on demand, with the fakes of the test.
@MainActor
func makeVoiceSession(
    log: CallLog,
    session: FakeAudioSession,
    ownership: AudioOwnership = AudioOwnership(),
    microphone: FakeMicrophonePermission? = nil,
    clock: TestClock = TestClock()
) -> VoiceSession {
    VoiceSession(
        session: session,
        engine: FakeEngine(log: log),
        microphone: microphone ?? FakeMicrophonePermission(log: log),
        ownership: ownership,
        clock: clock
    )
}

@MainActor
final class FakeMicrophonePermission: MicrophonePermission {
    private let log: CallLog
    var granted = true

    init(log: CallLog) {
        self.log = log
    }

    func request() async -> Bool {
        log.append("permission")
        return granted
    }
}

/// Waits until `condition` is true. Other main-actor tasks run between the checks.
/// Records a test issue when the condition stays false, instead of waiting forever.
@MainActor
func waitUntil(
    _ condition: () -> Bool,
    sourceLocation: SourceLocation = #_sourceLocation
) async {
    for _ in 0..<10_000 {
        if condition() {
            return
        }
        await Task.yield()
    }
    Issue.record("The condition did not become true.", sourceLocation: sourceLocation)
}
