import Foundation

/// Collects the compressed pictures of one look, starting with the first key frame (ADR 0053).
public struct HEVCStream: Sendable {
    private static let startCode = Data([0, 0, 0, 1])
    private var bytes = Data()
    private var firstTime: Duration?
    public private(set) var duration: Duration = .zero

    public init() {}

    public var recording: CameraRecording? {
        firstTime == nil ? nil : CameraRecording(hevc: bytes, duration: duration)
    }

    /// Replace each big-endian length with a start code. A bad length anywhere loses the whole sample.
    public static func annexB(_ sample: Data, lengthSize: Int) -> (data: Data, isKeyFrame: Bool)? {
        guard !sample.isEmpty, lengthSize == 1 || lengthSize == 2 || lengthSize == 4 else {
            return nil
        }
        var remaining = sample
        var data = Data()
        var isKeyFrame = false
        while !remaining.isEmpty {
            guard remaining.count >= lengthSize else { return nil }
            let length = remaining.prefix(lengthSize).reduce(0) { ($0 << 8) | Int($1) }
            remaining = remaining.dropFirst(lengthSize)
            // Every HEVC unit has a two-byte header. Types 16 to 23 are random access pictures (IRAP).
            guard length >= 2, length <= remaining.count, let first = remaining.first else { return nil }
            if (16...23).contains((first >> 1) & 63) {
                isKeyFrame = true
            }
            data.append(startCode)
            data.append(remaining.prefix(length))
            remaining = remaining.dropFirst(length)
        }
        return (data, isKeyFrame)
    }

    /// Give the raw parameter sets without lengths or start codes, and a time on one clock throughout.
    /// Returns true when the picture was kept. Duration starts at the first picture kept.
    @discardableResult
    public mutating func append(_ sample: Data, lengthSize: Int, parameterSets: [Data], at time: Duration) -> Bool {
        guard let frame = Self.annexB(sample, lengthSize: lengthSize) else { return false }
        if frame.isKeyFrame {
            var headers = Data()
            for type in 32...34 { // VPS, SPS, PPS
                let sets = parameterSets.filter { $0.count >= 2 && Int(($0[$0.startIndex] >> 1) & 63) == type }
                guard !sets.isEmpty else { return false }
                for set in sets {
                    headers.append(Self.startCode)
                    headers.append(set)
                }
            }
            bytes.append(headers)
            if firstTime == nil {
                firstTime = time
            }
        }
        guard let firstTime else { return false }
        bytes.append(frame.data)
        duration = max(duration, time - firstTime)
        return true
    }
}
