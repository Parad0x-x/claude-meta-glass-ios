@testable import CMGCore
import Testing

struct OverheardSpeechTests {
    private static let answer = """
        The capital of France is Paris, a city on the Seine. It is known for the Eiffel Tower, its museums and its food. \
        About two million people live there.
        """

    /// The words that would become the question, or nil when nothing interrupts.
    private func own(_ heard: String, answer: String = Self.answer) -> String? {
        OverheardSpeech.find(in: heard, answer: answer).map {
            heard.split(whereSeparator: \.isWhitespace).dropFirst($0.firstWord).joined(separator: " ")
        }
    }

    /// The glasses remove the voice of the app: everything is from the user.
    @Test(arguments: [
        "what about Spain", "tell me more", "Paris Texas", "stop", "why", "Hey Aternis", "no I meant Germany", "you can sleep",
        "what about the capital of Spain",
    ])
    func wordsOfTheUserAreFound(heard: String) {
        #expect(own(heard) == heard)
    }

    /// The microphone hears the app, and the recogniser gets some words wrong.
    @Test(arguments: [
        "the", "The capital", "The capital of France is Par", "The capital of France is Paris, a city on the Seine.",
        "the capitol of trance is Paris a city on the sane", "capital of France is pair is a city on this same",
        "The capital of France is Paris a city on the Seine it is known for the I full tower its museums and it's food",
        "city on the Seine", "About 2 million people live there", "", "um",
    ])
    func theVoiceOfTheAppIsNotTheUser(heard: String) {
        #expect(own(heard) == nil)
    }

    @Test(arguments: [
        ("The capital of France is Paris what about Spain", "what about Spain"),
        ("the capitol of trance is Paris a city no I meant Germany", "no I meant Germany"),
        ("The capital of France is Paris, a city on stop", "stop"),
        ("The capital of France is Paris, a city Hey Aternis", "Hey Aternis"),
        ("The capital of France is Paris a city on the Seine um you can sleep", "you can sleep"),
    ])
    func wordsAfterTheVoiceOfTheAppAreFound(heard: String, expected: String) {
        #expect(own(heard) == expected)
    }

    /// One wrong word at the end is often a slip of the recogniser.
    @Test func overTheVoiceOfTheAppOneWordIsNotEnough() {
        #expect(own("The capital of France is Paris, a city on the sun") == nil)
    }

    /// The answer has only two words, so both can come from the app.
    @Test func aShortAnswerDoesNotStopItself() {
        #expect(own("go on", answer: "Go on.") == nil)
        #expect(own("Noted sir", answer: "Noted, sir.") == nil)
        #expect(own("the roof too", answer: "Noted, sir.") == "the roof too")
    }

    @Test func oneWordMustStayLonger() {
        #expect(OverheardSpeech.find(in: "why", answer: Self.answer)?.settle == .milliseconds(700))
        #expect(OverheardSpeech.find(in: "why is", answer: Self.answer)?.settle == .milliseconds(300))
        #expect(OverheardSpeech.find(in: "The capital of France why not Spain", answer: Self.answer)?.settle == .milliseconds(500))
    }

    @Test(arguments: ["stop", "Stop.", "wait", "hold on a second", "okay stop", "Hey Aternis", "Hey Aternis, stop", "that's enough", "um wait"])
    func theUserOnlyWantsSilence(text: String) {
        #expect(OverheardSpeech.asksNothing(text))
    }

    @Test(arguments: ["yes", "no", "okay", "wait what about Spain", "stop the music", "Hey Aternis what about Spain", "you can sleep", ""])
    func theUserAsksSomething(text: String) {
        #expect(!OverheardSpeech.asksNothing(text))
    }

    @Test func theTextAfterTheWakePhrase() {
        #expect(WakePhrase.textAfter(in: "Hey Aternis, what about Spain?") == "what about Spain?")
        #expect(WakePhrase.textAfter(in: "hey a turn is what now") == "what now")
        #expect(WakePhrase.textAfter(in: "Hey Aternis") == "")
        #expect(WakePhrase.textAfter(in: "what is Aternis exactly") == nil)
        #expect(WakePhrase.textAfter(in: "") == nil)
    }

    /// Runs with every new word, so it must be quick also for the longest answers.
    @Test func aLongAnswerTakesNoTime() {
        let long = String(repeating: Self.answer + " ", count: 15)
        let heard = String(repeating: "I was thinking about something else entirely ", count: 20)
        let time = ContinuousClock().measure {
            _ = OverheardSpeech.find(in: heard, answer: long)
        }
        #expect(time < .seconds(1))
    }
}
