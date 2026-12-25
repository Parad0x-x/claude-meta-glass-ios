/// The first step that is missing before the app can use the glasses camera (ADR 0059).
public struct CameraProblem: Sendable, Equatable {
    /// The raw value goes to the gateway, which says it in words.
    public enum Step: String, Sendable, Encodable {
        /// The switch in Settings is off.
        case off
        /// Meta's toolkit did not start.
        case setup
        /// Meta AI does not know this app.
        case registration
        /// Meta AI knows the app, but the camera is not allowed, or nobody could check it yet.
        case permission
    }

    public let step: Step
    /// The reason, in the words of Meta's toolkit when it gave one.
    public let detail: String?

    public init(step: Step, detail: String? = nil) {
        self.step = step
        self.detail = detail
    }
}

/// What the app knows about the way to the glasses camera. It needs no toolkit, so its tests run on the PC (ADR 0048).
public struct CameraSetup: Sendable, Equatable {
    public private(set) var isOn: Bool
    public private(set) var isRegistered = false
    private var isRegistering = false
    private var isAllowed = false
    private var toolkitError: String?
    /// Why the last press in Settings did not finish its step.
    private var stepError: String?
    private var checkError: String?
    private var lastCheck = 0
    /// The newest check that got an answer. An older one says nothing any more.
    private var lastAnswer = 0

    public init(isOn: Bool) {
        self.isOn = isOn
    }

    public var problem: CameraProblem? {
        if !isOn { return CameraProblem(step: .off) }
        if let toolkitError { return CameraProblem(step: .setup, detail: toolkitError) }
        if !isRegistered { return CameraProblem(step: .registration, detail: stepError) }
        if !isAllowed { return CameraProblem(step: .permission, detail: stepError ?? checkError) }
        return nil
    }

    /// Nobody could check the permission yet. With an answer, or an earlier step missing, there is nothing to repeat.
    public var needsAnotherCheck: Bool {
        problem?.step == .permission && checkError != nil
    }

    /// Starts from nothing. A check that still runs belongs to the time before the switch.
    public mutating func turn(on isOn: Bool) {
        let checks = lastCheck
        self = CameraSetup(isOn: isOn)
        lastCheck = checks
        lastAnswer = checks
    }

    public mutating func toolkitStarted(error: String?) {
        toolkitError = error
    }

    public mutating func registrationChanged(isRegistered: Bool, isRunning: Bool = false) {
        if isRegistered != self.isRegistered {
            stepError = nil
        }
        if !isRegistered {
            isAllowed = false
            checkError = nil
            lastAnswer = lastCheck
            // Meta reports no error when Developer Mode is off: the registration only ends.
            if isRegistering, !isRunning, stepError == nil {
                stepError = "Meta AI ended the registration and gave no reason."
            }
        }
        self.isRegistered = isRegistered
        isRegistering = isRunning
    }

    /// The user pressed the button of the missing step.
    public mutating func stepStarted() {
        stepError = nil
    }

    public mutating func stepFailed(error: String) {
        stepError = error
    }

    /// Returns the number of the check, for its result.
    public mutating func beginCheck() -> Int {
        lastCheck += 1
        return lastCheck
    }

    public mutating func checkAnswered(_ check: Int, isAllowed: Bool) {
        guard check > lastAnswer else { return }
        lastAnswer = check
        self.isAllowed = isAllowed
        checkError = nil
        if isAllowed { stepError = nil }
    }

    /// A check fails when the glasses are away, for example. That says nothing about the permission, so the last answer stays.
    public mutating func checkFailed(_ check: Int, error: String) {
        guard check > lastAnswer else { return }
        checkError = error
    }

    /// The glasses refused a recording.
    public mutating func permissionRefused() {
        isAllowed = false
    }
}
