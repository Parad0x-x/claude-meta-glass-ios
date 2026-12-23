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

    /// What Apple's recogniser wrote for spoken "Hey Aternis" on 2026-12-22, with the settings of `WakePhraseListener`.
    @Test(arguments: [
        "Hey attorneys status update", "Hey attorney status update", "Hey Turner stages update", "Hey Turners",
        "Hey turn us", "Hey tennis",
    ])
    func hearsTheSpellingsAppleWrites(_ text: String) {
        #expect(WakePhrase.isHeard(in: text))
    }

    @Test(arguments: [
        "okay a turn", "okay a train is", "hey Alexis", "hey eternal", "okay attends",
        "Okay a turn left here", "OK a term left", "OK turn left here", "hey turn left here",
        "Call the attorneys office", "Attorneys what time is it", "Hey there how is it going",
        "okay tennis", "okay attorney", "hey I turn is",
    ])
    func ignoresKnownFalseStarts(_ text: String) {
        #expect(!WakePhrase.isHeard(in: text))
    }
}
