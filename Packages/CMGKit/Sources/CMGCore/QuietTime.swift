/// How long the microphone has heard no voice, so that Aternis does not begin to speak while somebody talks (ADR 0066).
///
/// It keeps two times and no sound, and it allocates nothing, so the audio thread can call it.
public struct QuietTime: Sendable {
    /// The buffers come many times a second. Nobody knows what was said in a longer hole, for example during a turn.
    private static let longestHole = Duration.seconds(1)

    private var activity = VoiceActivity()
    /// The end of the last voice, or the first sound after a hole.
    private var start: ContinuousClock.Instant?
    private var lastSound: ContinuousClock.Instant?

    public init() {}

    /// Takes the next samples of the microphone.
    public mutating func hear(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double, at time: ContinuousClock.Instant) {
        let isVoice = activity.hear(samples, sampleRate: sampleRate)
        if isVoice || lasted(until: time) == nil {
            start = time
        }
        lastSound = time
    }

    /// The recogniser has understood words. A soft voice can have words that `VoiceActivity` does not notice.
    public mutating func hearWords(at time: ContinuousClock.Instant) {
        start = time
    }

    /// Nil when the microphone hears nothing now, not even silence.
    public func lasted(until time: ContinuousClock.Instant) -> Duration? {
        guard let start, let lastSound, lastSound.duration(to: time) <= Self.longestHole else {
            return nil
        }
        return start.duration(to: time)
    }
}
