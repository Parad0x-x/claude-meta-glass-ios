import CMGCore
import Foundation
import Testing

struct GatewayModelsTests {
    @Test func turnRequestEncodesTheGatewayKeys() throws {
        let request = TurnRequest(sessionID: "abc-123", text: "What time is it?", locale: "en-US")
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["session_id": "abc-123", "text": "What time is it?", "locale": "en-US"])
    }

    @Test func turnRequestAsksForTheSoundOfTheAnswer() throws {
        let request = TurnRequest(sessionID: "abc-123", text: "Hi", locale: "en-US", audio: AnswerAudio.requestFormat)
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object["audio"] == "pcm_s16le_24000")
    }

    @Test func cameraIsOnlySentWhenReadyAndBeforeRecording() throws {
        let recording = CameraRecording(hevc: Data([0, 1, 2]), duration: .milliseconds(1_040))
        let media = TurnMedia(kind: .clip, result: .success(recording))
        let request = TurnRequest(sessionID: "a", text: "Record", locale: "en", camera: true, media: media)
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["camera"] == nil)
        let sent = try #require(object["media"] as? [String: Any])
        #expect(sent.count == 4)
        #expect(sent["kind"] as? String == "clip")
        #expect(sent["format"] as? String == "hevc")
        #expect(sent["duration_ms"] as? Int == 1_040)
        #expect(sent["data"] as? String == "AAEC")
    }

    @Test func anUnreadyCameraIsLeftOut() throws {
        let request = TurnRequest(sessionID: "a", text: "Hello", locale: "en", camera: false)
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object["camera"] == nil)
    }

    @Test(arguments: CameraFailure.allCases)
    func aFailureSendsOnlyKindAndCode(failure: CameraFailure) throws {
        let data = try JSONEncoder().encode(TurnMedia(kind: .photo, result: .failure(failure)))
        let sent = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(sent == ["kind": "photo", "error": failure.rawValue])
    }

    @Test func gatewayErrorCodesUseTheGatewayNames() {
        #expect(GatewayError.Code.badRequest.rawValue == "bad_request")
        #expect(GatewayError.Code.payloadTooLarge.rawValue == "payload_too_large")
        #expect(GatewayError.Code.notConfigured.rawValue == "not_configured")
        #expect(GatewayError.Code.invalidResponse.rawValue == "invalid_response")
    }

    @Test func turnSummaryKeepsItsValues() {
        let summary = TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: nil, totalMilliseconds: 1_800)
        #expect(summary.stopReason == "end_turn")
        #expect(summary.firstTokenMilliseconds == nil)
        #expect(summary.totalMilliseconds == 1_800)
    }
}

struct SystemTurnClockTests {
    @Test func timeMovesForwardAfterASleep() async throws {
        let clock = SystemTurnClock()
        let before = clock.now()
        try await clock.sleep(for: .milliseconds(20))
        #expect(clock.now() - before >= .milliseconds(20))
    }

    @Test func timeStartsNearZero() {
        let clock = SystemTurnClock()
        #expect(clock.now() < .seconds(5))
    }
}
