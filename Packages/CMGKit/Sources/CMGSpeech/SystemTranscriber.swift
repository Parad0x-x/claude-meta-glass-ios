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
/// One recognition runs at a time. The coordinator ends it with `cancel()`.
@MainActor
public final class SystemTranscriber: Transcriber {
    /// The parts of the recognition that runs.
    private struct Recognition {
        /// Kept while the recognition runs, as in Apple's sample.
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        let task: SFSpeechRecognitionTask
        let continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation
        /// True when a new recognition has taken over the stream. Late results of this one are then ignored.
        let isOver: OSAllocatedUnfairLock<Bool>
    }

    private let engine: AudioEngineController
    private var recognition: Recognition?
    /// Waits for a recogniser or a microphone that is not ready yet. `cancel()` stops it.
    private var waitForStart: Task<Void, Never>?

    /// - Parameter engine: The app's one audio engine. Its input tap feeds the recogniser.
    public init(engine: AudioEngineController) {
        self.engine = engine
    }

    public func transcribe(locale: String) -> AsyncThrowingStream<TranscriptUpdate, any Error> {
        // One recognition at a time: a new one ends the old one.
        cancel()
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

    /// How long a turn waits for a recogniser or a microphone: 8 checks, 250 ms apart, 2 s in all.
    static let availabilityChecks = 8
    static let availabilityInterval = Duration.milliseconds(250)

    /// Starts as soon as the recogniser and the microphone are ready. The stream fails when they are not after the last check.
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
            continuation.finish(throwing: failure)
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
        // On the phone, the speech stays on the phone and needs no network.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition

        // The same order as Apple's sample: the task first, then the audio.
        let isOver = OSAllocatedUnfairLock(initialState: false)
        let task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(sendingTo: continuation, until: isOver))
        do {
            try engine.startInputTap(Self.appendingBuffers(to: RequestBox(request: request)), onLost: { [weak self] in
                self?.startAgainAfterLostTap(locale: locale)
            })
        } catch {
            // The error that the cancelled task reports later must not end the stream.
            isOver.withLock { $0 = true }
            task.cancel()
            throw error
        }
        recognition = Recognition(recognizer: recognizer, request: request, task: task, continuation: continuation, isOver: isOver)
    }

    /// The microphone changed during the question, for example from the phone to the glasses, and the engine was built again.
    /// Another microphone has another audio format, so a new request takes over the same stream (ADR 0042).
    // ponytail: words said before the change are lost. Put them in front of the new text if that happens in practice.
    private func startAgainAfterLostTap(locale: String) {
        guard let old = recognition else {
            return
        }
        recognition = nil
        old.isOver.withLock { $0 = true }
        old.request.endAudio()
        old.task.cancel()
        startSoon(old.recognizer, locale: locale, sendingTo: old.continuation)
    }

    public func cancel() {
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
    private nonisolated static func appendingBuffers(to box: RequestBox) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            box.request.append(buffer)
        }
    }

    /// Made outside the main actor on purpose. iOS calls the handler on `recognizer.queue`, and the handler
    /// reads the result there. Only the text and `isFinal`, which are Sendable, go into the stream.
    private nonisolated static func resultHandler(
        sendingTo continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation,
        until isOver: OSAllocatedUnfairLock<Bool>
    ) -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { result, error in
            guard !isOver.withLock({ $0 }) else {
                return
            }
            if let result {
                let text = result.bestTranscription.formattedString
                if result.isFinal {
                    continuation.yield(.final(text))
                    continuation.finish()
                    return
                }
                continuation.yield(.partial(text))
            }
            guard let error else {
                return
            }
            // After `cancel()` or after the final text, the stream has finished, so this changes nothing.
            if let failure = recognitionFailure(for: error) {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
    }
}

/// Carries the request to the tap block.
///
/// `@unchecked Sendable`: the tap thread appends buffers while the main actor may end the audio.
/// Apple's own sample appends from the tap thread in the same way.
private final class RequestBox: @unchecked Sendable {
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
