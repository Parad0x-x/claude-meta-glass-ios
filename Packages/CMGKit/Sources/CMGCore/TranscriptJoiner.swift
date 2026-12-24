/// Makes one text of a question that the recogniser hears in parts (ADR 0051).
///
/// After a pause Apple's recogniser on the phone starts its text again from nothing, often without a sign. The same happens when a
/// new recognition takes over. The words from before must stay. A result can also correct the words of the running part, and
/// then nothing may be there twice. When both are possible, a word too many is better than a lost sentence.
public struct TranscriptJoiner: Sendable {
    /// The parts that are over.
    private var kept = ""
    /// The part that can still change.
    private var part = ""
    /// The recogniser marked the running part as over.
    private var isPartOver = false
    /// When the words of the running part last changed.
    private var lastChange = ContinuousClock.now
    /// When the running part last got one more word.
    private var lastNewWord = ContinuousClock.now

    /// The recogniser starts again after a pause of 1 to 2 seconds, as developers report.
    private static let pause = Duration.seconds(1)

    public init() {}

    /// The whole question so far.
    public var text: String {
        kept.isEmpty || part.isEmpty ? kept + part : "\(kept) \(part)"
    }

    /// Takes the next result of the recogniser and returns the whole question so far.
    ///
    /// - Parameter endsPart: True when the recogniser marked the words as complete.
    public mutating func add(_ result: String, endsPart: Bool, at time: ContinuousClock.Instant) -> String {
        let old = SpokenText.words(in: part)
        let new = SpokenText.words(in: result)
        // An empty result takes nothing back.
        guard !new.isEmpty else {
            isPartOver = isPartOver || endsPart
            return text
        }
        // Fewer words are a new part or a late correction, and the correction must not hide the pause before a new part. With as many
        // words the last one may still grow: "555", "555-1234".
        let lastSpeech = new.count < old.count ? lastNewWord : lastChange
        let mayStartAgain = isPartOver || time - lastSpeech >= Self.pause
        // The mark can come with the same words in another writing: "two plus two" as "2 + 2".
        let isRewritten = endsPart && !isPartOver && SpokenText.differOnlyInNumbers(old, new)
        if !old.isEmpty, !isRewritten, mayStartAgain ? !Self.goesOn(old, new, afterMark: isPartOver) : new.count * 2 < old.count {
            keepPart()
        }
        if new.count > SpokenText.words(in: part).count {
            lastNewWord = time
        }
        if new != old {
            lastChange = time
            isPartOver = false
        }
        part = result
        isPartOver = isPartOver || endsPart
        return text
    }

    /// A new recognition takes over, so its first result is always a new part.
    public mutating func recogniserStartedAgain() {
        keepPart()
        isPartOver = false
    }

    private mutating func keepPart() {
        kept = text
        part = ""
    }

    /// True when the new words are the old ones, corrected or with more words after them. A new part starts with a word or two.
    private static func goesOn(_ old: [String], _ new: [String], afterMark: Bool) -> Bool {
        // The second test is for a last word that grew, and for a language without spaces. "Now" after "No" is a new part.
        (new.count >= old.count && old.filter(new.contains).count * 2 > old.count)
            || ((old.count > 1 || hasNoSpaces(old) || (!afterMark && old[0].contains(where: \.isNumber))) && letters(new).hasPrefix(letters(old)))
    }

    /// Without the signs, because the recogniser moves them: "98454" and "984-546".
    private static func letters(_ words: [String]) -> String {
        words.joined().filter { $0.isLetter || $0.isNumber }
    }

    /// True for a sentence in a language that writes no spaces: it looks like one long word.
    private static func hasNoSpaces(_ words: [String]) -> Bool {
        words.count == 1 && !words[0].allSatisfy(\.isASCII)
    }
}
