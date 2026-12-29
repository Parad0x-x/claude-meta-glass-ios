/// A word that Apple's recogniser may not know, such as "hamartia" or the name of a project. The gateway has the list (ADR 0069).
public struct UncommonWord: Sendable, Hashable, Decodable {
    /// As it is written in a question.
    public let text: String
    /// The ways to say it, in Apple's phonemes for American English.
    public let sounds: [String]

    public init(text: String, sounds: [String]) {
        self.text = text
        self.sounds = sounds
    }
}
