import AVFAudio
import CMGCore

/// A short beep made of sine-wave segments. The app makes the cue sounds in code,
/// so there are no sound files to ship or license.
///
/// - start: a rising pair of notes.
/// - confirm: one short high note.
/// - end: a falling pair of notes.
/// - news: the same low note twice. It is softer than the others and has no hard start, because nobody waits for it.
struct CueTone: Equatable, Sendable {
    struct Segment: Equatable, Sendable {
        /// Pitch in hertz.
        let frequency: Double
        /// Length in seconds.
        let duration: Double
    }

    let segments: [Segment]
    /// Peak level, from 0 to 1. Kept low, because the glasses speakers are close to the ears.
    let amplitude: Float

    /// The volume rises and falls over this time at both ends of each segment.
    /// Without the fade, every start and stop makes a click.
    var fadeDuration = 0.005

    static func tone(for cue: Cue) -> CueTone {
        switch cue {
        case .start:
            CueTone(segments: [Segment(frequency: 660, duration: 0.07), Segment(frequency: 880, duration: 0.09)], amplitude: 0.3)
        case .confirm:
            CueTone(segments: [Segment(frequency: 1_175, duration: 0.06)], amplitude: 0.3)
        case .end:
            CueTone(segments: [Segment(frequency: 880, duration: 0.07), Segment(frequency: 587, duration: 0.11)], amplitude: 0.3)
        case .news:
            // The one with no frequency is a pause.
            CueTone(
                segments: [
                    Segment(frequency: 523, duration: 0.09), Segment(frequency: 0, duration: 0.05), Segment(frequency: 523, duration: 0.1),
                ],
                amplitude: 0.15, fadeDuration: 0.03
            )
        }
    }

    /// The samples, mono, from -amplitude to +amplitude.
    func samples(sampleRate: Double) -> [Float] {
        let fadeCount = max(1, Int((fadeDuration * sampleRate).rounded()))
        var result: [Float] = []
        for segment in segments {
            let count = Int((segment.duration * sampleRate).rounded())
            for index in 0..<count {
                let phase = 2 * Double.pi * segment.frequency * Double(index) / sampleRate
                let fadeIn = Double(index) / Double(fadeCount)
                let fadeOut = Double(count - 1 - index) / Double(fadeCount)
                let envelope = min(1, fadeIn, fadeOut)
                result.append(amplitude * Float(sin(phase) * envelope))
            }
        }
        return result
    }

    /// The samples in a mono, 32-bit float buffer for `AVAudioPlayerNode`.
    func makeBuffer(sampleRate: Double) -> AVAudioPCMBuffer? {
        let samples = samples(sampleRate: sampleRate)
        guard
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let channel = buffer.floatChannelData?[0]
        else {
            return nil
        }
        for (index, sample) in samples.enumerated() {
            channel[index] = sample
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}
