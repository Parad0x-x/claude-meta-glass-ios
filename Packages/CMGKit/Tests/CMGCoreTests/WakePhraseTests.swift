@testable import CMGCore
import Testing

struct WakePhraseTests {
    @Test(arguments: [
        "Hey Aternis", "hey Artemis", "Hey, Adderness", "hey a turn is", "Hey eternus", "Aternis",
        "hey Atternis what time is it", "okay adornous", "eternis",
    ])
    func hearsThePhrase(_ text: String) {
        #expect(WakePhrase.isHeard(in: text))
    }

    @Test(arguments: [
        "I play tennis", "alternatives", "this afternoon", "eternal", "the internet", "returns",
        "a turn is coming", "attorneys", "hey it turns out", "Artemis mission", "hey there", "hey alternatives", "",
    ])
    func ignoresOtherSpeech(_ text: String) {
        #expect(!WakePhrase.isHeard(in: text))
    }
}
