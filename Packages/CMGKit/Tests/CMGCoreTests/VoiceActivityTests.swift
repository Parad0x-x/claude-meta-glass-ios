@testable import CMGCore
import Foundation
import Testing

/// Tests of `VoiceActivity` with sounds made in code: noise that is always the same, and a hum like "ummm".
struct VoiceActivityTests {
    private static let rate = 16_000.0

    /// Noise with the loudness `level` in dB, 0 dB is the loudest possible sound.
    private static func noise(_ seconds: Double, level: Double) -> [Float] {
        var random: UInt64 = 1
        let amplitude = pow(10, level / 20) * 3.0.squareRoot()
        return (0 ..< Int(seconds * rate)).map { _ in
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(amplitude * (Double(random >> 32) / Double(UInt32.max) * 2 - 1))
        }
    }

    /// A hum at 120 Hz with a few overtones, on top of noise.
    private static func hum(_ seconds: Double, level: Double, noise noiseLevel: Double) -> [Float] {
        let amplitude = pow(10, level / 20) * 1.2
        return noise(seconds, level: noiseLevel).enumerated().map { index, noise in
            let phase = 2 * Double.pi * 120 * Double(index) / rate
            return noise + Float(amplitude * (sin(phase) + 0.5 * sin(2 * phase) + 0.3 * sin(3 * phase)))
        }
    }

    /// Half a second of quiet, then words with short gaps, as a user speaks.
    private static func speech(level: Double, noise noiseLevel: Double) -> [Float] {
        noise(0.5, level: noiseLevel)
            + (0 ..< 5).flatMap { _ in hum(0.25, level: level, noise: noiseLevel) + noise(0.1, level: noiseLevel) }
    }

    /// Plays the sound in buffers and returns how many seconds of it were in buffers with a voice.
    private func voice(in samples: [Float], _ activity: inout VoiceActivity, buffer: Int = 1_024) -> Double {
        var heard = 0
        for start in stride(from: 0, to: samples.count, by: buffer) {
            let part = Array(samples[start ..< min(start + buffer, samples.count)])
            if part.withUnsafeBufferPointer({ activity.hear($0, sampleRate: Self.rate) }) {
                heard += part.count
            }
        }
        return Double(heard) / Self.rate
    }

    /// The quiet noise of the microphone, from a silent room to a street. The user speaks at -25 dB.
    @Test(arguments: [-70.0, -55, -45])
    func aHumAfterTheWordsIsAVoice(noise: Double) {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: noise), &activity)

        // A filler is a bit softer than the words.
        #expect(voice(in: Self.hum(0.6, level: -30, noise: noise), &activity) > 0.3)
    }

    @Test func aLongHumIsAVoiceToItsEnd() {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: -55), &activity)
        _ = voice(in: Self.hum(2.5, level: -30, noise: -55), &activity)

        #expect(voice(in: Self.hum(0.5, level: -30, noise: -55), &activity) > 0.45)
    }

    @Test func aSoftMicrophoneWorksTheSame() {
        // The same sounds, 30 dB softer. No loudness is fixed in the code.
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -55, noise: -85), &activity)

        #expect(voice(in: Self.hum(0.6, level: -60, noise: -85), &activity) > 0.3)
    }

    @Test(arguments: [-85.0, -55, -30])
    func evenNoiseIsNoVoice(level: Double) {
        var activity = VoiceActivity()
        #expect(voice(in: Self.noise(5, level: level), &activity) == 0)
    }

    @Test func theSilenceAfterTheWordsIsNoVoice() {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: -50), &activity)

        #expect(voice(in: Self.noise(5, level: -50), &activity) == 0)
    }

    @Test func aClickOrABumpIsNoVoice() {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: -55), &activity)

        // Keys of a keyboard, and one bump of 150 ms.
        let click = Self.noise(0.02, level: -10) + Self.noise(0.18, level: -55)
        #expect(voice(in: (0 ..< 10).flatMap { _ in click }, &activity) == 0)
        #expect(voice(in: Self.noise(0.15, level: -10) + Self.noise(1, level: -55), &activity) == 0)
        // It still hears the user after that.
        #expect(voice(in: Self.hum(0.6, level: -30, noise: -55), &activity) > 0.3)
    }

    @Test func aMicrophoneThatStartsWithNothingDoesNotTeachTheWrongSilence() {
        // Bluetooth sends only zeros until the connection is ready.
        var activity = VoiceActivity()
        #expect(voice(in: [Float](repeating: 0, count: 8_000) + Self.noise(3, level: -55), &activity) == 0)
        _ = voice(in: Self.speech(level: -25, noise: -55), &activity)
        #expect(voice(in: Self.hum(0.6, level: -30, noise: -55), &activity) > 0.3)
    }

    @Test func aNewLoudNoiseIsNoVoiceForLong() {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: -60), &activity)

        // A fan starts, nearly as loud as the user. At first it can be a voice. Later it is the new silence.
        _ = voice(in: Self.noise(10, level: -32), &activity)
        #expect(voice(in: Self.noise(5, level: -32), &activity) == 0)
    }

    @Test(arguments: [320, 333, 4_800])
    func theSizeOfTheBuffersDoesNotMatter(buffer: Int) {
        var activity = VoiceActivity()
        _ = voice(in: Self.speech(level: -25, noise: -55), &activity, buffer: buffer)

        #expect(voice(in: Self.noise(1, level: -55), &activity, buffer: buffer) == 0)
        #expect(voice(in: Self.hum(0.6, level: -30, noise: -55), &activity, buffer: buffer) > 0.3)
    }

    @Test func noSamplesAreNoVoice() {
        var activity = VoiceActivity()
        #expect(voice(in: [], &activity) == 0)
        #expect(![Float]().withUnsafeBufferPointer { activity.hear($0, sampleRate: 16_000) })
    }
}
