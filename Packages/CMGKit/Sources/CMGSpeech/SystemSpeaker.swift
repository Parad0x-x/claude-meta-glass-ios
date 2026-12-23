import AVFAudio
import CMGCore
import Foundation

/// Speaks the answer with Apple's speech synthesiser, one sentence at a time. See "Text to speech" in docs/PLAN.md.
///
/// The synthesiser plays through the app's audio session, so the voice comes out of the glasses when they are
/// the route. The voice is the system voice for the language that `locale` returns, at the default rate.
/// A sentence with no letter and no digit is skipped (ADR 0024).
///
/// `SpeakerBookkeeping` keeps the `Speaker` contract: which sentence still counts after `stopNow()`, and when
/// a wait returns. This class only connects it to the synthesiser.
@MainActor
public final class SystemSpeaker: Speaker {
    public var onSentenceStarted: (@MainActor () -> Void)?

    /// Internal, so a test can see that `rebuild()` makes a new one.
    private(set) var synthesizer = AVSpeechSynthesizer()
    private let locale: @MainActor () -> String
    private var bookkeeping = SpeakerBookkeeping<CheckedContinuation<Void, Never>>()
    /// The ID of each sentence that the synthesiser may still report, by the identity of its utterance.
    private var sentenceIDs: [ObjectIdentifier: SentenceID] = [:]
    /// Kept here, because the synthesiser holds its delegate weakly.
    private var delegate: SynthesizerDelegate?

    /// - Parameter locale: Returns the language of the voice, for example `en-US`. The speaker reads it for each sentence.
    public init(locale: @escaping @MainActor () -> String) {
        self.locale = locale
        let delegate = SynthesizerDelegate { [weak self] event, box in
            // The main queue runs its blocks in the order they were added, so the callbacks of one
            // sentence arrive in order. A `Task` does not promise an order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handle(event, of: box)
                }
            }
        }
        self.delegate = delegate
        setUpSynthesizer()
    }

    private func setUpSynthesizer() {
        synthesizer.usesApplicationAudioSession = true
        synthesizer.delegate = delegate
    }

    public func enqueue(_ sentence: String) {
        // A sentence of only symbols, such as a line of dashes, is not spoken and does not count (ADR 0024).
        guard isSpeakable(sentence) else {
            return
        }
        let utterance = AVSpeechUtterance(string: sentence)
        // For a language with no voice this is nil, and the synthesiser uses the system voice.
        utterance.voice = Self.voice(for: locale())
        sentenceIDs[ObjectIdentifier(utterance)] = bookkeeping.enqueue()
        synthesizer.speak(utterance)
    }

    /// Aternis speaks English as a British woman: the best installed en-GB female voice, else the language's voice.
    nonisolated static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        if language.hasPrefix("en") {
            let british = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language == "en-GB" && $0.gender == .female }
                .max { $0.quality.rawValue < $1.quality.rawValue }
            if let british {
                return british
            }
        }
        return AVSpeechSynthesisVoice(language: language)
    }

    public func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            resume(bookkeeping.wait(continuation))
        }
    }

    public func stopNow() {
        let stoppedGeneration = bookkeeping.generation
        let waits = bookkeeping.stop()
        synthesizer.stopSpeaking(at: .immediate)
        // The sentences just stopped keep their IDs, so their late callbacks reach the bookkeeping, which drops them.
        // The IDs of older generations go, so the table does not grow. A callback that finds no ID is dropped too.
        sentenceIDs = sentenceIDs.filter { $0.value.generation >= stoppedGeneration }
        resume(waits)
    }

    /// After the restart the old synthesiser is dead: it may never report the end of a sentence, and a wait would not return.
    public func rebuild() {
        stopNow()
        synthesizer = AVSpeechSynthesizer()
        setUpSynthesizer()
    }

    /// Handles a callback of the synthesiser, on the main actor.
    private func handle(_ event: SynthesizerEvent, of box: UtteranceBox) {
        let key = ObjectIdentifier(box.utterance)
        guard let id = sentenceIDs[key] else {
            return
        }
        switch event {
        case .started:
            if bookkeeping.shouldReportStart(of: id) {
                onSentenceStarted?()
            }
        case .ended:
            sentenceIDs[key] = nil
            resume(bookkeeping.end(id))
        }
    }

    private func resume(_ waits: [CheckedContinuation<Void, Never>]) {
        for wait in waits {
            wait.resume()
        }
    }
}

/// What the synthesiser reports about an utterance.
private enum SynthesizerEvent: Sendable {
    /// The audio of the utterance started.
    case started
    /// The utterance finished, or was cancelled.
    case ended
}

/// Carries an utterance from the synthesiser's thread to the main actor.
///
/// `@unchecked Sendable`: the main actor only uses the identity of the utterance. It never reads or changes it.
/// The box keeps the utterance alive until then, so no new utterance can have the same identity.
private final class UtteranceBox: @unchecked Sendable {
    let utterance: AVSpeechUtterance

    init(utterance: AVSpeechUtterance) {
        self.utterance = utterance
    }
}

/// Receives the callbacks of the synthesiser, on the thread that iOS chooses, and passes them on.
///
/// Apple marks the delegate protocol as Sendable, so the class is Sendable, and its methods do not run on the main actor.
private final class SynthesizerDelegate: NSObject, AVSpeechSynthesizerDelegate, Sendable {
    private let report: @Sendable (SynthesizerEvent, UtteranceBox) -> Void

    init(report: @escaping @Sendable (SynthesizerEvent, UtteranceBox) -> Void) {
        self.report = report
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        report(.started, UtteranceBox(utterance: utterance))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        report(.ended, UtteranceBox(utterance: utterance))
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        report(.ended, UtteranceBox(utterance: utterance))
    }
}
