@testable import CMGCore
import Foundation
import Testing

/// Tests of `VoiceRecording` with sounds made in code (ADR 0063).
struct VoiceRecordingTests {
    private static let rates = [8_000.0, 16_000, 24_000, 44_100, 48_000]

    private static func tone(_ frequency: Double, _ seconds: Double, rate: Double = 16_000) -> [Float] {
        (0 ..< Int((seconds * rate).rounded())).map { Float(0.5 * sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    /// Adds the sound in buffers of 20 ms, or in buffers of `size` samples.
    private static func add(
        _ sound: [Float], isVoice: Bool, rate: Double = 16_000, size: Int? = nil, to recording: inout VoiceRecording
    ) {
        let size = size ?? Int(rate / 50)
        for start in stride(from: 0, to: sound.count, by: size) {
            sound[start ..< min(start + size, sound.count)].withUnsafeBufferPointer {
                recording.add($0, sampleRate: rate, isVoice: isVoice)
            }
        }
    }

    private static func samples(_ recording: VoiceRecording) -> [Double] {
        let bytes = [UInt8](recording.pcm())
        return stride(from: 0, to: bytes.count, by: 2).map {
            Double(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32_767
        }
    }

    /// How loud `frequency` is in the sound: 0.5 for `tone(frequency)`.
    private static func strength(of frequency: Double, in samples: some Collection<Double>) -> Double {
        let angle = 2 * Double.pi * frequency / 16_000
        let sums = samples.enumerated().reduce(into: (0.0, 0.0)) { sums, sample in
            sums.0 += sample.element * cos(angle * Double(sample.offset))
            sums.1 += sample.element * sin(angle * Double(sample.offset))
        }
        return 2 * (sums.0 * sums.0 + sums.1 * sums.1).squareRoot() / Double(samples.count)
    }

    @Test(arguments: rates)
    func atMostTheFirstFourSecondsAreKept(rate: Double) {
        var recording = VoiceRecording()
        Self.add(Self.tone(500, 4, rate: rate), isVoice: true, rate: rate, to: &recording)
        Self.add(Self.tone(1_000, 6, rate: rate), isVoice: true, rate: rate, to: &recording)
        #expect(recording.pcm().count == 128_000)
        #expect(Self.strength(of: 500, in: Self.samples(recording)) > 0.49)
        #expect(Self.strength(of: 1_000, in: Self.samples(recording)) < 0.01)
    }

    @Test func theSoundJustBeforeAVoiceIsKeptAndTheRestOfTheSilenceIsNot() {
        var recording = VoiceRecording()
        for value: Float in [0.1, 0.2] {
            Self.add((0 ..< 16_000).map { $0 < 11_200 ? 0 : value }, isVoice: false, to: &recording)
            Self.add([Float](repeating: value * 2, count: 8_000), isVoice: true, to: &recording)
        }
        Self.add([Float](repeating: 0.9, count: 16_000), isVoice: false, to: &recording)
        // Twice 0.3 seconds of run-up and 0.5 seconds of voice.
        let samples = Self.samples(recording).map { ($0 * 100).rounded() / 100 }
        #expect(samples.count == 25_600)
        #expect(samples == [(0.1, 4_800), (0.2, 8_000), (0.2, 4_800), (0.4, 8_000)].flatMap { Array(repeating: $0.0, count: $0.1) })
    }

    @Test func silenceIsNothing() {
        var recording = VoiceRecording()
        #expect(recording.isEmpty && recording.pcm().isEmpty)
        Self.add(Self.tone(300, 3), isVoice: false, to: &recording)
        #expect(recording.isEmpty && recording.pcm().isEmpty)
    }

    /// `VoiceActivity` says yes only after 0.2 seconds. The run-up brings them back.
    @Test(arguments: rates)
    func aWordIsWholeWithTheRealVoiceActivity(rate: Double) {
        var activity = VoiceActivity()
        var recording = VoiceRecording()
        let quiet = Self.tone(300, 1, rate: rate).map { $0 / 300 }
        for sample in stride(from: 0, to: 3, by: 1) {
            let sound = sample == 1 ? Self.tone(300, 1, rate: rate) : quiet
            for start in stride(from: 0, to: sound.count, by: 1_024) {
                sound[start ..< min(start + 1_024, sound.count)].withUnsafeBufferPointer {
                    recording.add($0, sampleRate: rate, isVoice: activity.hear($0, sampleRate: rate))
                }
            }
        }
        let samples = Self.samples(recording)
        // The word is a second long. A buffer at 8 kHz is 0.13 seconds.
        #expect((16_000 ... 19_500).contains(samples.count))
        #expect(samples.filter { abs($0) > 0.1 }.count > 13_500)
    }

    @Test func theMicrophoneCanChangeInTheMiddle() {
        var recording = VoiceRecording()
        Self.add(Self.tone(500, 1, rate: 48_000), isVoice: true, rate: 48_000, to: &recording)
        // The end of the old microphone, with no voice in it.
        Self.add(Self.tone(3_000, 0.2, rate: 48_000), isVoice: false, rate: 48_000, to: &recording)
        Self.add(Self.tone(1_000, 0.2, rate: 8_000), isVoice: false, rate: 8_000, to: &recording)
        Self.add(Self.tone(1_000, 1, rate: 8_000), isVoice: true, rate: 8_000, to: &recording)
        let samples = Self.samples(recording)
        #expect(samples.count == 35_200)
        #expect(Self.strength(of: 500, in: samples[..<16_000]) > 0.49)
        #expect(Self.strength(of: 1_000, in: samples[16_000...]) > 0.49)
        #expect(Self.strength(of: 3_000, in: samples) < 0.01)

        Self.add(Self.tone(500, 5, rate: 48_000), isVoice: true, rate: 48_000, to: &recording)
        #expect(recording.pcm().count == 128_000)
    }

    /// Without a filter 11 kHz comes back as 5 kHz, and 9 kHz as 7 kHz.
    @Test(arguments: [24_000.0, 44_100, 48_000])
    func soundThatDoesNotFitIsRemovedAndTheVoiceIsNotChanged(rate: Double) {
        for (frequency, alias) in [(9_000.0, 7_000.0), (11_000, 5_000)] {
            var recording = VoiceRecording()
            Self.add(Self.tone(frequency, 1, rate: rate), isVoice: true, rate: rate, to: &recording)
            #expect(Self.strength(of: alias, in: Self.samples(recording)) < 0.005)
        }
        for frequency in [100.0, 1_000, 4_000, 6_000] {
            var recording = VoiceRecording()
            Self.add(Self.tone(frequency, 1, rate: rate), isVoice: true, rate: rate, to: &recording)
            #expect(abs(Self.strength(of: frequency, in: Self.samples(recording)) - 0.5) < 0.01)
        }
    }

    /// A microphone with 8 kHz has nothing above 4 kHz, and going up must not add a mirror of the voice there.
    @Test func goingUpFromEightKilohertzAddsNothing() {
        var recording = VoiceRecording()
        Self.add(Self.tone(1_000, 1, rate: 8_000), isVoice: true, rate: 8_000, to: &recording)
        #expect(abs(Self.strength(of: 1_000, in: Self.samples(recording)) - 0.5) < 0.01)
        #expect(Self.strength(of: 7_000, in: Self.samples(recording)) < 0.005)
    }

    @Test func theBytesAreSignedWithTheLowOneFirstAndNoSampleIsTooLarge() {
        var recording = VoiceRecording()
        Self.add([0, 1, -1, 3, -3, 0.5, .nan], isVoice: true, to: &recording)
        #expect([UInt8](recording.pcm()) == [0, 0, 0xFF, 0x7F, 0x01, 0x80, 0xFF, 0x7F, 0x01, 0x80, 0x00, 0x40, 0xFF, 0x7F])
    }

    /// While the app speaks, only the last 2 seconds count. Then the user speaks, and the recording fills up.
    @Test func overAnAnswerOnlyTheLastVoiceIsKept() {
        var recording = VoiceRecording()
        recording.isWaitingForTheUser = true
        Self.add(Self.tone(500, 10), isVoice: true, to: &recording)
        Self.add(Self.tone(1_000, 2), isVoice: true, to: &recording)
        #expect(recording.pcm().count == 64_000)
        recording.isWaitingForTheUser = false
        Self.add(Self.tone(2_000, 10), isVoice: true, to: &recording)
        let samples = Self.samples(recording)
        #expect(samples.count == 64_000)
        #expect(Self.strength(of: 1_000, in: samples[..<32_000]) > 0.49)
        #expect(Self.strength(of: 2_000, in: samples[32_000...]) > 0.49)

        // The recogniser took the word back, so the app goes on alone, here with another microphone.
        recording.isWaitingForTheUser = true
        Self.add(Self.tone(500, 1, rate: 48_000), isVoice: true, rate: 48_000, to: &recording)
        #expect(Self.samples(recording).count == 16_000)
        #expect(Self.strength(of: 500, in: Self.samples(recording)) > 0.49)
    }

    /// The audio thread must not ask for memory. The largest buffers of iOS are about 0.1 seconds.
    @Test(arguments: [false, true])
    func allTheMemoryIsThereFromTheStart(isWaiting: Bool) {
        var recording = VoiceRecording()
        recording.isWaitingForTheUser = isWaiting
        let start = recording.samples.withUnsafeBufferPointer(\.baseAddress)
        for index in 0 ..< 10 {
            Self.add(Self.tone(500, 1, rate: 48_000), isVoice: index % 3 != 0, rate: 48_000, size: 4_800, to: &recording)
        }
        #expect(recording.samples.withUnsafeBufferPointer(\.baseAddress) == start)
    }
}
