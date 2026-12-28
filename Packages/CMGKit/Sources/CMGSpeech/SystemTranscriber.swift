import AVFAudio
import CMGAudio
import CMGCore
import Foundation
import os
import Speech

/// Errors of `SystemTranscriber`. The coordinator keeps the text for the logs.
enum TranscriberError: Error, Equatable, CustomStringConvertible {
    /// iOS has no speech recogniser for the language, or cannot use it now, for example because it needs the network.
    case recognizerUnavailable(locale: String)

    var description: String {
        switch self {
        case let .recognizerUnavailable(locale): "Speech recognition is not available for \(locale)."
        }
    }
}

/// Turns the user's speech into text with Apple's speech recogniser. See "Speech to text" in docs/PLAN.md.
///
/// The audio comes from the input tap of the shared `AudioEngineController`, so the recogniser hears the same route
/// as the cues: the glasses microphone over Bluetooth HFP (ADR 0024). The recognition runs on the phone when the
/// language allows it. The end-of-speech timers are not here: the coordinator runs them (ADR 0020).
///
/// One recognition runs at a time. The coordinator ends the question with `cancel()`. A recognition that ends before that, for
/// example at the one minute limit of Apple's server, is replaced by a new one, and the words of both are joined. So the stream
/// only sends partial texts (ADR 0051).
@MainActor
public final class SystemTranscriber: Transcriber {
    /// The parts of the recognition that runs.
    private struct Recognition {
        let id: Int
        let startedAt: ContinuousClock.Instant
        /// Kept while the recognition runs, as in Apple's sample.
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask
        let continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
        /// True when a new recognition has taken over the stream. Late results of this one are then ignored.
        let isOver: OSAllocatedUnfairLock<Bool>
    }

    /// What the microphone hears besides the words. The audio thread writes it.
    struct Sound {
        var activity = VoiceActivity()
        var lastVoice: ContinuousClock.Instant?
        /// For the gateway, which tells who speaks (ADR 0063).
        var recording = VoiceRecording()
    }

    private let engine: AudioEngineController
    private var recognition: Recognition?
    private var lastID = 0
    /// The text of the question, also from the recognitions before the one that runs. The recogniser's queue writes it.
    private var transcript = OSAllocatedUnfairLock(initialState: TranscriptJoiner())
    private var sound = OSAllocatedUnfairLock(initialState: Sound())
    /// Knows the uncommon words (ADR 0068). Nil until it is ready, a second or two after the words came, and when it failed.
    private(set) var model: SFSpeechLanguageModel.Configuration?
    private var learned: [UncommonWord]?
    private var learning: Task<Void, Never>?
    /// Waits for a recogniser or a microphone that is not ready yet. `cancel()` stops it.
    private var waitForStart: Task<Void, Never>?

    /// - Parameter engine: The app's one audio engine. Its input tap feeds the recogniser.
    public init(engine: AudioEngineController) {
        self.engine = engine
    }

