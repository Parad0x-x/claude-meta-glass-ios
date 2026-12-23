import Foundation

/// Finds "Hey Aternis" in what the speech recogniser heard. The recogniser rarely spells the made-up name right:
/// it writes "Artemis", "Eternus", "Adderness" or "a turn is". So a close word after "hey" counts, and the name alone
/// counts only when it is spelled almost right.
public enum WakePhrase {
    static let name = "aternis"
    private static let leads: Set<String> = ["hey", "hi", "ok", "okay"]

    /// True when `text` holds the wake phrase anywhere.
    public static func isHeard(in text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        for index in words.indices {
            if distance(words[index], name) <= 1 {
                return true
            }
            guard index > 0, leads.contains(words[index - 1]) else {
                continue
            }
            // "a turn is": a short first word may be the start of a name split in two or three.
            for count in 1 ... 3 {
                guard index + count <= words.count, count == 1 || words[index].count <= 2 else {
                    break
                }
                if isClose(words[index ..< index + count].joined()) {
                    return true
                }
            }
        }
        return false
    }

    /// A word that starts like the name, is about as long, and sounds like it.
    static func isClose(_ word: String) -> Bool {
        guard let first = word.first, first == "a" || first == "e", abs(word.count - name.count) <= 2 else {
            return false
        }
        return distance(word, name) <= 3 || skeleton(word) == skeleton(name)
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
