import AVFAudio
import CMGAudio
import CMGCore
import Foundation
import Speech

/// Listens for "Hey Aternis" while armed mode is on, and sends `.wakePhrase` when it hears it.
///
/// It feeds the input tap of the shared engine to Apple's speech recogniser, on the phone when the language allows it.
/// When it hears the phrase it stops first, so the tap is free for the turn's own `SystemTranscriber`.
/// The app starts it again when the turn has ended. A recognition is restarted every `segment`, and after it ends,
/// so the text stays short and no time limit of the recogniser is reached.
@MainActor
public final class WakePhraseListener: TriggerSource {
    public let events: AsyncStream<TriggerKind>
    private let continuation: AsyncStream<TriggerKind>.Continuation
    private let engine: AudioEngineController
    private let locale: @MainActor () -> String
    private let segment: Duration
    private var isWanted = false
    /// Kept while the recognition runs, as in Apple's sample.
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var restart: Task<Void, Never>?
    /// Counts the recognitions, so a late result of an ended one is ignored.
    private var generation = 0
    private var startedAt = ContinuousClock.now

    public init(engine: AudioEngineController, locale: @escaping @MainActor () -> String, segment: Duration = .seconds(50)) {
        (events, continuation) = AsyncStream.makeStream()
        self.engine = engine
        self.locale = locale
        self.segment = segment
        // A route change rebuilds the engine without the tap, and armed mode stays on, so nobody else starts the listener again.
        engine.onInputTapLost = { [weak self] in
            self?.listenAgainAfterLostTap()
        }
    }

    public func start() {
        guard !isWanted else {
            return
        }
        isWanted = true
        listen()
    }

    public func stop() {
        guard isWanted else {
            return
        }
        isWanted = false
        endRecognition()
    }

    private func listen() {
        endRecognition()
        guard isWanted else {
            return
        }
        // The first turn asks for the permission; until then there is nothing to listen with.
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale())), recognizer.isAvailable
        else {
            scheduleListen(after: .seconds(5))
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.contextualStrings = ["Aternis", "Hey Aternis"]
        generation += 1
        let current = generation
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler { [weak self] heard, ended in
            Task { @MainActor in
                self?.handle(heard: heard, ended: ended, generation: current)
            }
        })
        do {
            try engine.startInputTap(Self.appending(to: WakeRequestBox(request: request)))
        } catch {
            // The engine is between routes, or the audio check records. Try again soon.
            // The cancelled task still reports an error; the new generation ignores it, so it cannot shorten the wait.
            generation += 1
            task.cancel()
            scheduleListen(after: .seconds(2))
            return
        }
        self.recognizer = recognizer
        self.request = request
        self.task = task
        startedAt = .now
        scheduleListen(after: segment)
    }

    private func handle(heard: Bool, ended: Bool, generation: Int) {
        guard isWanted, generation == self.generation else {
            return
        }
        if heard {
            // Free the tap before the turn starts: the turn's transcriber needs it.
            stop()
            continuation.yield(.wakePhrase)
        } else if ended {
            let ran = ContinuousClock.now - startedAt
            endRecognition()
            scheduleListen(after: Self.pause(afterRunning: ran))
        }
    }

    /// A recogniser that fails at once, for example because dictation is off, fails again at once. So it gets a longer pause.
    nonisolated static func pause(afterRunning ran: Duration) -> Duration {
        ran < .seconds(2) ? .seconds(5) : .milliseconds(300)
    }

    /// During a turn the lost tap is the transcriber's, and `isWanted` is false.
    private func listenAgainAfterLostTap() {
        guard isWanted else {
            return
        }
        scheduleListen(after: .milliseconds(300))
    }

    private func scheduleListen(after delay: Duration) {
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else {
                return
            }
            self?.listen()
        }
    }

    private func endRecognition() {
        restart?.cancel()
        restart = nil
        generation += 1
        if request != nil {
            engine.stopInputTap()
        }
        request?.endAudio()
        task?.cancel()
        recognizer = nil
        request = nil
        task = nil
    }

    /// Made outside the main actor on purpose. iOS calls the tap consumer on an audio thread.
    private nonisolated static func appending(to box: WakeRequestBox) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            box.request.append(buffer)
        }
    }

    /// Made outside the main actor on purpose. iOS calls it on the recogniser's queue. Only two Bools leave it.
    private nonisolated static func resultHandler(
        _ report: @escaping @Sendable (_ heard: Bool, _ ended: Bool) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let heard = result.map { WakePhrase.isHeard(in: $0.bestTranscription.formattedString) } ?? false
            report(heard, error != nil || result?.isFinal == true)
        }
    }
}

/// Carries the request to the tap block, as `SystemTranscriber` does.
private final class WakeRequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }
}