    public func transcribe(locale: String) -> AsyncThrowingStream<TranscriptUpdate, any Error> {
        // One recognition at a time: a new one ends the old one.
        cancel()
        transcript = OSAllocatedUnfairLock(initialState: TranscriptJoiner())
        sound = OSAllocatedUnfairLock(initialState: Sound())
        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, any Error>.makeStream()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) else {
            continuation.finish(throwing: TranscriberError.recognizerUnavailable(locale: locale))
            return stream
        }
        guard recognizer.isAvailable else {
            // A new recogniser often reports itself unavailable for a moment, so a turn waits briefly before it fails.
            startSoon(recognizer, locale: locale, sendingTo: continuation)
            return stream
        }
        do {
            try start(recognizer, locale: locale, sendingTo: continuation)
        } catch {
            continuation.finish(throwing: error)
        }
        return stream
    }

    /// Teaches the recogniser the uncommon words of the gateway. The next question takes them when they are ready. The same words again
    /// cost nothing.
    public func learn(_ words: [UncommonWord]) {
        guard words != learned else {
            return
        }
        learned = words
        learning = Task { [learning] in
            // One after the other, because they use the same files.
            await learning?.value
            guard learned == words else {
                return
            }
            model = nil
            model = try? await QuestionModel.prepare(words)
        }
    }

    public var timeSinceVoice: Duration? {
        sound.withLock { $0.lastVoice }.map { $0.duration(to: .now) }
    }

    public var isWaitingForTheUser: Bool {
        get { sound.withLock { $0.recording.isWaitingForTheUser } }
        set { sound.withLock { $0.recording.isWaitingForTheUser = newValue } }
    }

    public func takeVoice() -> VoiceRecording {
        // Made before the lock, because the audio thread waits for it. A swap leaves no second reference to the memory: with one,
        // the audio thread would have to copy it.
        var recording = VoiceRecording()
        sound.withLockUnchecked { swap(&$0.recording, &recording) }
        return recording
    }

    /// How long a turn waits for a recogniser or a microphone: 8 checks, 250 ms apart, 2 s in all.
    static let availabilityChecks = 8
    static let availabilityInterval = Duration.milliseconds(250)

    /// A recognition that ends sooner would end at once again.
    static let failsAtOnce = Duration.seconds(1)

    /// Starts as soon as the recogniser and the microphone are ready. The stream fails when they are not after the last check.
    /// With words already heard it only ends, and those words are the question.
    private func startSoon(
        _ recognizer: SFSpeechRecognizer,
        locale: String,
        sendingTo continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    ) {
        waitForStart = Task { [weak self] in
            var failure: any Error = TranscriberError.recognizerUnavailable(locale: locale)
            for _ in 0..<Self.availabilityChecks {
                try? await Task.sleep(for: Self.availabilityInterval)
                guard !Task.isCancelled, let self else {
                    // `cancel()` ends the stream here too, as it does for a recognition that runs.
                    continuation.finish()
                    return
                }
                guard recognizer.isAvailable else {
                    continue
                }
                do {
                    try start(recognizer, locale: locale, sendingTo: continuation)
                    waitForStart = nil
                    return
                } catch {
                    failure = error
                }
            }
            self?.waitForStart = nil
            continuation.finish(throwing: self?.hasWords == true ? nil : failure)
        }
    }

    /// Throws when the microphone cannot be tapped now. The stream stays open then.
    private func start(
        _ recognizer: SFSpeechRecognizer,
        locale: String,
        sendingTo continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
    ) throws {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        // On the phone, the recognition needs no network, and Apple does not get the speech.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        // Apple uses it only on the phone.
        if recognizer.supportsOnDeviceRecognition, WakePhraseModel.isAvailable(for: locale) {
            request.customizedLanguageModel = model
        }

        lastID += 1
        let id = lastID
        // The same order as Apple's sample: the task first, then the audio.
        let isOver = OSAllocatedUnfairLock(initialState: false)
        let task = recognizer.recognitionTask(
            with: request,
            resultHandler: Self.resultHandler(joining: transcript, sendingTo: continuation, until: isOver) { [weak self] error in
                Task { @MainActor in
                    self?.recognitionEnded(id: id, locale: locale, error: error)
                }
            }
        )
        do {
            try engine.startInputTap(Self.appendingBuffers(to: RequestBox(request: request), listeningWith: sound), onLost: { [weak self] in
                self?.startAgainAfterLostTap(locale: locale)
            })
        } catch {
            // The error that the cancelled task reports later must not end the stream.
            isOver.withLock { $0 = true }
            task.cancel()
            throw error
        }
        recognition = Recognition(
            id: id,
            startedAt: .now,
            recognizer: recognizer,
            request: request,
            task: task,
            continuation: continuation,
            isOver: isOver
        )
    }

    private var hasWords: Bool {
        transcript.withLock { !$0.text.isEmpty }
    }

    /// The recogniser ended by itself, with a final text or an error. The user may only pause, so a new recognition goes on. The
    /// timers of the coordinator still end the question, also when every new recognition fails at once.
    private func recognitionEnded(id: Int, locale: String, error: (any Error)?) {
        guard let old = recognition, old.id == id else {
            // `cancel()` or a new recognition came first.
            return
        }
        if !hasWords, old.request.customizedLanguageModel != nil, error.flatMap({ recognitionFailure(for: $0) }) != nil {
            // Perhaps the model is the reason, so this question and the ones after it go on without it.
            model = nil
            replace(old)
            startSoon(old.recognizer, locale: locale, sendingTo: old.continuation)
            return
        }
        guard hasWords else {
            old.continuation.finish(throwing: error.flatMap { recognitionFailure(for: $0) })
            return
        }
        replace(old)
        if old.startedAt.duration(to: .now) >= Self.failsAtOnce,
           (try? start(old.recognizer, locale: locale, sendingTo: old.continuation)) != nil {
            return
        }
        startSoon(old.recognizer, locale: locale, sendingTo: old.continuation)
    }

    /// The microphone changed during the question, for example from the phone to the glasses, and the engine was built again.
    /// Another microphone has another audio format, so a new request takes over the same stream (ADR 0042).
    private func startAgainAfterLostTap(locale: String) {
        guard let old = recognition else {
            return
        }
        replace(old)
        startSoon(old.recognizer, locale: locale, sendingTo: old.continuation)
    }

    /// Ends the recognition and keeps the stream and the words for the next one.
    private func replace(_ old: Recognition) {
        recognition = nil
        // A cancelled task still sends an empty final text and an error. They must not reach the stream.
        old.isOver.withLock { $0 = true }
        engine.stopInputTap()
        old.request.endAudio()
        old.task.cancel()
        transcript.withLock { $0.recogniserStartedAgain() }
    }

    public func cancel() {
        // At the end, when the tap adds nothing any more.
        defer {
            _ = takeVoice()
        }
        waitForStart?.cancel()
        waitForStart = nil
        guard let recognition else {
            return
        }
        self.recognition = nil
        // The stream finishes first. Then an error that the recogniser reports for the cancelled task,
        // now or later, finds the stream finished, and it is ignored.
        recognition.continuation.finish()
        engine.stopInputTap()
        recognition.request.endAudio()
        recognition.task.cancel()
    }

    /// Made outside the main actor on purpose. iOS calls the tap consumer on an audio thread.
    nonisolated static func appendingBuffers(
        to box: RequestBox,
        listeningWith sound: OSAllocatedUnfairLock<Sound>
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            box.request.append(buffer)
            // Nil when the samples are not 32-bit floats, which the engine uses. Then only words hold the question.
            guard let channel = buffer.floatChannelData?[0] else {
                return
            }
            let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
            let sampleRate = buffer.format.sampleRate
            // Unchecked, because a pointer is not Sendable. It does not leave this call.
            sound.withLockUnchecked { sound in
                let isVoice = sound.activity.hear(samples, sampleRate: sampleRate)
                if isVoice {
                    sound.lastVoice = .now
                }
                sound.recording.add(samples, sampleRate: sampleRate, isVoice: isVoice)
            }
        }
    }

    /// Made outside the main actor on purpose. iOS calls the handler on `recognizer.queue`, and the handler
    /// reads the result there. Only the text and the error, which are Sendable, leave it.
    ///
    /// - Parameter onEnd: Called once, when the recognition ended by itself.
    private nonisolated static func resultHandler(
        joining transcript: OSAllocatedUnfairLock<TranscriptJoiner>,
        sendingTo continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation,
        until isOver: OSAllocatedUnfairLock<Bool>,
        onEnd: @escaping @Sendable ((any Error)?) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            guard !isOver.withLock({ $0 }) else {
                return
            }
            let isFinal = result?.isFinal == true
            if let result {
                let text = result.bestTranscription.formattedString
                // On the phone, a result with metadata closes the words before a pause. Apple does not document it (ADR 0051).
                let endsPart = isFinal || result.speechRecognitionMetadata != nil
                continuation.yield(.partial(transcript.withLock { $0.add(text, endsPart: endsPart, at: .now) }))
            }
            if isFinal || error != nil {
                isOver.withLock { $0 = true }
                onEnd(error)
            }
        }
    }
}

