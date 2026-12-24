import Foundation

/// Finds the words of the user in what the microphone hears while the app speaks (ADR 0052).
///
/// The glasses should remove the voice of the app from the microphone, but nobody promises it. So words that come from the
/// answer do not count, also when the recogniser wrote them a little wrong.
enum OverheardSpeech {
    struct Finding: Equatable {
        /// The first word of the user, counted in the words between white space.
        let firstWord: Int
        /// How long the words must stay in the text before they interrupt.
        let settle: Duration
    }

    /// One word, or two when the microphone hears the app, can still be a slip of the recogniser.
    static let settleOneWord = Duration.milliseconds(700)
    static let settleWords = Duration.milliseconds(300)
    static let settleOverEcho = Duration.milliseconds(500)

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

    /// Nil when nothing in `heard` is sure to come from the user.
    static func find(in heard: String, answer: String) -> Finding? {
        let all = heard.split(whereSeparator: \.isWhitespace).map(letters)
        let offset = max(0, all.count - window)
        let words = Array(all[offset...])
        let spoken = answer.split(whereSeparator: \.isWhitespace).map(letters).filter { !$0.isEmpty }
        guard !isPart(words.filter { !$0.isEmpty }, of: spoken) else {
            return nil
        }
        let own: Range<Int>
        let echoEnd = endOfEcho(in: words, spoken: spoken)
        if let echoEnd {
            // Words that are also in the answer may be the end of the echo.
            let isNew = { (word: String) in !spoken.contains { isSame($0, word) } }
            guard let first = (echoEnd..<words.count).first(where: { isWord(words[$0]) && isNew(words[$0]) }) else {
                return nil
            }
            own = first..<words.count
            guard words[own].filter({ isWord($0) && isNew($0) }).count > 1 || asksNothing(words[own].joined(separator: " ")) else {
                return nil
            }
        } else {
            guard let first = words.firstIndex(where: isWord) else {
                return nil
            }
            own = first..<words.count
        }
        let isOneWord = words[own].filter(isWord).count == 1
        return Finding(firstWord: offset + own.lowerBound, settle: isOneWord ? settleOneWord : echoEnd == nil ? settleWords : settleOverEcho)
    }

    /// True for "stop", "hold on a second" or "Hey Aternis": the user wants silence, or to ask in a moment.
    static func asksNothing(_ text: String) -> Bool {
        let name = WakePhrase.textAfter(in: text)
        let rest = SpokenText.words(in: name ?? text).filter { !fillers.contains($0) }
        return rest.allSatisfy { hushWords.contains($0) || aroundHush.contains($0) } && (rest.isEmpty ? name != nil : rest.contains(where: hushWords.contains))
    }

    private static func letters(_ word: Substring) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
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
            let following = String(answer[(match.endInAnswer - (next == last ? covered : 0))...].prefix(left.count))
            guard next < words.count, WakePhrase.distance(left, following) * 2 > left.count else {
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
