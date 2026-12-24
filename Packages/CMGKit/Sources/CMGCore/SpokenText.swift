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

    /// The words that the recogniser may write as a number: "one hundred and five dollars" as "$105". "and" is here because it stands
    /// inside numbers.
    private static let numberWords = Set("""
        zero oh one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen \
        twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion and a point half quarter \
        first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth fourteenth fifteenth sixteenth \
        seventeenth eighteenth nineteenth twentieth thirtieth plus minus times divided by over equals percent dollar dollars cent cents \
        euro euros pound pounds degrees o'clock
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// True when the new words are the old ones with the numbers in digits: "remind me at five thirty" and "remind me at 5:30".
    static func differOnlyInNumbers(_ old: [String], _ new: [String]) -> Bool {
        /// The words that stay the same. A sign such as "+" has no letter.
        func withoutNumbers(_ words: [String]) -> [String] {
            words.flatMap { $0.split(separator: "-").map(String.init) }
                .filter { word in !numberWords.contains(word) && !word.contains(where: \.isNumber) && word.contains(where: \.isLetter) }
        }
        return new.contains { $0.contains(where: \.isNumber) } && withoutNumbers(old) == withoutNumbers(new)
            // Numbers alone are two groups, "555" and "1234", unless the old one was in words.
            && (!withoutNumbers(old).isEmpty || old.contains { $0.split(separator: "-").contains { numberWords.contains(String($0)) } })
    }

    // Each list has the words that stand at the end of an unfinished sentence far more often than at the end of a whole one.
    // A word that is wrong here only costs a longer wait. Add a word when the app cuts it off.

    private static let openWords: Set<String> = [
        // Articles and owners.
        "a", "an", "the", "my", "your", "our", "their", "its", "every",
        // Prepositions and conjunctions. "on", "off", "in", "out", "up" and "that" are not here: they often end a request.
        "to", "into", "onto", "between", "during", "without", "until", "via", "per", "against", "among", "by", "as", "than", "of",
        "and", "or", "but", "because", "although", "unless", "whether", "if", "so",
        // Fillers.
        "um", "umm", "uh", "uhh", "uhm", "er", "erm", "hm", "hmm", "basically",
    ]
    private static let openPhrases: Set<String> = [
        "i want", "i wanted", "i need", "i needed", "i mean", "i think", "i guess", "i just", "we want", "we need", "you know",
        "let me", "and then",
    ]
    /// A name must follow, also in a question: "what's the latest on".
    private static let openRequests: Set<String> = ["report on", "update on", "status on", "latest on", "progress on"]
    private static let wholePhrases: Set<String> = ["think so", "hope so", "guess so", "or so", "why so", "do so", "said so"]
    /// "I'm", "it's", "we've": more must come. "don't" and "o'clock" are not here.
    private static let openEndings = ["'m", "'re", "'s", "'ve", "'ll", "'d"]
    /// After a pronoun they can be a whole answer: "yes it is".
    private static let verbs: Set<String> = [
        "is", "are", "am", "was", "were", "be", "been", "being", "has", "have", "had", "does", "did",
        "can", "could", "will", "would", "shall", "should", "might", "must",
    ]
    private static let pronouns: Set<String> = ["i", "you", "he", "she", "it", "we", "they", "there"]
    /// They can end a question: "what are you waiting for".
    private static let prepositions: Set<String> = ["about", "at", "for", "from", "like", "with"]
    private static let questionWords: Set<String> = ["what", "who", "where", "which", "how", "why", "when"]

    /// True when the user probably wants to say more: the text stops in the middle of a sentence. It looks at the last words only.
    /// Only for English. Every other language counts as finished.
    static func soundsUnfinished(_ text: String, locale: String) -> Bool {
        guard locale.lowercased().hasPrefix("en") else {
            return false
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if [",", ":", ";", "-", "\u{2013}", "\u{2014}", "\u{2026}", "..."].contains(where: text.hasSuffix) {
            return true
        }
        let sentence = words(in: String(text.split(whereSeparator: ".?!".contains).last ?? ""))
        guard let last = sentence.last else {
            return false
        }
        let previous = sentence.dropLast().last ?? ""
        let phrase = "\(previous) \(last)"
        if verbs.contains(last) {
            return !pronouns.contains(previous)
        }
        if openWords.contains(last) || openRequests.contains(phrase) || openEndings.contains(where: last.hasSuffix) {
            return !wholePhrases.contains(phrase)
        }
        // The second word counts too: "Hey, what's the weather like".
        let isQuestion = sentence.count > 2 && sentence.prefix(2).contains { questionWords.contains(String($0.prefix(while: \.isLetter))) }
        return !isQuestion && (prepositions.contains(last) || openPhrases.contains(phrase))
    }
}
