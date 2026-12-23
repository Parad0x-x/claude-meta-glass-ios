@preconcurrency import AVFAudio
import CMGCore
import Foundation

/// Errors of `AudioEngineController`. The text appears on the Home screen.
enum AudioEngineError: Error, Equatable, CustomStringConvertible {
    case noInput
    case nothingRecorded
    case cueUnavailable
    case engineStopped
    case answerUnplayable
    /// This many parts of the recording could not be copied, so the recording has gaps.
    case recordingHasGaps(Int)
    /// The microphone input has a tap already, from the recording or from speech recognition.
    /// A second tap on the same bus would crash the app, so it is refused (ADR 0028).
    case inputInUse

    var description: String {
        switch self {
        case .noInput: "No microphone is available."
        case .nothingRecorded: "Nothing was recorded."
        case .cueUnavailable: "The cue sound could not be made."
        case .answerUnplayable: "The sound of the answer could not be played."
        case .engineStopped: "iOS stopped the audio engine twice, probably because the route changed."
        case let .recordingHasGaps(count): "\(count) parts of the recording could not be copied, so it has gaps."
        case .inputInUse: "The microphone is already in use by the audio check or by a voice turn. Wait until it has finished."
        }
    }
}

/// One `AVAudioEngine` for the cue sounds, the recording, the playback, the sound of the answer and the input of the
/// speech recogniser, so all of them use the same audio route. See "Audio session" in docs/PLAN.md
/// and ADR 0024.
///
/// The engine is built on first use, after the session is active, so it reads the input
/// format of the active route (8 or 16 kHz on Bluetooth HFP). No sample rate is fixed in code.
/// When iOS stops the engine because the route or its format changed, the next step builds a
/// new engine, and the step that was running is run once more (ADR 0017).
/// `stop()` removes the input tap and throws the engine away.
@MainActor
public final class AudioEngineController: AudioLoopback, CuePlaying, AnswerPlaying, EngineKeeping {
    private struct Graph {
        let engine: AVAudioEngine
        let cuePlayer: AVAudioPlayerNode
        let recordingPlayer: AVAudioPlayerNode
        let answerPlayer: AVAudioPlayerNode
        /// The format the recording player was connected with.
        let recordingFormat: AVAudioFormat
        let configurationObserver: any NSObjectProtocol
    }

    /// The cue sounds are made at this rate. The mixer converts them to the output rate.
    private static let cueSampleRate = 44_100.0

    private let cueBuffers: [Cue: AVAudioPCMBuffer]
    private var graph: Graph?
    private var recording: [AVAudioPCMBuffer] = []
    /// Who holds the tap on input bus 0 of `graph`. The recording and the recogniser must never both tap it.
    /// Internal, so tests can set the holder without audio hardware.
    var inputBusTap = InputBusTap()
    /// Called after iOS stopped the engine because the route or its format changed. `VoiceSession` then starts it
    /// again in armed mode (ADR 0035). It is not called after `stop()`.
    public var onEngineStopped: (@MainActor () -> Void)?
    public var onAnswerLost: (@MainActor () -> Void)?
    /// How many sounds of the answer play or wait. Internal, so tests can set it without audio hardware.
    var pendingAnswers = 0
    /// Goes up when the sounds of the answer stop, because the player then reports them as played too.
    private var answerGeneration = 0
    /// The `onLost` of the tap that runs now. Internal, so tests can set it without audio hardware.
    var onInputTapLost: (@MainActor () -> Void)?

    public init() {
        var buffers: [Cue: AVAudioPCMBuffer] = [:]
        for cue in Cue.allCases {
            buffers[cue] = CueTone.tone(for: cue).makeBuffer(sampleRate: Self.cueSampleRate)
        }
        cueBuffers = buffers
    }

    public func play(_ cue: Cue) async throws {
        guard let buffer = cueBuffers[cue] else {
            throw AudioEngineError.cueUnavailable
        }
        try await retryingOnceIfEngineStopped {
            let graph = try runningGraph()
            try await play([buffer], on: graph.cuePlayer, of: graph.engine)
        }
    }

