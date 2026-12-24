/// The times of one question, measured from the start of that question's listening: the trigger for the
/// first question of a turn, and the end of the last answer for a follow-up question (ADR 0023).
/// Milestone 3 shows them on the Home screen, to check the latency goal of the plan.
/// A value is nil until the question has reached that point.
public struct TurnTimings: Sendable, Equatable {
    /// When the question became final: after silence, when the silence wait ended (ADR 0030).
    /// The user stopped speaking 2.2 s earlier, or longer: see `ListeningLimits`.
    public var endOfSpeech: Duration?
    /// When the first text of the answer arrived.
    public var firstText: Duration?
    /// When the first sentence of the answer started to play.
    public var firstSound: Duration?

    /// From the moment the question became final to the first sound of the answer. After silence, the wait
    /// the user feels is 2.2 s longer or more, because the silence wait comes first (ADR 0030, ADR 0051).
    /// It is nil until both times are known.
    public var speechToFirstSound: Duration? {
        guard let endOfSpeech, let firstSound else {
            return nil
        }
        return firstSound - endOfSpeech
    }

    /// The wait for the first text: from the end of the question to the first text of the answer.
    /// It is nil until both times are known.
    public var speechToFirstText: Duration? {
        guard let endOfSpeech, let firstText else {
            return nil
        }
        return firstText - endOfSpeech
    }

    /// The wait for the voice after the first text: from the first text to the first sound.
    /// It is nil until both times are known.
    public var firstTextToFirstSound: Duration? {
        guard let firstText, let firstSound else {
            return nil
        }
        return firstSound - firstText
    }

    public init(endOfSpeech: Duration? = nil, firstText: Duration? = nil, firstSound: Duration? = nil) {
        self.endOfSpeech = endOfSpeech
        self.firstText = firstText
        self.firstSound = firstSound
    }
}
