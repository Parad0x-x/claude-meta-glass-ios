import AVFAudio
import CMGAudio
import CMGCore
import Foundation
import Observation
import os
import Speech

/// Listens for "Hey Aternis" while armed mode is on, and sends `.wakePhrase` when it hears it.
///
/// It feeds the input tap of the shared engine to Apple's speech recogniser, on the phone when the language allows it.
/// When it hears the phrase it stops first, so the tap is free for the turn's own `SystemTranscriber`.
/// The app starts it again while the answer is spoken and when the turn has ended. A recognition is restarted in the first
/// pause after `segment`, and after it ends, so the text stays short and no time limit of the recogniser is reached.
@MainActor
@Observable
public final class WakePhraseListener: TriggerSource {
    public let events: AsyncStream<TriggerKind>
    private let continuation: AsyncStream<TriggerKind>.Continuation
    private let engine: AudioEngineController
    private let locale: @MainActor () -> String
    private let segment: Duration
    private let settle: Duration
    private var isWanted = false
    /// Kept while the recognition runs, as in Apple's sample.
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var restart: Task<Void, Never>?
    /// Counts the recognitions, so a late result of an ended one is ignored.
    private(set) var generation = 0
    /// Waits to see whether the phrase stays in the text.
    private(set) var confirmation: Task<Void, Never>?
    private var startedAt = ContinuousClock.now
    /// When the recogniser last wrote something new, so when somebody last spoke.
    private var lastTextAt = ContinuousClock.now
    /// Knows how the name sounds. Nil until it is ready, a second or two after the first start, and when it failed.
    var model: SFSpeechLanguageModel.Configuration?
    private var modelPreparation: Task<Void, Never>?
    private var modelFailure: String?
    /// Recognitions in a row that failed at once with the model.
    private var failedStarts = 0
    /// What the listener does now, for the Home screen. It shows why the phrase is missed on a real phone.
    public private(set) var status = "off"
    /// The last words the recogniser heard while listening for the phrase.
    public private(set) var lastHeard = ""
    /// The audio thread writes it.
    private let quiet = OSAllocatedUnfairLock(initialState: QuietTime())
    /// How long the microphone has heard no voice (ADR 0066). Nil when this listener does not have the microphone.
    public var quietTime: Duration? {
        quiet.withLock { $0.lasted(until: .now) }
    }

    /// - Parameter settle: How long the phrase must stay in the text. Apple often writes the name for a moment and then
    ///   corrects it to "eternity" or "attorney". Measured at real speed: ADR 0045.
    public init(
        engine: AudioEngineController,
        locale: @escaping @MainActor () -> String,
        segment: Duration = .seconds(50),
        settle: Duration = .milliseconds(700)
    ) {
        (events, continuation) = AsyncStream.makeStream()
        self.engine = engine
        self.locale = locale
        self.segment = segment
        self.settle = settle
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
        failedStarts = 0
        endRecognition()
        status = "off"
    }

