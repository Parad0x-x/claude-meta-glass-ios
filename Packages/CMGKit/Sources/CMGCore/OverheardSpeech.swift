import Foundation

/// Finds the words of the user in what the microphone hears while the app speaks (ADR 0052).
///
/// The glasses should remove the voice of the app from the microphone, but nobody promises it. So words that come from the
/// answer do not count, also when the recogniser wrote them a little wrong.
enum OverheardSpeech {
    /// What the app knows about the microphone. It learns that while it speaks.
    enum Echo {
        case unknown
        /// The app spoke for a while and nothing was heard: the glasses remove its voice. Every word is from the user, also
        /// a word of the answer: "the landing page" after "the landing page or the website?".
        case none
        /// The microphone heard the app.
        case heard
    }

    struct Finding: Equatable {
        /// The first word of the user, counted in the words between white space.
        let firstWord: Int
        /// How long the words must stay in the text before they interrupt.
        let settle: Duration
    }

    /// One word can still be a slip of the recogniser. While the microphone hears the app, or may hear it, the first words are often
    /// wrong, and are right a moment later: measured with the voice of the PC, quiet and with noise (ADR 0052).
    static let settleOneWord = Duration.milliseconds(700)
    static let settleWords = Duration.milliseconds(300)
    static let settleInDoubt = Duration.milliseconds(1_000)
    /// The voice of the app is in the text by then, if the microphone hears it.
    static let echoComesWithin = Duration.milliseconds(2_500)

    /// Only the end of a long text can be new.
    private static let window = 40
    private static let fillers: Set<String> = [
        "um", "umm", "uh", "uhh", "uhm", "er", "erm", "hm", "hmm", "mm", "mmm", "mhm", "ah", "oh", "huh",
    ]
    /// They only ask for silence. One of them must be there, and the others may stand around it.
    private static let hushWords: Set<String> = ["stop", "wait", "hold", "hang", "quiet", "shush", "shut", "enough", "pause"]
    private static let aroundHush: Set<String> = [
        "on", "up", "be", "it", "a", "one", "second", "sec", "minute", "moment", "just", "please", "now", "okay", "ok", "that's",
        "talking", "there", "no", "hey",
    ]

    /// After "stop" they belong to the question: "wait, no meeting on Friday".
    private static let beginsQuestion: Set<String> = ["no", "that's", "there"]

    /// Nil when nothing in `heard` is sure to come from the user.
    static func find(in heard: String, answer: String, echo: Echo = .unknown) -> Finding? {
        let raw = heard.split(whereSeparator: \.isWhitespace)
        let offset = max(0, raw.count - window)
        let words = tokens(raw[offset...])
        let spoken = tokens(answer.split(whereSeparator: \.isWhitespace)[...]).filter { !$0.isEmpty }
        // "Stop" can be a word of the answer too.
        guard echo == .none || !isPart(words.filter { !$0.isEmpty }, of: spoken) || (echo == .unknown && asksNothing(heard)) else {
            return nil
        }
        let echoEnd = echo == .none ? nil : endOfEcho(in: words, spoken: spoken) ?? (echo == .heard ? 0 : nil)
        guard let first = ((echoEnd ?? 0) ..< words.count).first(where: { isWord(words[$0]) }) else {
            return nil
        }
        let own = words[first...].filter(isWord)
        if echo == .none || asksNothing(raw[(offset + first)...].joined(separator: " ")) {
            return Finding(firstWord: offset + first, settle: own.count == 1 ? settleOneWord : settleWords)
        }
        // Words that are also in the answer may be the end of the echo, and one or two wrong words of it are common.
        let new = own.filter { word in !spoken.contains { isSame($0, word) } }.count
        guard new > (echo == .heard || echoEnd != nil ? 2 : 0) || (new > 0 && own.count > 2) else {
            return nil
        }
        return Finding(firstWord: offset + first, settle: settleInDoubt)
    }

    /// What a text over an answer tells about the microphone.
    static func learn(from heard: String, answer: String, before: Echo) -> Echo {
        let words = tokens(heard.split(whereSeparator: \.isWhitespace)[...]).filter { !$0.isEmpty }
        let spoken = tokens(answer.split(whereSeparator: \.isWhitespace)[...]).filter { !$0.isEmpty }
        // The user can repeat a few words of the answer, but not many.
        let isEcho = isPart(words, of: spoken) || (before != .none && endOfEcho(in: words, spoken: spoken) != nil)
        return isEcho && words.count > (before == .none ? 4 : 2) ? .heard : before
    }

    /// True for "stop", "hold on a second" or "Hey Aternis": the user wants silence, or to ask in a moment.
    static func asksNothing(_ text: String) -> Bool {
        let name = WakePhrase.textAfter(in: text)
        let rest = SpokenText.words(in: name ?? text).filter { !fillers.contains($0) }
        return rest.allSatisfy { hushWords.contains($0) || aroundHush.contains($0) } && (rest.isEmpty ? name != nil : rest.contains(where: hushWords.contains))
    }

