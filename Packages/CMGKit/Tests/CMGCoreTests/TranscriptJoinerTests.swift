@testable import CMGCore
import Testing

/// Tests of `TranscriptJoiner` with the results that developers report from Apple's recogniser (ADR 0051).
struct TranscriptJoinerTests {
    /// One result of the recogniser: when it came, its text, and if it has the mark of the end of a part.
    private struct Result {
        let seconds: Double
        let text: String
        let endsPart: Bool

        init(_ seconds: Double, _ text: String, endsPart: Bool = false) {
            self.seconds = seconds
            self.text = text
            self.endsPart = endsPart
        }
    }

    /// The text after all results.
    private func join(_ results: Result...) -> String {
        var joiner = TranscriptJoiner()
        let start = ContinuousClock.now
        for result in results {
            _ = joiner.add(result.text, endsPart: result.endsPart, at: start + .seconds(result.seconds))
        }
        return joiner.text
    }

    // MARK: The recogniser starts again after a pause

    @Test func theWordsBeforeAPauseStayWhenTheRecogniserMarksTheEnd() {
        // The order that was measured on macOS 27.3: about 2 s after the words the same text comes again with the mark.
        let text = join(
            Result(1.0, "The bill I'm talking about"),
            Result(1.3, "The bill I'm talking about is"),
            Result(3.2, "The bill I'm talking about is.", endsPart: true),
            Result(4.0, "The"),
            Result(4.4, "The electricity bill")
        )
        #expect(text == "The bill I'm talking about is. The electricity bill")
    }

    @Test func theWordsBeforeAPauseStayWithoutTheMark() {
        // On an iPhone with iOS 27.3 the new part came after 1.2 s with no mark at all.
        #expect(join(Result(1, "I want"), Result(2.3, "the"), Result(2.6, "the project")) == "I want the project")
        #expect(join(Result(1, "Yes"), Result(2.5, "and")) == "Yes and")
    }

    @Test func aMuchShorterTextIsANewPartAlsoWithNoPause() {
        let text = join(Result(1, "I wanted to talk about the project"), Result(1.4, "Where"), Result(1.6, "Where I'm building"))
        #expect(text == "I wanted to talk about the project Where I'm building")
    }

    @Test func aRepeatedMarkIsNotForgotten() {
        // The recogniser sends the same words again, without the mark, before the new part.
        let text = join(
            Result(1, "I want"), Result(1.5, "I want", endsPart: true), Result(1.6, "I want."), Result(1.9, "the project")
        )
        #expect(text == "I want. the project")
    }

    @Test func everyPartOfALongQuestionStays() {
        let text = join(
            Result(1, "First we eat", endsPart: true),
            Result(3, "then"), Result(3.5, "then we walk", endsPart: true),
            Result(6, "and"), Result(6.5, "and then we sleep")
        )
        #expect(text == "First we eat then we walk and then we sleep")
    }

    // MARK: The recogniser only corrects itself

    @Test func aCorrectionReplacesTheWords() {
        #expect(join(Result(1, "I won"), Result(1.2, "I want"), Result(1.5, "I wanted to")) == "I wanted to")
        #expect(join(Result(1, "Some one"), Result(1.2, "Someone")) == "Someone")
        #expect(join(Result(1, "Iowa"), Result(1.3, "I want a")) == "I want a")
    }

    @Test func aRecogniserThatKeepsTheWholeTextIsNotDoubled() {
        // Apple's server does this: after a pause the text goes on, and earlier words may still change.
        #expect(join(Result(1, "What is the"), Result(4, "What is the time")) == "What is the time")
        #expect(join(Result(1, "I want"), Result(4, "I wanted to talk")) == "I wanted to talk")
        #expect(join(Result(1, "Want to talk about"), Result(4, "I want to talk about the bill")) == "I want to talk about the bill")
        // Also when the mark comes.
        #expect(join(Result(1, "What is the", endsPart: true), Result(4, "What is the time")) == "What is the time")
    }

    @Test func punctuationAndCapitalsAreNotNewWords() {
        // The full stop comes in the pause. It must not hide that the recogniser was silent for more than a second.
        #expect(join(Result(1, "i want"), Result(1.9, "I want."), Result(2.3, "the")) == "I want. the")
        #expect(join(Result(1, "Status update"), Result(3, "Status update.", endsPart: true)) == "Status update.")
    }

    @Test func aLanguageWithoutSpacesIsNotDoubled() {
        #expect(join(Result(1, "今日は"), Result(3, "今日は天気")) == "今日は天気")
    }

    // MARK: Edges

    @Test func anEmptyResultTakesNothingBack() {
        // A request that ends sends an empty final text.
        #expect(join(Result(1, "Hello there"), Result(2, "", endsPart: true)) == "Hello there")
        #expect(join(Result(1, "")) == "")
    }

    @Test func aNewRecogniserNeverReplacesTheText() {
        var joiner = TranscriptJoiner()
        let start = ContinuousClock.now
        _ = joiner.add("Tell me about the", endsPart: false, at: start)
        joiner.recogniserStartedAgain()
        // Nothing to keep the second time.
        joiner.recogniserStartedAgain()
        #expect(joiner.text == "Tell me about the")

        // At once, and longer than the first part: only the restart tells that it is new.
        #expect(joiner.add("tell me about the bill", endsPart: false, at: start + .milliseconds(100))
            == "Tell me about the tell me about the bill")
    }
}