/// Carries the request to the tap block.
///
/// `@unchecked Sendable`: the tap thread appends buffers while the main actor may end the audio.
/// Apple's own sample appends from the tap thread in the same way.
final class RequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest

    init(request: SFSpeechAudioBufferRecognitionRequest) {
        self.request = request
    }
}

// MARK: Errors of the recogniser

/// The recogniser's error when it heard no speech: domain `kAFAssistantErrorDomain`, code 1110.
///
/// How the code was found: the public `SFErrors.h` has no such code. The error table in the doc comment of
/// `SFSpeechRecognitionTask.error`, in `SFSpeechRecognitionTask.h` of the iOS 27.2 SDK and on Apple's
/// documentation page of that property, lists `kAFAssistantErrorDomain` code 1110 as "Failed to recognize any speech."
private let noSpeechDomain = "kAFAssistantErrorDomain"
private let noSpeechCode = 1110

/// Returns the error that makes the transcript stream throw, or nil when the stream must end normally.
///
/// "No speech" ends the stream normally: the user said nothing, and the coordinator then ends the turn with the
/// end cue, as after its own no-speech timer. Every other error is returned as it is, so the stream throws it
/// and the coordinator speaks the transcriber failure (ADR 0024).
func recognitionFailure(for error: any Error) -> (any Error)? {
    let nsError = error as NSError
    if nsError.domain == noSpeechDomain, nsError.code == noSpeechCode {
        return nil
    }
    return error
}
