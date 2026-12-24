import CMGCore
import Foundation
import Testing

/// A turn that asks the gateway for the sound of the answer (ADR 0046).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct TurnCoordinatorAnswerAudioTests {
    private let log = CallLog()
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let coordinator: TurnCoordinator
    private let isOn = Switch()

    /// The setting. A class, so a test can change it after the coordinator was made.
    @MainActor
    private final class Switch {
        var value = true
    }

    init() {
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        coordinator = TurnCoordinator(
            voice: makeVoiceSession(log: log, session: FakeAudioSession(log: log, routeAfterActivation: .none)),
            cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            wantsAnswerAudio: { [isOn] in isOn.value },
            sessionID: "session-1"
        )
    }

    private func ask() async {
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        transcriber.send(.final("Hello"))
        await waitUntil { coordinator.state == .thinking }
    }

    private func finishTheAnswer() {
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 300, totalMilliseconds: 900)))
        gateway.finish()
    }

    /// What the speaker was asked for.
    private var spoken: [String] {
        log.entries.filter { $0.hasPrefix("speak(") || $0.hasPrefix("play(") }
    }

    private func audio(_ text: String, bytes: Int = 4) -> TurnEvent {
        .audio(AnswerAudio(text: text, pcm: Data(count: bytes)))
    }

    @Test func withoutACameraAnUnexpectedLookIsInvalid() async {
        await ask()
        #expect(gateway.requests.first?.camera == nil)
        gateway.send(.look(LookRequest(kind: .photo, duration: .seconds(1))))
        finishTheAnswer()
        await waitUntil { coordinator.state == .idle }
        guard case let .gateway(error) = coordinator.failure else {
            Issue.record("Expected a gateway failure.")
            return
        }
        #expect(error.code == .invalidResponse)
        #expect(gateway.requests.count == 1)
    }

    @Test func theRequestAsksForSoundOnlyWhenTheSettingIsOn() async {
        await ask()
        finishTheAnswer()
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        isOn.value = false
        transcriber.send(.final("And now?"))
        await waitUntil { gateway.requests.count == 2 }

        #expect(gateway.requests.map(\.audio) == ["pcm_s16le_24000", nil])
    }

    @Test func theFirstSoundPlaysAtOnceAndTheTextIsOnlyShown() async {
        await ask()
        gateway.send(.delta("Right, it is Canberra. It is"))
        await waitUntil { coordinator.answer == "Right, it is Canberra. It is" }
        // The sentence is complete, but its sound is not here yet.
        #expect(coordinator.state == .thinking)
        #expect(spoken.isEmpty)

        gateway.send(audio("Right, it is Canberra."))

        await waitUntil { coordinator.state == .speaking }
        #expect(spoken == ["play(Right, it is Canberra., 4 bytes)"])
        #expect(coordinator.timings?.firstSound != nil)
    }

    @Test func everySoundGoesToTheSpeakerInOrderAndDoneAddsNothing() async {
        let gate = Gate()
        speaker.finishGate = gate
        await ask()
        gateway.send(.delta("First sentence here. Second one here. The last"))
        gateway.send(audio("First sentence here."))
        gateway.send(audio("Second one here.", bytes: 0))
        gateway.send(audio("The last"))
        finishTheAnswer()

        await waitUntil { gate.isWaiting }
        // A sentence without sound reaches the speaker as it is: the speaker keeps the order.
        #expect(spoken == [
            "play(First sentence here., 4 bytes)",
            "play(Second one here., 0 bytes)",
            "play(The last, 4 bytes)",
        ])
        // The follow-up question waits for the end of the sound.
        #expect(coordinator.state == .speaking)

        gate.open()

        await waitUntil { coordinator.state == .listening }
    }

    @Test func anOlderGatewayWithoutSoundIsSpokenAtTheEnd() async {
        await ask()
        gateway.send(.delta("Right, it is Canberra. It is"))
        gateway.send(.delta(" a planned city."))
        await waitUntil { coordinator.answer.hasSuffix("city.") }
        #expect(spoken.isEmpty)

        finishTheAnswer()

        await waitUntil { coordinator.state == .listening }
        #expect(spoken == ["speak(Right, it is Canberra.)", "speak(It is a planned city.)"])
    }

    @Test func aPressDuringTheSoundStopsItAndCancelsTheRequest() async {
        await ask()
        gateway.send(audio("Right, it is Canberra."))
        await waitUntil { coordinator.state == .speaking }

        coordinator.trigger()

        #expect(log.entries.last == "speaker.stop")
        await waitUntil { coordinator.state == .listening && transcriber.isTranscribing }
        #expect(gateway.lastStreamWasCancelled)
    }

    @Test func anErrorAfterTheFirstSoundStopsItAndIsSpoken() async {
        await ask()
        gateway.send(audio("Right, it is Canberra."))
        gateway.send(.failed(GatewayError(code: .upstreamError, message: "broken")))
        gateway.finish()

        await waitUntil { coordinator.state == .idle }
        let failure = TurnFailure.gateway(GatewayError(code: .upstreamError, message: "broken"))
        #expect(coordinator.failure == failure)
        #expect(log.entries.contains("speaker.stop"))
        #expect(spoken.last == "speak(\(failure.spokenSentence))")
    }
}
