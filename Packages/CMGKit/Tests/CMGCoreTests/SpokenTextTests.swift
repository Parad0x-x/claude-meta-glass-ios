@testable import CMGCore
import Testing

struct SpokenTextTests {
    @Test(arguments: [
        // What the owner said when the app sent the question too early.
        "Yeah, the bill I'm talking about is",
        "I want",
        "I wanted to talk about the project where I'm building the extension so that we get less drop when I'm",
        // Apple also writes a full stop, a question mark or a curly apostrophe that does not belong there.
        "I want.", "Is it the?", "I think that’s", "And then I’m.",
        // Articles, prepositions, conjunctions, verbs.
        "open the", "send it to", "remind me about", "it is between", "I went there because", "coffee or", "and", "the status is",
        "the people who are", "the thing that would",
        // The name of the project is still to come.
        "What's the status of", "What is the current state of", "Give me a status report on", "what's the latest on",
        // Fillers, and words used as fillers.
        "um", "I need the, uh", "it was like", "so", "okay so", "I mean", "you know", "and then",
        // Punctuation of a list or a break.
        "milk, eggs,", "the first one...", "the first one…", "two things:", "I was -",
        // Only the last sentence counts.
        "What time is it? I need",
    ])
    func soundsUnfinished(_ text: String) {
        #expect(SpokenText.soundsUnfinished(text, locale: "en-US"))
    }

    @Test(arguments: [
        "", " ", "yes", "Yes.", "no", "status update", "go with coffee", "stop", "Why?", "What is two plus two?",
        // A verb after a pronoun can be a whole answer.
        "yes it is", "I am", "yes you can", "what projects do I have",
        // A question can end with a preposition.
        "what's the weather like", "Hey, what's the weather like?", "what are you waiting for", "where is it from", "what do I need",
        // Little words that often end a request.
        "turn it on", "turn it off", "I think so", "I hope so", "in an hour or so", "at five o'clock", "tell me more about that",
        "What is the bill? The electricity bill.",
    ])
    func soundsFinished(_ text: String) {
        #expect(!SpokenText.soundsUnfinished(text, locale: "en-US"))
    }

    @Test func onlyEnglishIsJudged() {
        // "is" and "so" are words of other languages too.
        #expect(!SpokenText.soundsUnfinished("das ist so", locale: "de-DE"))
        #expect(!SpokenText.soundsUnfinished("wat is", locale: "nl-NL"))
        #expect(SpokenText.soundsUnfinished("what is the", locale: "en-GB"))
    }
}
