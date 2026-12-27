import CMGCore
import Foundation
import Testing

/// Waits at its gate, like a phone that looks for its position.
@MainActor
private final class SlowLocation: PhoneLocating {
    static let fix = PhoneFix(latitude: 30.27, longitude: -97.74, accuracyMeters: 65, ageSeconds: 4.5)
    let gate = Gate()

    func currentFix() async -> PhoneFix? {
        await gate.wait()
        return Self.fix
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PhoneLocationTests {
    @Test func aFixIsSentAsTheGatewayKeys() throws {
        let fix = PhoneFix(latitude: 30.27, longitude: -97.74, accuracyMeters: 65, ageSeconds: 4.5)
        let request = TurnRequest(sessionID: "a", text: "What's the weather", locale: "en", location: fix)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let sent = try #require(object["location"] as? [String: Double])
        #expect(sent == ["latitude": 30.27, "longitude": -97.74, "accuracy_meters": 65, "age_seconds": 4.5])
    }

    @Test func noFixLeavesTheFieldOut() throws {
        let request = TurnRequest(sessionID: "a", text: "What's the weather", locale: "en")
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(object["location"] == nil)
    }

    /// A phone call can come while the question waits for the position. Then nothing goes to the gateway.
    @Test(arguments: [false, true])
    @MainActor
    func aTurnSendsThePositionUnlessACallStoppedIt(callComes: Bool) async {
        let log = CallLog()
        let clock = TestClock()
        let session = FakeAudioSession(log: log, routeAfterActivation: .none)
        let transcriber = FakeTranscriber(log: log)
        let gateway = FakeGateway(log: log)
        let location = SlowLocation()
        let coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: session, clock: clock),
            cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: FakeSpeaker(log: log),
            gateway: gateway,
            location: location,
            clock: clock,
            locale: { "en-US" }
        )
        let observer = Task { await coordinator.observeAudioSession() }
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing && clock.sleeperCount == 1 }
        transcriber.send(.final("What's the weather"))
        await waitUntil { location.gate.isWaiting }

        if callComes {
            session.send(.interruptionBegan)
        }
        session.finishEvents()
        await observer.value
        location.gate.open()
        await waitUntil { callComes ? coordinator.state == .idle : !gateway.requests.isEmpty }

        #expect(gateway.requests.map(\.location) == (callComes ? [] : [SlowLocation.fix]))
        gateway.finish()
        await waitUntil { coordinator.state == .idle }
    }
}
