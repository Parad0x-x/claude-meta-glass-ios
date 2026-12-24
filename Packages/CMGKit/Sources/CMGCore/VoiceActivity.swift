import Foundation

/// Tells from the sound of the microphone if somebody makes a sound with the voice, also one that is no word: "ummm" (ADR 0051).
///
/// No loudness is fixed here, because every microphone and every place is different. The type learns two levels: how loud the
/// silence is, and how loud the voice is. Sound above the middle of the two for 0.2 seconds is a voice. A click is shorter.
///
/// It allocates nothing, so the audio thread can call it.
public struct VoiceActivity: Sendable {
    /// The sound is judged in steps of 20 ms.
    private static let step = 0.02
    /// 10 steps in a row: 0.2 seconds.
    private static let stepsOfAVoice = 10
    /// With less than this between silence and voice, in dB, there is only noise.
    private static let smallestGap: Float = 10

    // The step that is not complete yet.
    private var energy: Float = 0
    private var count = 0

    /// The two levels in dB. Nil before the first sound.
    private var levels: (silence: Float, voice: Float)?
    private var loudSteps = 0

    public init() {}

    /// Takes the next samples. Returns true when a voice is heard in them.
    public mutating func hear(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> Bool {
        let stepCount = max(1, Int(sampleRate * Self.step))
        var isVoice = false
        for sample in samples {
            energy += sample * sample
            count += 1
            if count >= stepCount {
                isVoice = isVoiceAfterStep(energy: energy / Float(count)) || isVoice
                energy = 0
                count = 0
            }
        }
        return isVoice
    }

    private mutating func isVoiceAfterStep(energy: Float) -> Bool {
        // Only zeros: a Bluetooth microphone that is not connected yet, not a silent room.
        guard energy > 0 else {
            loudSteps = 0
            return false
        }
        let level = 10 * log10(energy)
        var (silence, voice) = levels ?? (level, level)
        // Both follow the sound: the silence goes down fast and up slowly, in about 5 seconds. The voice goes up in 0.2 seconds, so
        // a click does not change it much, and down in about 20 seconds, so it stays known while the user thinks.
        silence += (level - silence) * (level < silence ? 0.3 : 0.004)
        voice += (level - voice) * (level > voice ? 0.1 : 0.001)
        levels = (silence, voice)
        let isLoud = voice - silence >= Self.smallestGap && level > (silence + voice) / 2
        loudSteps = isLoud ? loudSteps + 1 : 0
        return loudSteps >= Self.stepsOfAVoice
    }
}
