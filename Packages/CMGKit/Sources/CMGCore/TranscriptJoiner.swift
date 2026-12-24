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
    /// When the running part last got one more word. A late correction is no speech, so it does not count.
    private var lastNewWords = ContinuousClock.now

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
        let hasPaused = time - lastNewWords >= Self.pause
        // The mark comes with the words of the running part, which may be written in another way then: "two plus two" as "2 + 2".
        let mayStartAgain = isPartOver || (hasPaused && (!endsPart || Set(old).isDisjoint(with: new)))
        if !old.isEmpty, mayStartAgain ? !Self.goesOn(old, new) : new.count * 2 < old.count {
            keepPart()
        }
        if new.count > SpokenText.words(in: part).count || Self.hasNoSpaces(new) {
            lastNewWords = time
        }
        if new != old {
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
    private static func goesOn(_ old: [String], _ new: [String]) -> Bool {
        // The second test is for a last word that grew, and for a language without spaces. "Now" after "No" is a new part.
        (new.count >= old.count && old.filter(new.contains).count * 2 > old.count)
            || ((old.count > 1 || hasNoSpaces(old)) && new.joined().hasPrefix(old.joined()))
    }

    /// True for a sentence in a language that writes no spaces: it looks like one long word.
    private static func hasNoSpaces(_ words: [String]) -> Bool {
        words.count == 1 && !words[0].allSatisfy(\.isASCII)
    }
}