    /// Records from the input for `duration`, with a tap on input bus 0.
    ///
    /// Throws `AudioEngineError.inputInUse` when another tap holds bus 0 already: the tap of speech
    /// recognition (`startInputTap(_:)`) or another recording. The two cannot run together, so the
    /// audio check and a voice turn exclude each other (ADR 0028). Nothing is changed in that case.
    /// Throws `AudioEngineError.noInput` when the input has no sample rate or no channels, for example while
    /// the route changes.
    public func record(for duration: Duration) async throws {
        try await retryingOnceIfEngineStopped {
            // Claim the bus first. Then a refused recording does not touch the engine or the other tap.
            try inputBusTap.claim(.recording)
            defer {
                inputBusTap.release(.recording)
            }
            let graph = try runningGraph()
            let store = RecordingStore()
            let input = graph.engine.inputNode
            // The route may have changed since the engine started. Then the input can have no format for a moment,
            // and a tap would crash the app. See `startInputTap(_:)`.
            try Self.checkInputFormat(input.outputFormat(forBus: 0))
            // Format nil: the tap uses the input's current format, which cannot mismatch the hardware.
            input.installTap(onBus: 0, bufferSize: 4_096, format: nil, block: Self.tapBlock(writingTo: store))
            do {
                try await Task.sleep(for: duration)
            } catch {
                input.removeTap(onBus: 0)
                throw error
            }
            // Remove the tap before reading, so no buffer arrives after the read.
            input.removeTap(onBus: 0)
            guard graph.engine.isRunning else {
                throw AudioEngineError.engineStopped
            }
            // A recording with gaps would make the hardware check look like a glasses problem.
            guard store.failedCopies == 0 else {
                throw AudioEngineError.recordingHasGaps(store.failedCopies)
            }
            recording = store.buffers()
        }
    }

    public func playRecording() async throws {
        guard let format = recording.first?.format else {
            throw AudioEngineError.nothingRecorded
        }
        try await retryingOnceIfEngineStopped {
            // A player node raises an Objective-C exception (a crash) for a buffer in another
            // format, so the recording player is connected with the recording's own format.
            let graph = try runningGraph(recordingFormat: format)
            try await play(recording, on: graph.recordingPlayer, of: graph.engine)
        }
    }

