/// The states of one conversation turn. Only one turn runs at a time.
///
/// `TurnCoordinator` (Milestone 3) moves between these states.
/// The allowed moves are in the "Turn state machine" table in docs/PLAN.md.
public enum TurnState: String, Sendable, CaseIterable {
    /// No turn runs. The app waits for a trigger.
    case idle
    /// The app records and transcribes the user's speech.
    case listening
    /// The question is sent. The app waits for the first sentence of the answer.
    case thinking
    /// The glasses camera is recording a photo or clip, or the watch measures (ADR 0064). A press cancels it (ADR 0056).
    case capturing
    /// The app speaks the answer in the glasses.
    case speaking
}
