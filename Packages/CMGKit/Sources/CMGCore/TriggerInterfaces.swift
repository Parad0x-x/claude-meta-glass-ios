// The triggers of a turn. See "Triggers" in docs/PLAN.md. Every trigger ends in `TurnCoordinator.trigger(from:)`.

/// What started a trigger.
public enum TriggerKind: String, Sendable {
    /// The talk button on the Home screen (T1 in the plan).
    case button
    /// The App Intent, started by the Action Button, a Shortcut or Siri (T2).
    case appIntent
    /// The play/pause button of a headset, for example a tap on the glasses (T3).
    case mediaButton
    /// The spoken phrase "Hey Aternis", heard while armed mode is on.
    case wakePhrase
    /// The user talks while the app speaks the answer (ADR 0052).
    case speech
    /// The command "play". A headset sends it for a tap, or by itself when the user puts it on.
    case playCommand
    /// The command "pause". A headset sends it for a tap, or by itself when the user takes it off.
    case pauseCommand

    /// False for a command that can arrive with no press of the user. Such a command must not start to record (ADR 0041).
    var isAlwaysAPress: Bool {
        switch self {
        case .button, .appIntent, .mediaButton, .wakePhrase, .speech: true
        case .playCommand, .pauseCommand: false
        }
    }
}

/// What the coordinator did with a trigger.
public enum TriggerResult: Sendable, Equatable {
    /// The trigger started a turn, stopped the listening, or interrupted the voice.
    case accepted
    /// The app waits for the answer, so the trigger does nothing (ADR 0032).
    case ignoredWhileThinking
    /// The audio check uses the audio, so no turn can start (ADR 0033).
    case audioInUse
    /// A command that a headset can also send with no tap (ADR 0041), or a wake phrase that asks for nothing (ADR 0049), so
    /// it does nothing.
    case ignoredCommand
}

/// The last trigger and its result, for the Home screen. It shows in the hardware check if a trigger arrived.
public struct TriggerRecord: Sendable, Equatable {
    public let kind: TriggerKind
    public let result: TriggerResult

    public init(kind: TriggerKind, result: TriggerResult) {
        self.kind = kind
        self.result = result
    }
}

/// A trigger outside the app's own screen, such as a media button. `CMGTriggers` has one type per source.
@MainActor
public protocol TriggerSource: AnyObject {
    /// One value per press. Read it in one place only.
    var events: AsyncStream<TriggerKind> { get }

    /// Starts to watch for presses. Does nothing when it watches already.
    func start()

    /// Stops watching. A later `start()` watches again.
    func stop()
}