    /// The engine runs already during a turn, so the sound starts with the next audio cycle. The microphone tap and the
    /// engine stay as they are.
    public func playAnswer(_ pcm: Data, onPlayed: @escaping @MainActor () -> Void) throws {
        // First, because it takes a moment. A player that starts on an engine that has stopped in that time crashes the app.
        guard let buffer = AVAudioPCMBuffer(answer: pcm) else {
            throw AudioEngineError.answerUnplayable
        }
        if let graph, !graph.engine.isRunning {
            // The sounds before this one are lost with the engine, and they must play first.
            tearDownGraph()
            throw AudioEngineError.engineStopped
        }
        let graph = try runningGraph()
        pendingAnswers += 1
        let generation = answerGeneration
        // `@Sendable` keeps the handler off the main actor: iOS calls it on an audio thread.
        graph.answerPlayer.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
            // The main queue keeps the order of the sounds. A `Task` does not promise it.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.answerPlayed(generation: generation, onPlayed)
                }
            }
        }
        graph.answerPlayer.play()
    }

    private func answerPlayed(generation: Int, _ onPlayed: @MainActor () -> Void) {
        // An engine that iOS stopped did not play the sound to its end. `engineStopped()` reports the loss.
        guard generation == answerGeneration, let graph, graph.engine.isRunning else {
            return
        }
        pendingAnswers -= 1
        onPlayed()
    }

    public func stopAnswer() {
        answerGeneration += 1
        pendingAnswers = 0
        graph?.answerPlayer.stop()
    }

    public func dropStuckEngine() {
        // The speaker gives the sound up itself, so it is not reported as lost.
        stopAnswer()
        tearDownGraph()
        // `VoiceSession` starts the next engine, as after a route change.
        onEngineStopped?()
    }

    /// Starts the engine when it does not run, and leaves it running. The graph has the microphone input, so iOS
    /// counts it as recording and keeps the app awake in the background. Nobody reads the input without a tap (ADR 0035).
    public func keepRunning() throws {
        _ = try runningGraph()
    }

    public func stop() {
        recording = []
        tearDownGraph()
    }

    /// Sends every buffer of the current input to `consumer`, until `stopInputTap()` or `stop()`.
    ///
    /// Builds the running graph first when there is none, so the tap reads the format of the active route.
    /// iOS calls `consumer` on an audio thread. A tap of this method that runs already is replaced.
    ///
    /// `onLost` is called when the engine goes away with the tap still on it, for example because the microphone
    /// changed: a new engine has no tap. It is not called for `stopInputTap()`. Start a new tap later, not inside this call.
    ///
    /// Throws `AudioEngineError.inputInUse` when the recording (`record(for:)`) holds bus 0: the two cannot
    /// run together, so the audio check and a voice turn exclude each other (ADR 0028).
    /// The engine and the recording's tap stay as they were in that case.
    /// Throws `AudioEngineError.noInput` when the input has no sample rate or no channels, for example while
    /// the route changes. Then no tap is installed, and the bus is free.
    public func startInputTap(
        _ consumer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onLost: @escaping @MainActor () -> Void
    ) throws {
        // Check first, so a refused tap does not rebuild the engine under the recording.
        try inputBusTap.checkAvailable(to: .recognition)
        let graph = try runningGraph()
        // A second tap on the same bus raises an Objective-C exception (a crash), so the old one goes first.
        stopInputTap()
        // The engine may run from an earlier step, and the route may have changed since. While the route changes,
        // the input can have no sample rate or no channels, and a tap with that format raises an Objective-C
        // exception too. So the format is checked here, before the bus is claimed.
        try Self.checkInputFormat(graph.engine.inputNode.outputFormat(forBus: 0))
        try inputBusTap.claim(.recognition)
        // Format nil: the tap uses the input's current format, which cannot mismatch the hardware.
        // 1 024 frames, as in Apple's speech sample: smaller buffers reach the recogniser sooner. iOS may use another size.
        graph.engine.inputNode.installTap(onBus: 0, bufferSize: 1_024, format: nil, block: Self.tapBlock(sendingTo: consumer))
        onInputTapLost = onLost
    }

    /// Removes the tap of `startInputTap(_:)`. Does nothing when that tap is not installed.
    /// It never removes the tap of a running recording.
    public func stopInputTap() {
        guard inputBusTap.owner == .recognition else {
            return
        }
        graph?.engine.inputNode.removeTap(onBus: 0)
        inputBusTap.release(.recognition)
        onInputTapLost = nil
    }

    /// A running graph. Builds a new one when there is none, when iOS stopped the engine,
    /// or when the recording player needs another format.
    private func runningGraph(recordingFormat: AVAudioFormat? = nil) throws -> Graph {
        if let graph, graph.engine.isRunning, recordingFormat == nil || graph.recordingFormat == recordingFormat {
            return graph
        }
        tearDownGraph()
        let graph = try buildGraph(recordingFormat: recordingFormat)
        self.graph = graph
        return graph
    }

    private func tearDownGraph() {
        if inputBusTap.owner == .recognition {
            let onLost = onInputTapLost
            stopInputTap()
            onLost?()
        }
        if pendingAnswers > 0 {
            stopAnswer()
            onAnswerLost?()
        }
        guard let graph else {
            return
        }
        NotificationCenter.default.removeObserver(graph.configurationObserver)
        graph.cuePlayer.stop()
        graph.recordingPlayer.stop()
        graph.answerPlayer.stop()
        graph.engine.stop()
        self.graph = nil
    }

    /// Builds and starts a graph. Without a recording format, the recording player uses the
    /// input format of the route, which is the format the next recording will have.
    private func buildGraph(recordingFormat: AVAudioFormat?) throws -> Graph {
        let engine = AVAudioEngine()
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        try Self.checkInputFormat(inputFormat)
        guard let cueFormat = cueBuffers[.start]?.format else {
            throw AudioEngineError.cueUnavailable
        }
        guard let answerFormat = AVAudioPCMBuffer.answerFormat else {
            throw AudioEngineError.answerUnplayable
        }
        let playerFormat = recordingFormat ?? inputFormat
        let cuePlayer = AVAudioPlayerNode()
        let recordingPlayer = AVAudioPlayerNode()
        let answerPlayer = AVAudioPlayerNode()
        engine.attach(cuePlayer)
        engine.attach(recordingPlayer)
        engine.attach(answerPlayer)
        engine.connect(cuePlayer, to: engine.mainMixerNode, format: cueFormat)
        // The mixer converts the recording's sample rate to the output rate.
        engine.connect(recordingPlayer, to: engine.mainMixerNode, format: playerFormat)
        engine.connect(answerPlayer, to: engine.mainMixerNode, format: answerFormat)

        // On a route or format change iOS stops the engine. Stopping the players then ends
        // any wait in `play(_:on:of:)`, which reports the stop so the step can run again.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { @Sendable [weak self] _ in
            cuePlayer.stop()
            recordingPlayer.stop()
            // iOS calls this on its own thread. An engine that runs again by then needs nothing more.
            Task { @MainActor in
                self?.engineStopped()
            }
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            throw error
        }
        return Graph(
            engine: engine,
            cuePlayer: cuePlayer,
            recordingPlayer: recordingPlayer,
            answerPlayer: answerPlayer,
            recordingFormat: playerFormat,
            configurationObserver: observer
        )
    }

    /// iOS stopped an engine. The owner of the tap must hear it now: during a question no other step comes that would
    /// notice, and the recogniser would wait for sound that never arrives (ADR 0042).
    private func engineStopped() {
        if let graph, !graph.engine.isRunning {
            tearDownGraph()
        }
        onEngineStopped?()
    }

    /// Throws `AudioEngineError.noInput` when the input format has no sample rate or no channels.
    /// That is the format of a missing input, and of an input while the route changes. A tap or a
    /// connection with it raises an Objective-C exception, which Swift cannot catch.
    nonisolated static func checkInputFormat(_ format: AVAudioFormat) throws {
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioEngineError.noInput
        }
    }

    /// Plays the buffers one after the other and returns when the last one has played.
    /// Cancelling the task stops the player at once.
    private func play(_ buffers: [AVAudioPCMBuffer], on player: AVAudioPlayerNode, of engine: AVAudioEngine) async throws {
        guard let last = buffers.last else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // A task cancelled before this point already ran `onCancel` on an idle player,
                // so it must not start playing now. A player started on a stopped engine raises
                // an Objective-C exception, which Swift cannot catch, so check the engine last.
                // iOS can still stop the engine between this check and `play()`; the window is
                // a few instructions on the main actor.
                guard !Task.isCancelled, engine.isRunning else {
                    continuation.resume()
                    return
                }
                for buffer in buffers.dropLast() {
                    player.scheduleBuffer(buffer, completionHandler: nil)
                }
                // `@Sendable` keeps the handler off the main actor: iOS calls it on an audio thread.
                player.scheduleBuffer(last, completionCallbackType: .dataPlayedBack) { @Sendable _ in
                    continuation.resume()
                }
                player.play()
            }
        } onCancel: {
            player.stop()
        }
        try Task.checkCancellation()
        guard engine.isRunning else {
            throw AudioEngineError.engineStopped
        }
    }

    /// Made outside the main actor on purpose. iOS calls the tap block on an audio thread.
    /// A block made inside a main-actor method would be main-actor isolated, and Swift 6
    /// would stop the app when the audio thread calls it.
    private nonisolated static func tapBlock(writingTo store: RecordingStore) -> AVAudioNodeTapBlock {
        { buffer, _ in
            store.add(copyOf: buffer)
        }
    }

    /// Made outside the main actor on purpose, for the same reason as `tapBlock(writingTo:)`.
    private nonisolated static func tapBlock(sendingTo consumer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AVAudioNodeTapBlock {
        { buffer, _ in
            consumer(buffer)
        }
    }
}

/// The buffers that the input tap delivers on an audio thread.
///
/// `@unchecked Sendable`: the tap thread and the main actor both use the list,
/// and every access goes through the lock.
final class RecordingStore: @unchecked Sendable {
    private let lock = NSLock()
    private var collected: [AVAudioPCMBuffer] = []
    private var failures = 0

    /// Keeps a copy of the buffer. An empty buffer is skipped: it carries no sound.
    /// A buffer that cannot be copied is counted, because it leaves a gap.
    func add(copyOf buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else {
            return
        }
        guard let copy = buffer.deepCopy() else {
            recordFailedCopy()
            return
        }
        lock.withLock {
            collected.append(copy)
        }
    }

    func recordFailedCopy() {
        lock.withLock {
            failures += 1
        }
    }

    /// How many buffers could not be copied.
    var failedCopies: Int {
        lock.withLock {
            failures
        }
    }

    func buffers() -> [AVAudioPCMBuffer] {
        lock.withLock {
            collected
        }
    }
}
