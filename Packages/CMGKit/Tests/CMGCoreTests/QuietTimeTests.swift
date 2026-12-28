@testable import CMGCore
import Testing

/// Tests of `QuietTime` with sounds made in code. A sound with one value has one loudness.
struct QuietTimeTests {
    private static let silence: Float = 0.001
    private static let voice: Float = 0.3

    private var quiet = QuietTime()
    private var now = ContinuousClock.now

    /// Lets the microphone hear a sound, in buffers of 0.1 seconds.
    private mutating func hear(_ value: Float, tenths: Int) {
        for _ in 0..<tenths {
            now += .milliseconds(100)
            [Float](repeating: value, count: 1_600).withUnsafeBufferPointer { quiet.hear($0, sampleRate: 16_000, at: now) }
        }
    }

    @Test func aMicrophoneThatHasHeardNothingIsNotQuiet() {
        #expect(quiet.lasted(until: now) == nil)
    }

    @Test mutating func itCountsFromTheFirstSoundAndFromTheEndOfAVoice() {
        hear(Self.silence, tenths: 31)
        #expect(quiet.lasted(until: now) == .seconds(3))
        hear(Self.voice, tenths: 5)
        #expect(quiet.lasted(until: now) == .zero)
        hear(Self.silence, tenths: 20)
        #expect(quiet.lasted(until: now) == .seconds(2))
    }

    /// A turn had the microphone. Nobody knows what was said in that time.
    @Test mutating func itCountsAgainAfterAHole() {
        hear(Self.silence, tenths: 50)
        now += .milliseconds(900)
        #expect(quiet.lasted(until: now) == .milliseconds(5_800))
        now += .milliseconds(200)
        #expect(quiet.lasted(until: now) == nil)
        hear(Self.silence, tenths: 11)
        #expect(quiet.lasted(until: now) == .seconds(1))
    }

    /// The recogniser understands a voice that is too soft for `VoiceActivity`.
    @Test mutating func wordsAreAVoiceToo() {
        hear(Self.silence, tenths: 50)
        quiet.hearWords(at: now)
        hear(Self.silence, tenths: 10)
        #expect(quiet.lasted(until: now) == .seconds(1))
    }
}
