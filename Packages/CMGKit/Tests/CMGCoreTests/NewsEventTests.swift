import CMGCore
import Testing

/// Tests of the events that say that the gateway has news (ADR 0066).
struct NewsEventTests {
    @Test func newsHasAnIDAndAnEnd() {
        #expect(NewsEvent(name: "news", data: #"{"id":"n12","kind":"result","expires_seconds":1800}"#)
            == .news(News(id: "n12", lifetime: .seconds(1_800))))
        #expect(NewsEvent(name: "gone", data: #"{"id":"n12"}"#) == .gone(id: "n12"))
    }

    /// ADR 0068.
    @Test func theGatewaySendsUncommonWords() {
        #expect(NewsEvent(name: "words", data: #"{"words":[{"text":"hamartia","sounds":["h @ m \"A r t i @"]},{"text":"zeugma","sounds":[],"new":1}]}"#)
            == .words([UncommonWord(text: "hamartia", sounds: ["h @ m \"A r t i @"]), UncommonWord(text: "zeugma", sounds: [])]))
    }

    /// A newer gateway does not break the app, and neither does the rest of a time.
    @Test func unknownKindsAndFieldsAreFine() {
        #expect(NewsEvent(name: "news", data: #"{"id":"n1","kind":"moon","expires_seconds":90.5,"colour":{"a":[1]}}"#)
            == .news(News(id: "n1", lifetime: .seconds(90.5))))
    }

    /// The connection goes on, so one bad event costs only itself.
    @Test(arguments: [
        ("weather", #"{"id":"n1","expires_seconds":1}"#),
        ("news", #"{"id":"n1"}"#),
        ("news", #"{"id":7,"expires_seconds":1}"#),
        ("news", "not JSON"),
        ("news", ""),
        ("gone", "{}"),
        ("words", "{}"),
        ("words", #"{"words":["hamartia"]}"#),
    ])
    func anEventThatTheAppCannotReadIsNone(name: String, data: String) {
        #expect(NewsEvent(name: name, data: data) == nil)
    }

    /// A number out of range must not end the app.
    @Test(arguments: [("1e300", 86_400), ("-1e300", 0), ("-5", 0)])
    func aTimeOutOfRangeIsCut(seconds: String, expected: Int) {
        #expect(NewsEvent(name: "news", data: #"{"id":"n1","expires_seconds":\#(seconds)}"#)
            == .news(News(id: "n1", lifetime: .seconds(expected))))
    }
}