    /// The question after "stop" or "hold on a second".
    static func question(after hush: String) -> String {
        let words = (WakePhrase.textAfter(in: hush) ?? hush).split(whereSeparator: \.isWhitespace)
        let start = words.prefix { word in
            SpokenText.words(in: String(word)).allSatisfy { hushWords.contains($0) || aroundHush.contains($0) || fillers.contains($0) }
        }
        let hushEnd = start.lastIndex { SpokenText.words(in: String($0)).contains(where: hushWords.contains) }.map { $0 + 1 } ?? 0
        return words[hushEnd...].drop { word in
            SpokenText.words(in: String(word)).allSatisfy { (aroundHush.contains($0) && !beginsQuestion.contains($0)) || fillers.contains($0) }
        }.joined(separator: " ")
    }

    /// The letters of every word. A number is "#", because the recogniser writes "5:30" or "five thirty". The other words of the same
    /// number are empty, so every word keeps its index.
    private static func tokens(_ words: ArraySlice<Substring>) -> [String] {
        var isInNumber = false
        return words.map { word in
            let letters = word.lowercased().filter { $0.isLetter || $0.isNumber }
            // "Oh" is a number word too, but alone it is only a sound.
            let isNumber = letters.contains(where: \.isNumber) || (SpokenText.numberWords.contains(letters) && !fillers.contains(letters))
            defer {
                isInNumber = isNumber
            }
            return isNumber ? (isInNumber ? "" : "#") : letters
        }
    }

    private static func isWord(_ word: String) -> Bool {
        !word.isEmpty && !fillers.contains(word)
    }

    private static func isSame(_ a: String, _ b: String) -> Bool {
        a == b || (min(a.count, b.count) > 3 && abs(a.count - b.count) < 2 && WakePhrase.distance(a, b) < 2)
    }

    /// True when all words stand in the answer one after the other. The last one may still grow.
    private static func isPart(_ words: [String], of spoken: [String]) -> Bool {
        guard let last = words.last else {
            return true
        }
        return spoken.indices.contains { start in
            start + words.count <= spoken.count
                && spoken[start ..< start + words.count - 1].elementsEqual(words.dropLast())
                && (words.count == 1 ? spoken[start] == last : spoken[start + words.count - 1].hasPrefix(last))
        }
    }

    /// The index of the first word after the voice of the app, or nil when the microphone does not hear the app.
    private static func endOfEcho(in words: [String], spoken: [String]) -> Int? {
        let answer = Array(spoken.joined())
        var end: Int?
        while true {
            let start = end ?? 0
            /// For every letter, the index of its word.
            let owners = words.indices[start...].flatMap { index in words[index].map { _ in index } }
            let text = words[start...].flatMap { Array($0) }
            // So many letters are the same as in the answer only when they come from it. A short text must be the same nearly whole.
            guard let match = longestMatch(of: text, in: answer), match.score * 4 >= min(text.count, 12) * 3, match.score > 5 else {
                return end
            }
            let first = owners[match.range.lowerBound]
            // The app speaks first. A match after other words is the user, who repeats a part of the answer.
            guard end != nil || first < 2 || match.range.count * 5 >= text.count * 3 else {
                return nil
            }
            let last = owners[match.range.upperBound - 1]
            // The next letters can be the same by chance, so the last word must match nearly whole.
            let covered = owners[match.range].filter { $0 == last }.count
            let next = covered * 3 > words[last].count * 2 ? last + 1 : last
            guard next > start else {
                return end
            }
            end = next
            // What comes next in the answer, and looks like it, is still the app: "this same" for "the Seine".
            let left = words[next...].joined()
            let following = String(answer[max(0, match.endInAnswer - (next == last ? covered : 0))...].prefix(left.count))
            guard next < words.count, WakePhrase.distance(left, following) * 2 > left.count
                || (left != following && asksNothing(words[next...].joined(separator: " "))) else {
                return words.count
            }
        }
    }

    /// The part of `text` that is most like a part of `answer` (Smith-Waterman): one point for each letter that is the same, one
    /// less for each letter that is wrong, missing or too much.
    private static func longestMatch(of text: [Character], in answer: [Character]) -> (range: Range<Int>, endInAnswer: Int, score: Int)? {
        var best: (range: Range<Int>, endInAnswer: Int, score: Int)?
        /// The score of the best match that ends here, and where it starts in `text`.
        var above = Array(repeating: (score: 0, start: 0), count: answer.count + 1)
        for (row, letter) in text.enumerated() {
            var line = [(score: 0, start: row + 1)]
            line.reserveCapacity(answer.count + 1)
            for column in answer.indices {
                let diagonal = above[column]
                var cell = (score: diagonal.score + (letter == answer[column] ? 1 : -1), start: diagonal.score == 0 ? row : diagonal.start)
                if above[column + 1].score - 1 > cell.score {
                    cell = (above[column + 1].score - 1, above[column + 1].start)
                }
                if line[column].score - 1 > cell.score {
                    cell = (line[column].score - 1, line[column].start)
                }
                line.append(cell.score > 0 ? cell : (0, row + 1))
                if cell.score > best?.score ?? 0 {
                    best = (cell.start ..< row + 1, column + 1, cell.score)
                }
            }
            above = line
        }
        return best
    }
}
