import AVFAudio
import CMGCore
import Foundation

extension AVAudioPCMBuffer {
    /// The mixer takes only float samples. It converts the sample rate to the one of the output.
    static let answerFormat = AVAudioFormat(standardFormatWithSampleRate: Double(AnswerAudio.sampleRate), channels: 1)

    /// The samples of `AnswerAudio.pcm`. Half a sample at the end is dropped. Returns nil when there is no sample.
    convenience init?(answer pcm: Data) {
        let count = pcm.count / MemoryLayout<Int16>.size
        guard count > 0, let format = Self.answerFormat else {
            return nil
        }
        self.init(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
        guard let samples = floatChannelData?[0] else {
            return nil
        }
        pcm.withUnsafeBytes { bytes in
            for index in 0..<count {
                let sample = bytes.loadUnaligned(fromByteOffset: index * MemoryLayout<Int16>.size, as: Int16.self)
                samples[index] = Float(Int16(littleEndian: sample)) / 32_768
            }
        }
        frameLength = AVAudioFrameCount(count)
    }
}
