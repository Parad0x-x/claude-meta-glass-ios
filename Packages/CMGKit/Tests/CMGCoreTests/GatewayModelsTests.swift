import CMGCore
import Foundation
import Testing

struct GatewayModelsTests {
    @Test func turnRequestEncodesTheGatewayKeys() throws {
        let request = TurnRequest(sessionID: "abc-123", text: "What time is it?", locale: "en-US", timeZone: "Asia/Tokyo")
        let data = try JSONEncoder().encode(request)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["session_id": "abc-123", "text": "What time is it?", "locale": "en-US", "time_zone": "Asia/Tokyo"])
    }

    @Test func turnRequestTellsTheTimeZoneOfThePhone() {
        #expect(TurnRequest(sessionID: "a", text: "Hi", locale: "en").timeZone == TimeZone.current.identifier)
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

    private func keys(_ request: TurnRequest) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    }

    @Test func aCameraProblemSaysTheStepAndTheReason() throws {
        let problem = CameraProblem(step: .registration, detail: "unauthorized: The app is not authorized.")
        let object = try keys(TurnRequest(sessionID: "a", text: "Look", locale: "en", cameraProblem: problem))
        #expect(object["camera"] == nil)
        #expect(object["camera_problem"] as? String == "registration")
        #expect(object["camera_detail"] as? String == "unauthorized: The app is not authorized.")
        let bare = try keys(TurnRequest(sessionID: "a", text: "Look", locale: "en", cameraProblem: CameraProblem(step: .off)))
        #expect(bare["camera_problem"] as? String == "off")
        #expect(bare["camera_detail"] == nil)
    }

    @Test func theReasonIsCutAtTwoHundredCharactersAsTheGatewayCountsThem() throws {
        // One letter on the screen, two characters for the gateway.
        let problem = CameraProblem(step: .setup, detail: String(repeating: "e\u{301}", count: 150))
        let request = TurnRequest(sessionID: "a", text: "Look", locale: "en", cameraProblem: problem)
        #expect(request.cameraDetail?.unicodeScalars.count == 200)
    }

    @Test func aProblemIsNotSentWithAReadyCameraOrARecording() throws {
        let problem = CameraProblem(step: .permission, detail: "noDevice")
        let media = TurnMedia(kind: .photo, result: .failure(.timeout))
        for request in [
            TurnRequest(sessionID: "a", text: "Look", locale: "en", camera: true, cameraProblem: problem),
            TurnRequest(sessionID: "a", text: "Look", locale: "en", cameraProblem: problem, media: media)
        ] {
            let object = try keys(request)
            #expect(object["camera_problem"] == nil)
            #expect(object["camera_detail"] == nil)
        }
    }

    @Test(arguments: CameraFailure.allCases)
    func aFailureSendsOnlyKindAndCode(failure: CameraFailure) throws {
        let data = try JSONEncoder().encode(TurnMedia(kind: .photo, result: .failure(failure)))
        let sent = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(sent == ["kind": "photo", "error": failure.rawValue])
    }

    @Test func aFailureCanSayWhy() throws {
        #expect(CameraFailure.updateNeeded.rawValue == "update_needed")
        let long = String(repeating: "e\u{301}", count: 150)
        #expect(TurnMedia(kind: .photo, result: .failure(.failed), detail: long).detail?.unicodeScalars.count == 200)
        let data = try JSONEncoder().encode(TurnMedia(kind: .clip, result: .failure(.updateNeeded), detail: "Update the glasses"))
        let sent = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(sent == ["kind": "clip", "error": "update_needed", "detail": "Update the glasses"])
        // The gateway takes a reason only for a failure.
        let recording = CameraRecording(hevc: Data([1]), duration: .seconds(1))
        #expect(TurnMedia(kind: .photo, result: .success(recording), detail: "old").detail == nil)
    }

    @Test func theVoiceIsSentWithTheGatewayKeys() throws {
        let voice = TurnVoice(data: Data([0, 1, 255]), wearing: "w-1", isOverAnswer: true)
        let sent = try #require(keys(TurnRequest(sessionID: "a", text: "Hi", locale: "en", voice: voice))["voice"] as? [String: Any])
        #expect(sent.count == 4)
        #expect(sent["format"] as? String == "pcm_s16le_16000")
        #expect(sent["data"] as? String == "AAH/")
        #expect(sent["wearing"] as? String == "w-1")
        #expect(sent["over_answer"] as? Bool == true)
    }

    @Test func withoutASoundTheVoiceHasEmptyDataAndNoOverAnswer() throws {
        let request = TurnRequest(sessionID: "a", text: "Hi", locale: "en", voice: TurnVoice(data: Data(), wearing: "w-1"))
        let sent = try #require(keys(request)["voice"] as? [String: String])
        #expect(sent == ["format": "pcm_s16le_16000", "data": "", "wearing": "w-1"])
        #expect(try keys(TurnRequest(sessionID: "a", text: "Hi", locale: "en"))["voice"] == nil)
    }

    @Test func newsHasItsIDAndNoText() throws {
        let request = TurnRequest(sessionID: "a", text: nil, news: "n12", locale: "en", voice: TurnVoice(data: Data(), wearing: "w-1"))
        let sent = try keys(request)
        #expect(Set(sent.keys) == ["session_id", "locale", "time_zone", "news", "voice"])
        #expect(sent["news"] as? String == "n12")
        #expect(try keys(TurnRequest(sessionID: "a", text: "Hi", locale: "en"))["news"] == nil)
    }

    @Test func aRecordingIsSentWithoutTheVoice() throws {
        let request = TurnRequest(
            sessionID: "a", text: "Look", locale: "en", media: TurnMedia(kind: .photo, result: .failure(.timeout)),
            voice: TurnVoice(data: Data([1, 2]), wearing: "w-1")
        )
        #expect(try keys(request)["voice"] == nil)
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
