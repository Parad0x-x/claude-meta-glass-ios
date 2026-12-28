import AVFAudio
@testable import CMGCore
@testable import CMGSpeech
import Foundation
import os
import Speech
import Testing

/// The input tap keeps the voice of the question (ADR 0063). `VoiceRecordingTests` has the tests of what is kept.
struct TranscriberVoiceTests {
    /// Half a second of a hum, or of a very soft one.
    private func buffer(isLoud: Bool, sampleRate: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let count = AVAudioFrameCount(sampleRate / 2)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0 ..< Int(count) {
            samples[index] = (isLoud ? 0.5 : 0.001) * sin(2 * Float.pi * 200 * Float(index) / Float(sampleRate))
        }
        return buffer
    }

    @Test func theTapKeepsTheVoiceAlsoAfterAnotherMicrophone() throws {
        let sound = OSAllocatedUnfairLock(initialState: SystemTranscriber.Sound())
        for sampleRate in [48_000.0, 16_000] {
            // Another microphone gets another request, and the same sound.
            let consume = SystemTranscriber.appendingBuffers(
                to: RequestBox(request: SFSpeechAudioBufferRecognitionRequest()), listeningWith: sound
            )
            consume(try buffer(isLoud: false, sampleRate: sampleRate))
            consume(try buffer(isLoud: true, sampleRate: sampleRate))
        }
        let recording = sound.withLock { $0.recording }
        // Twice half a second of voice, with 0.3 seconds before it: 16 bits at 16 kHz.
        #expect(recording.pcm().count == 2 * 2 * 12_800)
        #expect(sound.withLock { $0.lastVoice } != nil)
    }
}
