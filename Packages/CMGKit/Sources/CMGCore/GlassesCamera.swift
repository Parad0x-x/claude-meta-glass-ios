import Foundation

/// What the gateway wants to see before it can answer (ADR 0053).
public struct LookRequest: Sendable, Equatable {
    public enum Kind: String, Sendable, Codable {
        case photo
        case clip
    }

    public let kind: Kind
    public let duration: Duration

    public init(kind: Kind, duration: Duration) {
        self.kind = kind
        self.duration = duration
    }
}

/// What the camera recorded: an H.265 elementary stream (Annex B) that starts with its parameter sets and a key frame.
public struct CameraRecording: Sendable, Equatable {
    public let hevc: Data
    public let duration: Duration

    public init(hevc: Data, duration: Duration) {
        self.hevc = hevc
        self.duration = duration
    }
}

/// Why the camera gave nothing. The raw value goes to the gateway, which says it in words.
public enum CameraFailure: String, Error, Sendable, CaseIterable {
    case permissionDenied = "permission_denied"
    case notConnected = "not_connected"
    case notWorn = "not_worn"
    case folded
    case hot
    case batteryLow = "battery_low"
    /// The software of the glasses is too old for the camera.
    case updateNeeded = "update_needed"
    case timeout
    case failed
}

/// The camera of the glasses. `CMGGlasses` has the real one.
@MainActor
public protocol GlassesCamera: AnyObject {
    /// The step that is missing, or nil when a question may ask for a look (ADR 0059).
    var problem: CameraProblem? { get }

    /// Starts the camera, records for `duration` from the first complete picture, and stops the camera.
    ///
    /// It returns when the camera is off again, also after a failure or a cancel, or 5 seconds after the stop when the glasses
    /// do not confirm it. It throws a `CameraFailure`, or `CancellationError` soon after the calling task is cancelled.
    /// A cancel after the last picture changes nothing: the recording is complete (ADR 0060).
    /// It has no time limit of its own: the caller cancels it after `duration` and `cameraStartLimit`.
    func record(for duration: Duration) async throws -> CameraRecording

    /// Why the last recording failed, in the words of Meta's toolkit when it gave a reason.
    var recordingError: String? { get }

    /// Returns when the camera is off, or after 10 seconds. The glasses play no sound of the app while the camera runs.
    func waitUntilOff() async

    /// Called with what the glasses say about being worn: at first what they know already, then after every change of their state.
    /// Nil means that they do not know. It works without a recording and without the permission for the camera (ADR 0065).
    var onWorn: (@MainActor (Bool?) -> Void)? { get set }
}

/// How long the camera may take until its first picture. Developers report 2 to 16 seconds, and the link of Meta's toolkit
/// gives up after 30 (ADR 0060).
public let cameraStartLimit = Duration.seconds(30)

extension GlassesCamera {
    /// True when a question may ask for a look: the setting is on, Meta AI knows the app, and the camera is allowed.
    public var isReady: Bool { problem == nil }
}
