import CMGCore

/// Speaks the answer with the sound that the gateway sends, and with the system voice where there is none (ADR 0046).
///
/// Sentences play in the order they were queued. Sound that follows sound goes to the player at once, so there is no gap.
/// The two voices do not know each other, so a sentence for the other voice waits until everything before it has ended.
@MainActor
public final class AnswerSpeaker: Speaker {
    /// How long a sentence waits for an engine: 8 attempts, 250 ms apart, as long as `SystemTranscriber` waits.
    static let attempts = 8
    static let retryDelay = Duration.milliseconds(250)
    /// How long after its expected end a sound counts as stuck. A Bluetooth headset plays a moment later than the phone.
    static let stallLimit = Duration.seconds(3)

    private struct Sentence {
        let id: SentenceID
        var audio: AnswerAudio
        /// True when the player or the system voice has it.
        var isHandedOver = false

        var hasSound: Bool {
            !audio.pcm.isEmpty
        }

        var duration: Duration {
            .seconds(Double(audio.pcm.count / MemoryLayout<Int16>.size) / Double(AnswerAudio.sampleRate))
        }
    }

    public var onSentenceStarted: (@MainActor () -> Void)?

    private let player: any AnswerPlaying
    private let systemVoice: any Speaker
    private let clock: any TurnClock
    private var bookkeeping = SpeakerBookkeeping<CheckedContinuation<Void, Never>>()
    /// The sentences that have not ended, in order.
    private var queue: [Sentence] = []
    /// The last sentence with sound that was reported to `onSentenceStarted`.
    private var lastStarted: SentenceID?
    /// Runs while the player has no engine. Nothing is handed over in that time.
    private var retry: Task<Void, Never>?
    /// Waits for the end of the sound at the front of the queue.
    private var stallGuard: Task<Void, Never>?

    /// - Parameters:
    ///   - systemVoice: Speaks every sentence that has no sound. Nobody else may use it.
    ///   - clock: Waits between two attempts to play.
    public init(player: any AnswerPlaying, systemVoice: any Speaker, clock: any TurnClock) {
        self.player = player
        self.systemVoice = systemVoice
        self.clock = clock
        player.onAnswerLost = { [weak self] in
            self?.playAgain()
        }
        systemVoice.onSentenceStarted = { [weak self] in
            self?.onSentenceStarted?()
        }
    }

    public func enqueue(_ sentence: String) {
        enqueue(AnswerAudio(text: sentence, pcm: .init()))
    }

    public func enqueue(_ audio: AnswerAudio) {
        queue.append(Sentence(id: bookkeeping.enqueue(), audio: audio))
        handOver()
    }

    public func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            resume(bookkeeping.wait(continuation))
        }
    }

    public func stopNow() {
        retry?.cancel()
        retry = nil
        stallGuard?.cancel()
        queue = []
        let waits = bookkeeping.stop()
        player.stopAnswer()
        systemVoice.stopNow()
        resume(waits)
    }

    public func rebuild() {
        stopNow()
        systemVoice.rebuild()
    }

    // MARK: The queue

    private func handOver() {
        guard retry == nil else {
            return
        }
        do {
            try handOverFront()
        } catch {
            retrySoon()
        }
    }

    /// Hands over the sentences at the front of the queue that use the same voice. Throws when the player has no engine.
    private func handOverFront() throws {
        stallGuard?.cancel()
        guard let first = queue.first else {
            return
        }
        for index in queue.indices {
            let sentence = queue[index]
            guard sentence.hasSound == first.hasSound else {
                break
            }
            guard !sentence.isHandedOver else {
                continue
            }
            if sentence.hasSound {
                try player.playAnswer(sentence.audio.pcm) { [weak self] in
                    self?.ended(sentence.id)
                }
            } else {
                speak(sentence)
            }
            queue[index].isHandedOver = true
        }
        // The system voice reports its own starts and ends.
        guard first.hasSound else {
            return
        }
        if lastStarted != first.id {
            lastStarted = first.id
            onSentenceStarted?()
        }
        guardAgainstStall(of: first)
    }

    /// An engine can stand still and say that it runs. The simulator does it when the Mac changes its audio device. The end
    /// of the sound would then never come, and the turn would never end.
    private func guardAgainstStall(of sentence: Sentence) {
        stallGuard = Task { [weak self, clock] in
            try? await clock.sleep(for: sentence.duration + Self.stallLimit)
            guard !Task.isCancelled, let self else {
                return
            }
            // The next question and the wake phrase need the microphone of an engine that works.
            player.dropStuckEngine()
            speakTheRest()
        }
    }

    private func speak(_ sentence: Sentence) {
        systemVoice.enqueue(sentence.audio.text)
        Task {
            // It also returns after `stopNow()`. The bookkeeping then ignores the old ID.
            await systemVoice.waitUntilFinished()
            ended(sentence.id)
        }
    }

    private func ended(_ id: SentenceID) {
        queue.removeAll { $0.id == id }
        resume(bookkeeping.end(id))
        handOver()
    }

    private func resume(_ waits: [CheckedContinuation<Void, Never>]) {
        for wait in waits {
            wait.resume()
        }
    }

    // MARK: No engine

    /// The engine went away, for example because the glasses came back during the answer.
    // ponytail: the sentence that was playing starts again from its beginning. Keep the position if that is annoying.
    private func playAgain() {
        for index in queue.indices where queue[index].hasSound {
            queue[index].isHandedOver = false
        }
        // The route is still changing. The turn may stop because the glasses are gone, or `VoiceSession` may build
        // another engine. Without the wait, the start of the sentence is heard twice, or from the phone.
        retrySoon(waitsFirst: true)
    }

    /// Tries again a few times: the microphone can have no format for a moment while the route
    /// changes, and then no engine starts. After the last attempt the system voice speaks the rest, because it needs no engine.
    private func retrySoon(waitsFirst: Bool = false) {
        stallGuard?.cancel()
        guard retry == nil else {
            return
        }
        retry = Task {
            for attempt in 1...Self.attempts {
                if waitsFirst || attempt > 1 {
                    try? await clock.sleep(for: Self.retryDelay)
                }
                guard !Task.isCancelled else {
                    return
                }
                if (try? handOverFront()) != nil {
                    retry = nil
                    return
                }
            }
            retry = nil
            speakTheRest()
        }
    }

    /// Gives every sentence that has not ended to the system voice.
    private func speakTheRest() {
        player.stopAnswer()
        for index in queue.indices where queue[index].hasSound {
            queue[index].audio = AnswerAudio(text: queue[index].audio.text, pcm: .init())
            queue[index].isHandedOver = false
        }
        handOver()
    }
}
