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

    @Test func aLateCorrectionDoesNotHideThePause() {
        let text = join(Result(1, "I won"), Result(1.9, "I want"), Result(2.6, "the"), Result(2.9, "the project"))
        #expect(text == "I want the project")
    }

    @Test func aShortAnswerStaysWhenTheNextWordStartsLikeIt() {
        #expect(join(Result(1, "No.", endsPart: true), Result(2, "Now"), Result(2.3, "Now open the deck")) == "No. Now open the deck")
        #expect(join(Result(1, "No"), Result(2.4, "Now"), Result(2.6, "Now open the deck")) == "No Now open the deck")
    }

    @Test func otherWordsThatComeWithTheMarkAreANewPart() {
        #expect(join(Result(1, "Yes"), Result(3, "Open the deck.", endsPart: true)) == "Yes Open the deck.")
        #expect(join(Result(1, "What is the weather in Austin"), Result(3.4, "And the time in Tokyo.", endsPart: true))
            == "What is the weather in Austin And the time in Tokyo.")
        #expect(join(Result(1, "Open the deck"), Result(3, "Close the report.", endsPart: true)) == "Open the deck Close the report.")
        #expect(join(Result(1, "Remind me at"), Result(3, "5:30.", endsPart: true)) == "Remind me at 5:30.")
        #expect(join(Result(1, "555"), Result(2.6, "1234.", endsPart: true)) == "555 1234.")
        // The mark ends a number too.
        #expect(join(Result(1, "3"), Result(2.2, "3.", endsPart: true), Result(2.6, "30"), Result(3.2, "30 minutes timer")) == "3. 30 minutes timer")
    }

    // MARK: The recogniser only corrects itself

    @Test func wordsWrittenInAnotherWayWithTheMarkAreNotDoubled() {
        #expect(join(Result(1, "What is two plus two"), Result(3, "What is 2 + 2?", endsPart: true)) == "What is 2 + 2?")
        #expect(join(Result(1, "Remind me at five thirty"), Result(3, "Remind me at 5:30.", endsPart: true)) == "Remind me at 5:30.")
        for (words, digits) in [
            ("Two plus two", "2 + 2."), ("Five thirty", "5:30."), ("Twenty-five", "25."), ("Set it to one hundred and twenty five thousand", "Set it to 125,000."),
            ("What is one hundred twenty five times three hundred and forty two", "What is 125 × 342?"), ("It costs five dollars", "It costs $5."),
            ("The party is on December twenty fifth", "The party is on December 25th."),
        ] {
            #expect(join(Result(1, words), Result(3, digits, endsPart: true)) == digits)
        }
        // A number that was misheard.
        #expect(join(Result(1, "Pay 15"), Result(2.4, "Pay 50.", endsPart: true)) == "Pay 50.")
        // And the next part is still a new one.
        #expect(join(Result(1, "Remind me at five thirty"), Result(3, "Remind me at 5:30.", endsPart: true), Result(3.5, "to"), Result(3.8, "to call"))
            == "Remind me at 5:30. to call")
    }

    @Test func aCorrectionReplacesTheWords() {
        #expect(join(Result(1, "I won"), Result(1.2, "I want"), Result(1.5, "I wanted to")) == "I wanted to")
        #expect(join(Result(1, "Some one"), Result(1.2, "Someone")) == "Someone")
        #expect(join(Result(1, "Iowa"), Result(1.3, "I want a")) == "I want a")
    }

    @Test func aLastWordThatGrowsForMoreThanASecondIsNotDoubled() {
        #expect(join(Result(1, "20"), Result(1.4, "25"), Result(2, "25,000")) == "25,000")
        #expect(join(Result(1, "My number is"), Result(3, "5"), Result(3.3, "55"), Result(3.6, "555"), Result(4, "5551"), Result(4.6, "555-1234"))
            == "My number is 555-1234")
        #expect(join(Result(1, "Pay 100"), Result(1.5, "Pay 120"), Result(2, "Pay 125"), Result(2.5, "Pay $125.50")) == "Pay $125.50")
        #expect(join(Result(1, "Email Nick"), Result(1.6, "Email Nikki"), Result(2.1, "Email Nikhil")) == "Email Nikhil")
        // A number alone, with a pause between its groups.
        #expect(join(Result(1, "5"), Result(1.3, "55"), Result(1.6, "555"), Result(2.9, "5551"), Result(3.3, "555-1234")) == "555-1234")
        #expect(join(Result(1, "98454"), Result(2.4, "984-546")) == "984-546")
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
        #expect(join(Result(1, "今日は"), Result(1.8, "今日は天気"), Result(2.4, "今日は電気が")) == "今日は電気が")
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
