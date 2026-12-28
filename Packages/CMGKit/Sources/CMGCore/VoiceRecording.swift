import Foundation

/// The parts of one question in which a voice is heard, from its beginning, so the gateway can tell who speaks (ADR 0063).
///
/// It is only in memory. The audio thread can call `add`: all the memory is there from the start. `pcm()` does the slow work, after
/// the question has ended.
public struct VoiceRecording: Sendable {
    static let outputRate = 16_000
    /// The most that the gateway gets, in seconds.
    static let longest = 4.0
    /// `VoiceActivity` needs 0.2 seconds to be sure of a voice, so the sound just before belongs to it, in seconds.
    static let runUp = 0.3
    /// The words over an answer are in the text about a second after they were said, in seconds.
    static let longestWaiting = 2.0

    /// 5 seconds at the highest rate of a microphone: the voice, the run-up and one buffer. At a higher rate less fits.
    private static let room = 5 * 48_000

    /// Sound of one microphone. Another one can have another rate.
    private struct Part {
        let sampleRate: Double
        var count: Int
    }

    /// The voice, and after it `quietCount` samples that may be the run-up of the next one.
    private(set) var samples: [Float] = []
    private var parts: [Part] = []
    private var quietCount = 0

    /// True while the app speaks and the user has said no word. Then only the last seconds of the voice are kept, because the first
    /// ones can be the app, and the question may have begun just now.
    public var isWaitingForTheUser = false

    public init() {
        samples.reserveCapacity(Self.room)
        parts.reserveCapacity(8)
    }

    /// True when no voice was heard.
    var isEmpty: Bool {
        samples.count == quietCount
    }

    /// Takes the next samples of the microphone. `isVoice` is the answer of `VoiceActivity` for them.
    public mutating func add(_ new: UnsafeBufferPointer<Float>, sampleRate: Double, isVoice: Bool) {
        guard sampleRate > 0, isWaitingForTheUser || !isFull else {
            return
        }
        if parts.last?.sampleRate != sampleRate {
            // The end of the old microphone was no voice.
            drop(quietCount, before: samples.count)
            quietCount = 0
            parts.append(Part(sampleRate: sampleRate, count: 0))
        }
        let fitting = new.prefix(Self.room - samples.count)
        samples.append(contentsOf: fitting)
        parts[parts.count - 1].count += fitting.count
        quietCount = isVoice ? 0 : quietCount + fitting.count
        if isVoice, isWaitingForTheUser {
            keepLast(Int(Self.longestWaiting * sampleRate))
        }
        let surplus = quietCount - Int(Self.runUp * sampleRate)
        if surplus > 0 {
            quietCount -= surplus
            drop(surplus, before: samples.count - quietCount)
        }
    }

    private var isFull: Bool {
        // The quiet samples belong to the last part.
        let quiet = parts.last.map { Double(quietCount) / $0.sampleRate } ?? 0
        return parts.reduce(-quiet) { $0 + Double($1.count) / $1.sampleRate } >= Self.longest
    }

    /// Removes samples of the last part.
    private mutating func drop(_ count: Int, before end: Int) {
        guard count > 0 else {
            return
        }
        samples.removeSubrange(end - count ..< end)
        parts[parts.count - 1].count -= count
    }

    /// Keeps the end of the last part, and nothing of the parts before.
    private mutating func keepLast(_ count: Int) {
        parts.removeFirst(parts.count - 1)
        parts[0].count = min(parts[0].count, count)
        samples.removeFirst(samples.count - parts[0].count)
    }

    /// The voice as the gateway takes it: mono, 16 bits signed, the low byte first, 16 kHz, at most 4 seconds.
    public func pcm() -> Data {
        let longest = Int(Self.longest) * Self.outputRate
        var output: [Int16] = []
        var start = 0
        for (index, part) in parts.enumerated() {
            let end = start + part.count - (index == parts.count - 1 ? quietCount : 0)
            // No longer than needed, because the user waits: at most 3 ms on the PC.
            let needed = Int((Double(max(0, longest - output.count)) / Double(Self.outputRate) * part.sampleRate).rounded(.up))
            let sound = samples[start ..< min(end, start + needed)]
            output += resampled(sound, from: Int(part.sampleRate.rounded()), to: Self.outputRate).map { sample in
                // Also a sample that is no number is in the range after this, so nothing can crash.
                Int16((max(-1, min(1, sample)) * 32_767).rounded()).littleEndian
            }
            start += part.count
        }
        return output.prefix(longest).withUnsafeBytes { Data($0) }
    }
}

/// Changes the sample rate with a windowed sinc filter. Sound above half of the lower rate is removed first: it would come back as
/// another sound and change the voice.
func resampled(_ input: ArraySlice<Float>, from rate: Int, to newRate: Int) -> [Float] {
    guard rate != newRate, rate > 0 else {
        return Array(input)
    }
    var (divisor, rest) = (rate, newRate)
    while rest > 0 {
        (divisor, rest) = (rest, divisor % rest)
    }
    // Each new sample lies `down / up` old samples after the last one, so there are only `up` different places between two old ones.
    let (up, down) = (newRate / divisor, rate / divisor)
    let half = Int((16 * max(1, Double(rate) / Double(newRate))).rounded(.up))
    let width = 2 * half + 1
    // In cycles for each old sample. The filter is not steep, so it starts a little below the half of the lower rate.
    let cutoff = 0.45 * min(1, Double(newRate) / Double(rate))
    let filter: [Float] = (0 ..< up).flatMap { place -> [Float] in
        let weights = (-half ... half).map { index -> Double in
            let distance = Double(index) - Double(place) / Double(up)
            let angle = 2 * Double.pi * cutoff * distance
            let window = 0.5 + 0.5 * cos(Double.pi * distance / Double(half + 1))
            return (angle == 0 ? 1 : sin(angle) / angle) * window
        }
        let sum = weights.reduce(0, +)
        return weights.map { Float($0 / sum) }
    }
    let silence = [Float](repeating: 0, count: half)
    let padded = silence + input + silence
    return padded.withUnsafeBufferPointer { padded in
        filter.withUnsafeBufferPointer { filter in
            (0 ..< input.count * up / down).map { index in
                let start = index * down / up
                let row = index * down % up * width
                var sum: Float = 0
                for offset in 0 ..< width {
                    sum += padded[start + offset] * filter[row + offset]
                }
                return sum
            }
        }
    }
}