    private func listen() {
        endRecognition()
        guard isWanted else {
            return
        }
        // The first turn asks for the permission; until then there is nothing to listen with.
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            status = "waiting for speech permission (press Talk once)"
            scheduleListen(after: .seconds(5))
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale())), recognizer.isAvailable else {
            status = "speech recogniser unavailable for \(locale())"
            // A new recogniser is often unavailable only for a moment.
            scheduleListen(after: .seconds(1))
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.contextualStrings = ["Aternis", "Hey Aternis"]
        // Apple uses a custom model only on the phone.
        let canUseModel = recognizer.supportsOnDeviceRecognition && WakePhraseModel.isAvailable(for: locale())
        if canUseModel {
            prepareModelOnce()
            request.customizedLanguageModel = model
        }
        generation += 1
        let current = generation
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler { [weak self] heard, ended, text, failure in
            Task { @MainActor in
                self?.handle(heard: heard, ended: ended, text: text, failure: failure, generation: current)
            }
        })
        do {
            // A route change rebuilds the engine without the tap, and armed mode stays on, so nobody else starts the listener again.
            try engine.startInputTap(Self.appending(to: WakeRequestBox(request: request), listeningWith: quiet), onLost: { [weak self] in
                self?.listenAgainAfterLostTap()
            })
        } catch {
            status = "microphone tap refused: \(error)"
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
        status = Self.listeningStatus(
            isOnDevice: request.requiresOnDeviceRecognition, hasModel: request.customizedLanguageModel != nil, modelFailure: modelFailure)
        restartInNextPause(after: segment)
    }

    /// Runs once per launch. The listener works without the model meanwhile, and takes it as soon as it is ready.
    private func prepareModelOnce() {
        guard modelPreparation == nil else {
            return
        }
        modelPreparation = Task { [weak self] in
            do {
                let model = try await WakePhraseModel.prepare()
                self?.model = model
            } catch {
                self?.modelFailure = "\(error.localizedDescription)"
            }
            // Only a running recognition starts again, and not in the middle of the phrase.
            // In a turn, or while armed mode is off, the next start takes the model.
            if let self, request != nil, model != nil {
                restartInNextPause(after: .zero)
            }
        }
    }

    /// The Home screen shows it. A model that failed is the first thing to know when the phrase is missed.
    /// "Name trained" means that Apple built the model. Only "Aternis" in the heard text proves that Apple uses it.
    nonisolated static func listeningStatus(isOnDevice: Bool, hasModel: Bool, modelFailure: String?) -> String {
        guard isOnDevice else {
            return "listening (Apple server)"
        }
        if hasModel {
            return "listening (on device, name trained)"
        }
        return modelFailure.map { "listening (on device, name training failed: \($0))" } ?? "listening (on device)"
    }

    func handle(heard: Bool, ended: Bool, text: String?, failure: String?, generation: Int) {
        guard isWanted, generation == self.generation else {
            return
        }
        let text = text?.isEmpty == true ? nil : text
        if let text, text != lastHeard {
            lastHeard = text
            lastTextAt = .now
            quiet.withLock { $0.hearWords(at: .now) }
        }
        if let failure {
            status = "recogniser ended: \(failure)"
        }
        // No text takes nothing back.
        let isHeard = heard || (text == nil && confirmation != nil)
        if isHeard, ended {
            startTurn()
        } else if isHeard {
            confirmSoon()
        } else if ended {
            let ran = ContinuousClock.now - startedAt
            endRecognition()
            dropModelIfItFails(ran: ran, failure: failure)
            scheduleListen(after: Self.pause(afterRunning: ran))
        } else {
            confirmation?.cancel()
            confirmation = nil
        }
    }

    /// One failure can have many causes. Three in a row with the model: listen without it for the rest of the launch.
    private func dropModelIfItFails(ran: Duration, failure: String?) {
        failedStarts = ran < Self.failsAtOnce && model != nil ? failedStarts + 1 : 0
        if failedStarts >= 3 {
            model = nil
            modelFailure = failure ?? "the recogniser stops at once"
        }
    }

    private func confirmSoon() {
        guard confirmation == nil else {
            return
        }
        confirmation = Task { [weak self, settle] in
            try? await Task.sleep(for: settle)
            guard !Task.isCancelled else {
                return
            }
            self?.startTurn()
        }
    }

    private func startTurn() {
        // Free the tap before the turn starts: the turn's transcriber needs it.
        stop()
        continuation.yield(.wakePhrase)
    }

    private nonisolated static let failsAtOnce = Duration.seconds(2)

    /// A recogniser that fails at once, for example because dictation is off, fails again at once. So it gets a longer pause.
    nonisolated static func pause(afterRunning ran: Duration) -> Duration {
        ran < failsAtOnce ? .seconds(5) : .milliseconds(300)
    }

    /// True when the recognition has run its time and nobody speaks: a restart would cut the phrase in two.
    /// Apple's server allows a minute, so speech without a pause holds the restart for 8 seconds at most.
    /// A phrase that is being confirmed always goes first: that takes less than a second.
    nonisolated static func canRestart(ran: Duration, segment: Duration, quietFor: Duration, isConfirming: Bool) -> Bool {
        !isConfirming && (ran >= segment + .seconds(8) || (ran >= segment && quietFor >= .seconds(1)))
    }

    private func restartInNextPause(after segment: Duration) {
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(for: segment)
            while !Task.isCancelled, let self,
                  !Self.canRestart(
                      ran: .now - startedAt, segment: segment, quietFor: .now - lastTextAt, isConfirming: confirmation != nil) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else {
                return
            }
            // This one ran its time.
            self?.failedStarts = 0
            self?.listen()
        }
    }

    private func listenAgainAfterLostTap() {
        guard isWanted else {
            return
        }
        // Nothing reaches this recognition any more. Without this, a model that is ready now could delay the restart.
        endRecognition()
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
        confirmation?.cancel()
        confirmation = nil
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
    nonisolated static func appending(
        to box: WakeRequestBox,
        listeningWith quiet: OSAllocatedUnfairLock<QuietTime>
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            box.request.append(buffer)
            // Nil when the samples are not 32-bit floats, which the engine uses. Then news waits until it is too old.
            guard let channel = buffer.floatChannelData?[0] else {
                return
            }
            let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            let sampleRate = buffer.format.sampleRate
            // Unchecked, because a pointer is not Sendable. It does not leave this call.
            quiet.withLockUnchecked { $0.hear(samples, sampleRate: sampleRate, at: .now) }
        }
    }

    /// Made outside the main actor on purpose. iOS calls it on the recogniser's queue. Only Bools and texts leave it.
    private nonisolated static func resultHandler(
        _ report: @escaping @Sendable (_ heard: Bool, _ ended: Bool, _ text: String?, _ failure: String?) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            let text = result?.bestTranscription.formattedString
            let heard = text.map(WakePhrase.isHeard(in:)) ?? false
            report(heard, error != nil || result?.isFinal == true, text, error.map { "\($0.localizedDescription)" })
        }
    }
}

/// Carries the request to the tap block, as `SystemTranscriber` does.
final class WakeRequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }
}
