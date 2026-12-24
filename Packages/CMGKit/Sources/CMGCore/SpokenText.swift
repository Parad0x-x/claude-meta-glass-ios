import Foundation

/// Rules about the text that the speech recogniser writes (ADR 0051).
enum SpokenText {
    /// The words in lower case, without the punctuation around them. The recogniser adds punctuation and capitals while the
    /// user is silent, so only the words tell if the user said something new.
    static func words(in text: String) -> [String] {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }
}
