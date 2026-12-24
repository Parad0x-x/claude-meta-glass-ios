import CMGCore
import CoreGraphics
import CoreMedia
import Foundation
import VideoToolbox
import os

/// Called on DAT's delivery thread. Neither the frame nor its buffers escape.
struct CameraFrames: Sendable {
    private let collector = OSAllocatedUnfairLock(initialState: HEVCStream())

    func receive(_ buffer: CMSampleBuffer, at elapsed: Duration, for duration: Duration,
                 preview: Bool, events: AsyncStream<CaptureEvent>.Continuation) {
        guard let sample = Sample(buffer) else { return }
        let isFirst = collector.withLock { stream in
            let first = stream.recording == nil
            guard stream.duration < duration,
                  stream.append(sample.data, lengthSize: sample.lengthSize, parameterSets: sample.sets, at: elapsed)
            else { return false }
            if stream.duration >= duration, let result = stream.recording {
                events.yield(.finished(result))
            }
            return first
        }
        if isFirst {
            events.yield(.first(elapsed, preview ? decode(buffer) : nil))
        }
    }

    // Only the Settings check needs a decoder. Empty flags make the callback synchronous.
    private func decode(_ buffer: CMSampleBuffer) -> CGImage? {
        guard let format = CMSampleBufferGetFormatDescription(buffer) else { return nil }
        // Software decoding also works while the phone is locked. iOS takes the hardware decoder away then.
        let software = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary
        var decoder: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: nil, formatDescription: format, decoderSpecification: software,
            imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder
        ) == 0, let decoder else { return nil }
        defer { VTDecompressionSessionInvalidate(decoder) }
        let output = OSAllocatedUnfairLock<CGImage?>(initialState: nil)
        let status = VTDecompressionSessionDecodeFrame(
            decoder, sampleBuffer: buffer, flags: [], infoFlagsOut: nil
        ) { status, _, pixels, _, _ in
            guard status == 0, let pixels else { return }
            var image: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == 0, let image {
                output.withLock { $0 = image }
            }
        }
        return status == 0 ? output.withLock { $0 } : nil
    }
}

private struct Sample {
    let data: Data
    let lengthSize: Int
    let sets: [Data]

    init?(_ buffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(buffer),
              let format = CMSampleBufferGetFormatDescription(buffer) else { return nil }
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0 else { return nil }
        var bytes = Data(count: size)
        let copied = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let address = raw.baseAddress else { return false }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: address) == 0
        }
        guard copied else { return nil }
        var headers: [Data] = []
        var count = 0
        var width: Int32 = 0
        repeat {
            var pointer: UnsafePointer<UInt8>?
            var length = 0
            guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                format, parameterSetIndex: headers.count, parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &length, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &width
            ) == 0, let pointer, length > 0 else { return nil }
            headers.append(Data(bytes: pointer, count: length))
        } while headers.count < count
        data = bytes
        lengthSize = Int(width)
        sets = headers
    }
}
