import CMGCore
import Foundation
import Testing

struct HEVCStreamTests {
    private let sets = [Data([64, 1]), Data([66, 1]), Data([68, 1])]
    private let start = Data([0, 0, 0, 1])

    @Test(arguments: [1, 2, 4])
    func convertsEveryLengthAndFindsAKeyFrameAfterAnotherUnit(size: Int) {
        let length = Data(repeating: 0, count: size - 1) + Data([2])
        for type in 0...31 {
            let picture = Data([UInt8(type << 1), 1])
            let prefix = Data([78, 1])
            let sample = length + prefix + length + picture
            let converted = HEVCStream.annexB(sample, lengthSize: size)
            #expect(converted?.data == start + prefix + start + picture)
            #expect(converted?.isKeyFrame == (16...23).contains(type))
        }
    }

    @Test func dropsAnEntireBrokenSampleEvenAfterAGoodUnit() {
        for sample: [UInt8] in [[], [0], [1, 2], [3, 32, 1], [2, 32, 1, 2, 0]] {
            #expect(HEVCStream.annexB(Data(sample), lengthSize: 1) == nil)
        }
        for size in [-1, 0, 3, 5] {
            #expect(HEVCStream.annexB(Data([2, 32, 1]), lengthSize: size) == nil)
        }
        #expect(HEVCStream.annexB(Data(repeating: 255, count: 4), lengthSize: 4) == nil)
    }

    @Test func aLateSampleNeverShortensTheRecording() {
        var stream = HEVCStream()
        stream.append(Data([2, 38, 1]), lengthSize: 1, parameterSets: sets, at: .seconds(5))
        stream.append(Data([2, 2, 1]), lengthSize: 1, parameterSets: sets, at: .seconds(9))
        stream.append(Data([2, 2, 1]), lengthSize: 1, parameterSets: sets, at: .seconds(6))
        #expect(stream.duration == .seconds(4))
    }

    @Test func startsAtTheFirstCompleteKeyFrameAndRepeatsTheHeaders() {
        var stream = HEVCStream()
        let key = Data([99, 2, 38, 1]).dropFirst()
        let next = Data([2, 2, 1])
        #expect(stream.append(next, lengthSize: 1, parameterSets: sets, at: .zero) == false)
        #expect(stream.append(key, lengthSize: 1, parameterSets: [], at: .seconds(1)) == false)
        #expect(stream.recording == nil)
        #expect(stream.append(key, lengthSize: 1, parameterSets: sets, at: .seconds(2)) == true)
        #expect(stream.append(next, lengthSize: 1, parameterSets: [], at: .seconds(3)) == true)
        #expect(stream.append(key, lengthSize: 1, parameterSets: sets, at: .seconds(4)) == true)
        #expect(stream.append(Data(), lengthSize: 1, parameterSets: sets, at: .seconds(5)) == false)
        let headers = sets.reduce(Data()) { $0 + start + $1 }
        let frame = headers + start + key.dropFirst()
        #expect(stream.recording?.hevc == frame + start + next.dropFirst() + frame)
        #expect(stream.recording?.duration == .seconds(2))
        #expect(stream.duration == .seconds(2))
    }
}
