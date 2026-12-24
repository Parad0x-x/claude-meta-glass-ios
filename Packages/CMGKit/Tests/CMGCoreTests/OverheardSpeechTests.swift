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
        "what about the capital of Spain", "Paris", "yes",
    ])
    func wordsOfTheUserAreFound(heard: String) {
        #expect(OverheardSpeech.find(in: heard, answer: Self.answer, echo: .none)?.firstWord == 0)
    }

    /// At the start of the first answer the app does not know yet if the microphone hears it.
    @Test(arguments: ["what about Spain", "tell me more", "stop", "Hey Aternis", "no I meant Germany", "you can sleep", "what about the capital of Spain"])
    func wordsOfTheUserAreFoundInDoubt(heard: String) {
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
        ("The capital of France is Paris, a city on wait a second", "wait a second"),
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

    /// Found by a review: every word stands in the answer, or most of them.
    @Test func wordsOfTheAnswerCanBeFromTheUserToo() {
        let question = "Did you mean the landing page or the website?"
        #expect(own("the landing page", answer: question) == nil)
        #expect(OverheardSpeech.find(in: "the landing page", answer: question, echo: .none)?.firstWord == 0)
        #expect(own("stop", answer: "The bus will stop at noon.") == "stop")
        #expect(own("You can buy it online you can sleep", answer: "You can buy it online.") == "you can sleep")
    }

    /// The gateway writes "5:30" or "$105", and the recogniser first writes the words.
    @Test func aNumberInOtherLettersIsNotNew() {
        #expect(own("It's five", answer: "It's 5:30 PM, sir.") == nil)
        #expect(own("It's five thirty PM sir", answer: "It's 5:30 PM, sir.") == nil)
        #expect(own("one hundred and five dollars in all", answer: "That is $105 in all.") == nil)
        #expect(own("no five thirty", answer: "It's 6 PM, sir.") == "no five thirty")
    }

    @Test func theAppLearnsIfTheGlassesHearIt() {
        func learn(_ heard: String, _ before: OverheardSpeech.Echo = .unknown) -> OverheardSpeech.Echo {
            OverheardSpeech.learn(from: heard, answer: Self.answer, before: before)
        }
        #expect(learn("") == .unknown)
        #expect(learn("The capital of France") == .heard)
        #expect(learn("the capitol of trance is Paris") == .heard)
        #expect(learn("what about Spain") == .unknown)
        // The user repeats a few words.
        #expect(learn("a city", .none) == .none)
        #expect(learn("the Eiffel Tower", .none) == .none)
        #expect(learn("The capital of France is Paris", .none) == .heard)
        #expect(learn("", .heard) == .heard)
    }

    /// Once the app has heard itself, two wrong words of a short answer do not stop it.
    @Test func afterAnEchoAShortAnswerMayBeWrittenWrong() {
        #expect(own("Notice sir", answer: "Noted, sir.") == "Notice sir")
        #expect(OverheardSpeech.find(in: "Notice sir", answer: "Noted, sir.", echo: .heard) == nil)
        #expect(OverheardSpeech.find(in: "what about Spain", answer: "Noted, sir.", echo: .heard)?.firstWord == 0)
        #expect(OverheardSpeech.find(in: "stop", answer: "Noted, sir.", echo: .heard)?.firstWord == 0)
    }

    /// Found by a review: the answer goes on with "starts", and that looks like "stop".
    @Test func stopCountsAlsoWhenTheNextWordOfTheAnswerIsLikeIt() {
        let answer = "Your meeting with Sam starts at noon today."
        #expect(own("Your meeting with Sam stop", answer: answer) == "stop")
        #expect(own("Your meeting with Sam starts", answer: answer) == nil)
    }

    @Test(arguments: ["Oh", "oh", "Um, oh"])
    func ohIsNoNumber(heard: String) {
        #expect(OverheardSpeech.find(in: heard, answer: Self.answer, echo: .none) == nil)
    }

    @Test func aVeryLongWordDoesNotCrash() {
        #expect(own("ok up-to-the-minutely-news-and-weather-reports", answer: "Up-to-the-minute news.") != "ok")
    }

    @Test func oneWordMustStayLonger() {
        #expect(OverheardSpeech.find(in: "why", answer: Self.answer, echo: .none)?.settle == .milliseconds(700))
        #expect(OverheardSpeech.find(in: "why is", answer: Self.answer, echo: .none)?.settle == .milliseconds(300))
        #expect(OverheardSpeech.find(in: "why", answer: Self.answer)?.settle == .milliseconds(1_000))
        #expect(OverheardSpeech.find(in: "tell me more", answer: Self.answer)?.settle == .milliseconds(1_000))
        #expect(OverheardSpeech.find(in: "The capital of France why not Spain", answer: Self.answer)?.settle == .milliseconds(1_000))
        #expect(OverheardSpeech.find(in: "The capital of France stop", answer: Self.answer)?.settle == .milliseconds(700))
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
