import AVFAudio
@testable import CMGAudio
import CMGCore
import Foundation
import Testing

struct AnswerBufferTests {
    @Test func turnsTheBytesIntoFloatSamples() throws {
        // 0, the largest value, the smallest value, and 256 with the low byte first.
        let buffer = try #require(AVAudioPCMBuffer(answer: Data([0x00, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0x00, 0x01])))

        #expect(buffer.format.sampleRate == 24_000)
        #expect(buffer.format.channelCount == 1)
        #expect(buffer.frameLength == 4)
        let samples = try #require(buffer.floatChannelData?[0])
        #expect((0..<4).map { samples[$0] } == [0, 32_767.0 / 32_768, -1, 256.0 / 32_768])
    }

    /// `Data` can start at another index than 0.
    @Test func readsASliceOfData() throws {
        let slice = Data([0xAA, 0x00, 0x40, 0xAA]).dropFirst()

        let buffer = try #require(AVAudioPCMBuffer(answer: slice))

        #expect(buffer.frameLength == 1)
        #expect(buffer.floatChannelData?[0][0] == 0.5)
    }

    @Test(arguments: [Data(), Data([0x01])])
    func noSampleGivesNoBuffer(pcm: Data) {
        #expect(AVAudioPCMBuffer(answer: pcm) == nil)
    }
}

/// The bookkeeping of the answer in the engine. It needs no audio hardware.
@MainActor
struct AudioEngineControllerAnswerTests {
    @Test func anEngineThatGoesAwayReportsTheLostSound() {
        let controller = AudioEngineController()
        var losses = 0
        controller.onAnswerLost = { losses += 1 }
        controller.pendingAnswers = 2

        controller.stop()

        #expect(losses == 1)
        #expect(controller.pendingAnswers == 0)
    }

    @Test func soundThatWasStoppedIsNotReportedAsLost() {
        let controller = AudioEngineController()
        var losses = 0
        controller.onAnswerLost = { losses += 1 }
        controller.pendingAnswers = 2

        controller.stopAnswer()
        controller.stop()

        #expect(losses == 0)
    }
}
