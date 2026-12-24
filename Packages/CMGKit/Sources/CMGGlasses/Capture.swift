import CMGCore
import CoreGraphics
import Foundation
import MWDATCamera
import MWDATCore
import os

enum CaptureEvent: Sendable {
    case session(DeviceSessionState)
    case stream(StreamState)
    case error(any Error)
    case first(Duration, CGImage?)
    case finished(CameraRecording)
}

/// One session per look. A single event queue also wakes a cancelled caller when DAT is silent.
@MainActor
final class Capture {
    private let session: DeviceSession
    private var camera: Camera?
    private var interruption: CameraFailure?
    private var tokens: [any AnyListenerToken] = []
    private let events = AsyncStream<CaptureEvent>.makeStream()
    private static let config = StreamConfiguration(videoCodec: .hvc1, resolution: .medium, frameRate: 15)

    init(selector: AutoDeviceSelector) throws {
        session = try Wearables.shared.createSession(deviceSelector: selector)
    }

    func interrupt(_ reason: CameraFailure) {
        interruption = reason
        events.continuation.finish()
    }

    func run(for duration: Duration, preview: Bool, first: (Duration, CGImage?) -> Void) async throws -> CameraRecording {
        let start = ContinuousClock.now
        let sink = events.continuation
        tokens.append(session.statePublisher.listen { sink.yield(.session($0)) })
        tokens.append(session.errorPublisher.listen { sink.yield(.error($0)) })
        try session.start()
        for await event in events.stream {
            try Task.checkCancellation()
            if let interruption { throw interruption }
            switch event {
            case .session(.started):
                guard camera == nil else { continue }
                guard let deviceCamera = try session.addCamera(config: Self.config) else { throw CameraFailure.failed }
                camera = deviceCamera
                let stream = deviceCamera.stream
                // Ignore the initial stopped state replayed when subscribing.
                let requested = OSAllocatedUnfairLock(initialState: false)
                tokens.append(stream.statePublisher.listen { state in
                    if state != .stopped || requested.withLock({ $0 }) {
                        sink.yield(.stream(state))
                    }
                })
                tokens.append(stream.errorPublisher.listen { sink.yield(.error($0)) })
                let frames = CameraFrames()
                tokens.append(stream.videoFramePublisher.listen { frame in
                    frames.receive(frame.sampleBuffer, at: start.duration(to: .now), for: duration,
                                   preview: preview, events: sink)
                })
                requested.withLock { $0 = true }
                stream.start()
            case .session(.stopped), .session(.stopping):
                throw CameraFailure.notConnected
            case .session(.paused), .stream(.paused):
                throw CameraFailure.failed
            case .stream(.stopping), .stream(.stopped):
                throw CameraFailure.notConnected
            case .error(let error):
                throw error
            case .first(let elapsed, let image):
                first(elapsed, image)
            case .finished(let result):
                return result
            default:
                continue
            }
        }
        if let interruption { throw interruption }
        throw CancellationError()
    }

    func stop() async -> Bool {
        events.continuation.finish()
        camera?.stop()
        session.stop()
        for token in tokens { Task { await token.cancel() } }
        // A cancelled task's sleep returns immediately. Finish teardown independently.
        return await Task { [camera, session] in
            let deadline = ContinuousClock.now + .seconds(2)
            while session.state != .stopped || (camera?.state ?? .stopped) != .stopped {
                guard ContinuousClock.now < deadline else {
                    // The SDK did not acknowledge shutdown. Reassert it and discard the result.
                    if camera?.state != .stopped { camera?.stop() }
                    if session.state != .stopped { session.stop() }
                    return false
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }.value
    }
}

func cameraFailure(_ error: any Error) -> CameraFailure {
    if let failure = error as? CameraFailure { return failure }
    if let failure = error as? DeviceSessionError {
        switch failure {
        case .noEligibleDevice, .sessionAlreadyStopped, .dwaUnavailable: return .notConnected
        case .deviceNotWorn: return .notWorn
        case .thermalCritical, .thermalEmergency: return .hot
        case .batteryCritical, .peakPowerShutdown: return .batteryLow
        case .notRegistered: return .permissionDenied
        default: return .failed
        }
    }
    if let failure = error as? MWDATCamera.StreamError {
        switch failure {
        case .deviceNotFound, .deviceNotConnected: return .notConnected
        case .permissionDenied, .localNetworkPermissionDenied: return .permissionDenied
        case .hingesClosed: return .folded
        case .thermalHot: return .hot
        case .batteryLow, .peakPowerLimit: return .batteryLow
        case .timeout: return .timeout
        default: return .failed
        }
    }
    return .failed
}
