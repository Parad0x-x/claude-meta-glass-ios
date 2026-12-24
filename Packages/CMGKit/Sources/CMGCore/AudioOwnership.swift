import Observation

/// Says which part of the app uses the audio session and the audio engine now (ADR 0033).
///
/// The audio check and voice (a turn, or armed mode) cannot share them: a turn would release a session that the
/// audio check holds, and both tap the microphone input. The talk button is off while the audio check runs,
/// but a trigger such as the App Intent does not use the button. So the rule is here, where every trigger meets it.
///
/// `InputBusTap` in `CMGAudio` guards the microphone tap itself (ADR 0028). This class guards the whole use.
@MainActor
@Observable
public final class AudioOwnership {
    public enum Owner: Sendable, Equatable {
        /// The Settings camera test silences the glasses speakers (ADR 0054).
        case cameraCheck
        /// The test that records and plays back, or the session that the user holds active on the Home screen.
        case audioCheck
        /// A turn that runs, or armed mode.
        case voice
    }

    /// Who uses the audio now. Nil when it is free.
    public private(set) var owner: Owner?

    public init() {}

    /// Takes the audio for `newOwner`. Returns true when it was free, and also when `newOwner` has it already.
    @discardableResult
    public func claim(_ newOwner: Owner) -> Bool {
        guard owner == nil || owner == newOwner else {
            return false
        }
        owner = newOwner
        return true
    }

    /// Gives the audio back. Does nothing when `oldOwner` does not have it.
    public func release(_ oldOwner: Owner) {
        if owner == oldOwner {
            owner = nil
        }
    }
}
