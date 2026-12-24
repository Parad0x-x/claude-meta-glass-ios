import Foundation

/// Finds "Hey Aternis" in what the speech recogniser heard. The recogniser rarely spells the made-up name right:
/// it writes "Artemis", "Eternus", "Adderness" or "a turn is". So a close word after "hey" counts, and the name alone
/// counts only when it is spelled almost right.
public enum WakePhrase {
    static let name = "aternis"
    private static let leads: Set<String> = ["hey", "hi", "ok", "okay"]
    /// Other words Apple's recogniser writes for the name. "turnus" is "turn us". They count only after "hey" or "hi", or
    /// two in a row: Apple also writes "attorney attorney" for the whole phrase. Alone they are ordinary words.
    /// Add a spelling here when the Home screen shows one that was missed.
    private static let misheard: Set<String> = ["artemis", "attorney", "attorneys", "tennis", "turner", "turners", "turnus"]

    /// True when `text` holds the wake phrase anywhere.
    public static func isHeard(in text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        for index in words.indices {
            if distance(words[index], name) <= 1 {
                return true
            }
            guard index > 0 else {
                continue
            }
            if misheard.contains(words[index - 1]), misheard.contains(words[index]) {
                return true
            }
            guard leads.contains(words[index - 1]) else {
                continue
            }
            // "a turn is": a short first word may be the start of a name split in two or three.
            for count in 1 ... 3 {
                guard index + count <= words.count else {
                    break
                }
                let joined = words[index ..< index + count].joined()
                if words[index - 1].hasPrefix("h"), misheard.contains(joined) {
                    return true
                }
                guard count == 1 || words[index].count <= 2 else {
                    break
                }
                if isClose(joined, isOneWord: count == 1) {
                    return true
                }
            }
        }
        return false
    }

    /// The words after the wake phrase when `text` starts with it, or else nil. They are empty when nothing follows.
    static func textAfter(in text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        let first = words.first.map { $0.lowercased().filter(\.isLetter) } ?? ""
        // "Hey a turn is" has four words. "What is Aternis" does not start with the phrase.
        guard let end = (1 ... 4).first(where: { $0 <= words.count && isHeard(in: words[..<$0].joined(separator: " ")) }),
              end == 1 || leads.contains(first) || misheard.contains(first) else {
            return nil
        }
        return words[end...].joined(separator: " ")
    }

    /// A word that starts like the name, is about as long, and sounds like it.
    /// A name split in words must be spelled closer: "a train is" has the same consonants.
    static func isClose(_ word: String, isOneWord: Bool) -> Bool {
        guard let first = word.first, first == "a" || first == "e", abs(word.count - name.count) <= 2 else {
            return false
        }
        return distance(word, name) <= 2 || (isOneWord && skeleton(word) == skeleton(name))
    }

    /// The consonants with d read as t and repeats collapsed: "adderness" and "adornous" both give "trns".
    static func skeleton(_ word: String) -> String {
        var out = ""
        for character in word where !"aeiouy".contains(character) {
            let consonant: Character = character == "d" ? "t" : character
            if out.last != consonant {
                out.append(consonant)
            }
        }
        return out
    }

    /// The edit distance (Levenshtein) between two words.
    static func distance(_ a: String, _ b: String) -> Int {
        let b = Array(b)
        var previous = Array(0 ... b.count)
        for (i, ca) in a.enumerated() {
            var current = [i + 1]
            for (j, cb) in b.enumerated() {
                current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (ca == cb ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }
}
