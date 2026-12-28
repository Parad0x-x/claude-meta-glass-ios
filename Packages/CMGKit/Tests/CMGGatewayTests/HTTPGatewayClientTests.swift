import CMGCore
import Foundation
import os
import Testing

@testable import CMGGateway

// SSE messages as the gateway writes them. They are file-level because the arguments
// of a parameterized test cannot use the members of the test struct.

private func sse(_ event: String, _ json: String) -> String {
    "event: \(event)\ndata: \(json)\n\n"
}

private var turnMessage: String {
    sse("turn", #"{"turn_id":"turn_1"}"#)
}

private func deltaMessage(_ text: String) -> String {
    sse("delta", #"{"text":"\#(text)"}"#)
}

private func audioMessage(
    text: String = "Right, it's Canberra.",
    format: String = "pcm_s16le",
    sampleRate: Int = 24_000,
    data: String
) -> String {
    sse("audio", #"{"seq":0,"text":"\#(text)","format":"\#(format)","sample_rate":\#(sampleRate),"data":"\#(data)"}"#)
}

private var doneMessage: String {
    sse("done", #"{"stop_reason":"end_turn","usage":{"input_tokens":42,"output_tokens":7},"timing_ms":{"first_token":304,"total":1521}}"#)
}

private func errorMessage(code: String, message: String) -> String {
    sse("error", #"{"code":"\#(code)","message":"\#(message)"}"#)
}

/// Holds a stream in a property of a heap object. A local value can be released after its last use,
/// so a test that must keep a stream alive until a known moment holds it here and sets `stream` to nil.
private final class StreamHolder: @unchecked Sendable {
    var stream: AsyncThrowingStream<TurnEvent, any Error>?

    init(_ stream: AsyncThrowingStream<TurnEvent, any Error>) {
        self.stream = stream
    }
}

/// Tests of `HTTPGatewayClient` against a stub network. No test opens a socket.
/// The time limit is a safety net: a stream that never ends must fail a test, not stop the whole run.
@Suite(.timeLimit(.minutes(1)))
struct HTTPGatewayClientTests {
    // MARK: Helpers

    /// What a stream gave: the events it yielded, and the error that ended it, if any.
    private struct Collected {
        var events: [TurnEvent] = []
        var error: (any Error)?

        var gatewayError: GatewayError? {
            error as? GatewayError
        }
    }

    private let request = TurnRequest(sessionID: "session-1", text: "What does this label say?", locale: "en-US")

    private func makeClient(
        _ server: StubServer,
        token: String = "t",
        maxMessageBytes: Int = 1_048_576
    ) -> HTTPGatewayClient {
        HTTPGatewayClient(
            configuration: { GatewayConfiguration(address: server.address, token: token) },
            session: server.makeSession(),
            maxMessageBytes: maxMessageBytes
        )
    }

    /// Reads the stream to its end.
    private func collect(_ stream: AsyncThrowingStream<TurnEvent, any Error>) async -> Collected {
        var result = Collected()
        do {
            for try await event in stream {
                result.events.append(event)
            }
        } catch {
            result.error = error
        }
        return result
    }

    /// Cuts bytes into pieces that end at the given offsets.
    private func cut(_ bytes: [UInt8], at offsets: [Int]) -> [Data] {
        var pieces: [Data] = []
        var start = 0
        for offset in offsets + [bytes.count] {
            pieces.append(Data(bytes[start..<offset]))
            start = offset
        }
        return pieces
    }

    private func answerTurns(_ server: StubServer, _ response: StubResponse) {
        server.answer("/v1/turns", with: .response(response))
    }

    // MARK: The request

    @Test func sendsAPostWithTheTokenAndTheJSONBody() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage]))

        let result = await collect(makeClient(server, token: "t").startTurn(request))

        #expect(result.error == nil)
        let sent = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(sent.method == "POST")
        #expect(sent.path == "/v1/turns")
        #expect(sent.header("Authorization") == "Bearer t")
        #expect(sent.header("Content-Type") == "application/json")
        #expect(sent.header("Accept") == "text/event-stream")
        let body = try JSONSerialization.jsonObject(with: sent.body) as? [String: String]
        #expect(body == [
            "session_id": "session-1",
            "text": "What does this label say?",
            "locale": "en-US",
            "time_zone": TimeZone.current.identifier,
        ])
    }

    @Test(arguments: [200, 30_000])
    func offersTheCameraAndReadsALook(milliseconds: Int) async throws {
        let server = StubServer()
        let look = sse("look", #"{"kind":"photo","milliseconds":\#(milliseconds)}"#)
        let done = sse("done", #"{"stop_reason":"look","timing_ms":{"total":100}}"#)
        answerTurns(server, StubResponse(chunks: [turnMessage, look, done]))
        let question = TurnRequest(sessionID: "a", text: "Look", locale: "en", camera: true)
        let result = await collect(makeClient(server).startTurn(question))
        let sent = try #require(server.requests.first)
        let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(body["camera"] as? Bool == true)
        #expect(body["media"] == nil)
        #expect(result.events == [
            .turnStarted(id: "turn_1"),
            .look(LookRequest(kind: .photo, duration: .milliseconds(milliseconds))),
            .done(TurnSummary(stopReason: "look", firstTokenMilliseconds: nil, totalMilliseconds: 100)),
        ])
    }

    @Test func readsAMeasurement() async {
        let server = StubServer()
        let measure = sse("measure", #"{"kind":"heart_rate","seconds":20}"#)
        let done = sse("done", #"{"stop_reason":"measure","timing_ms":{"total":100}}"#)
        answerTurns(server, StubResponse(chunks: [turnMessage, measure, done]))
        let result = await collect(makeClient(server).startTurn(request))
        #expect(result.events == [
            .turnStarted(id: "turn_1"),
            .measure(MeasureRequest(seconds: 20)),
            .done(TurnSummary(stopReason: "measure", firstTokenMilliseconds: nil, totalMilliseconds: 100)),
        ])
    }

    @Test func readsTheWishForATap() async {
        let server = StubServer()
        let confirm = sse("confirm", #"{"kind":"confirm","id":"id-1","seconds":20}"#)
        let done = sse("done", #"{"stop_reason":"confirm","timing_ms":{"total":100}}"#)
        answerTurns(server, StubResponse(chunks: [turnMessage, confirm, done]))
        let result = await collect(makeClient(server).startTurn(request))
        #expect(result.events == [
            .turnStarted(id: "turn_1"),
            .confirm(ConfirmRequest(id: "id-1", seconds: 20)),
            .done(TurnSummary(stopReason: "confirm", firstTokenMilliseconds: nil, totalMilliseconds: 100)),
        ])
    }

    @Test func theRecordingGetsTimeToUpload() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage]))
        let recording = CameraRecording(hevc: Data([0, 1, 2]), duration: .seconds(10))
        let media = TurnMedia(kind: .clip, result: .success(recording))
        let question = TurnRequest(sessionID: "a", text: "Record", locale: "en", media: media)
        _ = await collect(makeClient(server).startTurn(question))
        let sent = try #require(server.requests.first)
        let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(body["camera"] == nil)
        let clip = try #require(body["media"] as? [String: Any])
        #expect(clip["data"] as? String == "AAEC")
        #expect(clip["duration_ms"] as? Int == 10_000)
        #expect(sent.timeout > 20)
    }

    @Test func waitsAt20SecondsForTheNextBytesOfATurn() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage]))

        _ = await collect(makeClient(server).startTurn(request))

        // The default is 60 seconds. The talk button is off while the app thinks (ADR 0032), so a gateway that never
        // answers must not keep the user waiting that long. The gateway sends its headers at once and a comment every
        // 15 seconds, so a working gateway never reaches 20 seconds without a byte (ADR 0026).
        let sent = try #require(server.requests.first)
        #expect(sent.timeout == 20)
    }

    @Test func addsThePathToTheAddressPathOfAReverseProxy() async throws {
        let server = StubServer()
        server.answer("/gw/v1/turns", with: .response(StubResponse(chunks: [turnMessage, doneMessage])))
        let client = HTTPGatewayClient(
            configuration: { GatewayConfiguration(address: "\(server.address)/gw/", token: "t") },
            session: server.makeSession()
        )

        let result = await collect(client.startTurn(request))

        #expect(result.error == nil)
        #expect(server.requests.map(\.path) == ["/gw/v1/turns"])
    }

    @Test func readsTheConfigurationAgainForEveryRequest() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage]))
        let token = OSAllocatedUnfairLock(initialState: "first")
        let client = HTTPGatewayClient(
            configuration: { GatewayConfiguration(address: server.address, token: token.withLock { $0 }) },
            session: server.makeSession()
        )

        _ = await collect(client.startTurn(request))
        token.withLock { $0 = "second" }
        _ = await collect(client.startTurn(request))

        #expect(server.requests.map { $0.header("Authorization") } == ["Bearer first", "Bearer second"])
    }

    @Test func failsWithNotConfiguredAndSendsNothing() async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage]))
        let client = HTTPGatewayClient(configuration: { nil }, session: server.makeSession())

        let result = await collect(client.startTurn(request))

        #expect(result.events.isEmpty)
        #expect(result.gatewayError?.code == .notConfigured)
        #expect(server.requests.isEmpty)
    }

    // MARK: The answer stream

    @Test func turnsASseBodyInThreeChunksIntoEvents() async {
        let server = StubServer()
        let body = Array((turnMessage + deltaMessage("Hi") + deltaMessage(" there.") + doneMessage).utf8)
        // The cuts fall inside a line, between two lines, and inside the JSON of the last event.
        let pieces = cut(body, at: [20, 70])
        #expect(pieces.count == 3)
        answerTurns(server, StubResponse(byteChunks: pieces))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events == [
            .turnStarted(id: "turn_1"),
            .delta("Hi"),
            .delta(" there."),
            .done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: 304, totalMilliseconds: 1521)),
        ])
    }

    @Test func givesTheSameEventsWhenEveryByteIsItsOwnChunk() async {
        let server = StubServer()
        let body = Array((turnMessage + deltaMessage("Hi") + doneMessage).utf8)
        answerTurns(server, StubResponse(byteChunks: body.map { Data([$0]) }))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.count == 3)
        #expect(result.events.first == .turnStarted(id: "turn_1"))
        #expect(result.events.dropFirst().first == .delta("Hi"))
    }

    @Test func keepsACharacterThatIsCutBetweenTwoChunks() async throws {
        let server = StubServer()
        let body = Array((turnMessage + deltaMessage("Café ؟") + doneMessage).utf8)
        // 0xC3 0xA9 is é. 0xD8 0x9F is the Arabic question mark. Cut right after the first byte of each.
        let firstCut = try #require(body.firstIndex(of: 0xC3)) + 1
        let secondCut = try #require(body.firstIndex(of: 0xD8)) + 1
        answerTurns(server, StubResponse(byteChunks: cut(body, at: [firstCut, secondCut])))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.contains(.delta("Café ؟")))
    }

    @Test func leavesTheFirstTokenTimeEmptyWhenNoTextCame() async {
        let server = StubServer()
        let done = sse("done", #"{"stop_reason":"refusal","usage":{"input_tokens":1,"output_tokens":0},"timing_ms":{"total":900}}"#)
        answerTurns(server, StubResponse(chunks: [turnMessage, done]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.events.last == .done(TurnSummary(stopReason: "refusal", firstTokenMilliseconds: nil, totalMilliseconds: 900)))
    }

    @Test func ignoresCommentsAndEventsItDoesNotKnow() async {
        let server = StubServer()
        let body = turnMessage
            + ": keep-alive\n\n"
            + sse("tool_request", #"{"id":"x"}"#)
            + deltaMessage("Hi")
            + sse("paused", "{}")
            + doneMessage
        answerTurns(server, StubResponse(chunks: [body]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.map(\.kindForTest) == ["turn", "delta", "done"])
    }

    @Test(arguments: [
        ("upstream_overloaded", GatewayError.Code.upstreamOverloaded),
        ("timeout", .timeout),
        ("upstream_error", .upstreamError),
        // A code that a newer gateway adds.
        ("something_new", .unknown),
    ])
    func yieldsAnErrorEventAsFailedAndThenEndsNormally(rawCode: String, code: GatewayError.Code) async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, errorMessage(code: rawCode, message: "Claude is busy.")]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events == [
            .turnStarted(id: "turn_1"),
            .failed(GatewayError(code: code, message: "Claude is busy.")),
        ])
    }

    @Test(arguments: [
        sse("delta", "not json"),
        sse("delta", #"{"wrong":"shape"}"#),
        sse("turn", "{}"),
        sse("look", #"{"kind":"video","milliseconds":1000}"#),
        sse("look", #"{"kind":"clip","milliseconds":199}"#),
        sse("look", #"{"kind":"photo","milliseconds":30001}"#),
        sse("look", #"{"kind":"clip","milliseconds":200.5}"#),
        sse("look", #"{"kind":"clip"}"#),
        sse("measure", #"{"kind":"steps","seconds":20}"#),
        sse("measure", #"{"kind":"heart_rate","seconds":61}"#),
        sse("confirm", #"{"seconds":20}"#),
        sse("done", #"{"stop_reason":"end_turn"}"#),
        sse("error", #"{"code":"timeout"}"#),
    ])
    func failsWithInvalidResponseWhenTheJSONOfAKnownEventIsBad(badMessage: String) async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, badMessage, doneMessage]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.gatewayError?.code == .invalidResponse)
        // Nothing after the bad event is used.
        #expect(!result.events.contains { if case .done = $0 { true } else { false } })
    }

    @Test(arguments: [
        // The body ends after a delta.
        "turn+delta",
        // The body ends in the middle of the done event: its empty line never came.
        "turn+half done",
        // The body is empty.
        "empty",
    ])
    func failsWithInvalidResponseWhenTheBodyEndsWithoutDoneOrError(shape: String) async {
        let server = StubServer()
        let body: String
        let expected: [TurnEvent]
        switch shape {
        case "turn+delta":
            body = turnMessage + deltaMessage("Hi")
            expected = [.turnStarted(id: "turn_1"), .delta("Hi")]
        case "turn+half done":
            body = turnMessage + String(doneMessage.dropLast(1))
            expected = [.turnStarted(id: "turn_1")]
        default:
            body = ""
            expected = []
        }
        answerTurns(server, StubResponse(chunks: [body]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.events == expected)
        #expect(result.gatewayError?.code == .invalidResponse)
    }

    @Test func stopsAtDoneAndIgnoresWhatComesAfter() async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, doneMessage, deltaMessage("late")]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.map(\.kindForTest) == ["turn", "done"])
    }

    // MARK: The sound of the answer (ADR 0046)

    @Test func readsTheSoundOfASentence() async {
        let server = StubServer()
        let pcm = Data([0x01, 0x00, 0xFF, 0x7F])
        answerTurns(server, StubResponse(chunks: [
            turnMessage,
            deltaMessage("Right, it's Canberra."),
            audioMessage(data: pcm.base64EncodedString()),
            doneMessage,
        ]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.map(\.kindForTest) == ["turn", "delta", "audio", "done"])
        #expect(result.events.contains(.audio(AnswerAudio(text: "Right, it's Canberra.", pcm: pcm))))
    }

    /// 20 seconds of sound: about 1.3 MB of base64 in one line. With the default limit of the client.
    @Test func readsAVeryLongSentence() async {
        let server = StubServer()
        let pcm = Data(repeating: 0x5A, count: 20 * 24_000 * 2)
        let body = Data((turnMessage + audioMessage(data: pcm.base64EncodedString()) + doneMessage).utf8)
        // The network delivers it in many pieces.
        let pieces = stride(from: 0, to: body.count, by: 16_384).map { body[$0..<min($0 + 16_384, body.count)] }
        answerTurns(server, StubResponse(byteChunks: pieces.map { Data($0) }))
        let client = HTTPGatewayClient(
            configuration: { GatewayConfiguration(address: server.address, token: "t") },
            session: server.makeSession()
        )

        let result = await collect(client.startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.dropFirst().first == .audio(AnswerAudio(text: "Right, it's Canberra.", pcm: pcm)))
    }

    /// The gateway could not make the sound, or the app cannot play it. The turn goes on, and the app speaks the text.
    @Test(arguments: [
        audioMessage(data: ""),
        audioMessage(data: "not base64!"),
        // One byte is only half a sample.
        audioMessage(data: "AQ=="),
        audioMessage(format: "mp3", data: "AQD/fw=="),
        audioMessage(sampleRate: 48_000, data: "AQD/fw=="),
    ])
    func givesTheTextAloneWhenThereIsNoSoundToPlay(message: String) async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [turnMessage, message, doneMessage]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.dropFirst().first == .audio(AnswerAudio(text: "Right, it's Canberra.", pcm: Data())))
    }

    // MARK: Limit of one message (ADR 0026, rule 4)

    @Test func failsWithInvalidResponseWhenOneMessageIsLargerThanTheLimit() async {
        let server = StubServer()
        // The message never ends. The server keeps the connection open, so only the limit can stop the client.
        // It is longer than 512 bytes, so URLSession hands the response to the client (see `StubResponse.padding`).
        let endless = "event: delta\ndata: " + String(repeating: "x", count: 600)
        answerTurns(server, StubResponse(chunks: [turnMessage, endless], ending: .holdOpen))

        let result = await collect(makeClient(server, maxMessageBytes: 64).startTurn(request))

        #expect(result.events == [.turnStarted(id: "turn_1")])
        #expect(result.gatewayError?.code == .invalidResponse)
        // The client stopped reading, and it closed the connection.
        #expect(await server.waitForStopLoading())
    }

    @Test func countsTheLimitFromTheStartOfEachMessage() async {
        let server = StubServer()
        let limit = 100
        let messages = [turnMessage]
            + (1...5).map { deltaMessage("part \($0)") }
            + [sse("done", #"{"stop_reason":"x","timing_ms":{"total":9}}"#)]
        // Each message is below the limit. The whole body is much larger than the limit.
        #expect(messages.allSatisfy { $0.utf8.count <= limit })
        #expect(messages.joined().utf8.count > limit * 2)
        answerTurns(server, StubResponse(chunks: messages))

        let result = await collect(makeClient(server, maxMessageBytes: limit).startTurn(request))

        #expect(result.error == nil)
        #expect(result.events.count == 7)
    }

    // MARK: Failures before the stream (ADR 0026, rule 1)

    @Test(arguments: [
        (401, #"{"code":"unauthorized","message":"The gateway token is missing or wrong."}"#, GatewayError.Code.unauthorized),
        (409, #"{"code":"session_busy","message":"Another turn of this session is still running."}"#, .sessionBusy),
        (400, #"{"code":"bad_request","message":"text must not be empty."}"#, .badRequest),
        (413, #"{"code":"payload_too_large","message":"The body is too large."}"#, .payloadTooLarge),
        // A code that a newer gateway adds.
        (429, #"{"code":"rate_limited","message":"Slow down."}"#, .unknown),
        // A body that is not the error JSON of the contract: the status decides.
        (401, "Unauthorized", .unauthorized),
        (401, "", .unauthorized),
        (500, "<html>Internal Server Error</html>", .invalidResponse),
        (404, "", .invalidResponse),
        (502, #"{"unexpected":true}"#, .invalidResponse),
    ])
    func throwsTheGatewayErrorOfAnErrorStatus(status: Int, body: String, code: GatewayError.Code) async {
        let server = StubServer()
        answerTurns(server, StubResponse(status: status, chunks: [body]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.events.isEmpty)
        #expect(result.gatewayError?.code == code)
    }

    @Test func keepsTheMessageOfTheErrorBody() async {
        let server = StubServer()
        answerTurns(server, StubResponse(status: 409, chunks: [#"{"code":"session_busy","message":"Another turn is running."}"#]))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.gatewayError == GatewayError(code: .sessionBusy, message: "Another turn is running."))
    }

    @Test func readsOnlyTheStartOfAHugeErrorBody() async {
        let server = StubServer()
        // 256 KiB of text, and the server never ends it. The client must not wait for the end.
        let huge = String(repeating: "x", count: 256 * 1024)
        answerTurns(server, StubResponse(status: 401, chunks: [huge], ending: .holdOpen))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.gatewayError?.code == .unauthorized)
        #expect(await server.waitForStopLoading())
    }

    @Test(arguments: [
        (URLError.Code.cannotConnectToHost, GatewayError.Code.unreachable),
        (.notConnectedToInternet, .unreachable),
        (.cannotFindHost, .unreachable),
        (.networkConnectionLost, .unreachable),
        // No headers came in time. The gateway sends them at once, so the host cannot be reached (ADR 0026).
        (.timedOut, .unreachable),
    ])
    func mapsAConnectionErrorToAGatewayError(urlCode: URLError.Code, code: GatewayError.Code) async {
        let server = StubServer()
        server.answer("/v1/turns", with: .failure(urlCode))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.events.isEmpty)
        #expect(result.gatewayError?.code == code)
    }

    @Test func mapsAConnectionThatBreaksInTheMiddleOfTheStream() async {
        let server = StubServer()
        answerTurns(server, StubResponse(
            chunks: [StubResponse.padding, turnMessage, "event: delta\ndata: {\"te"],
            ending: .fail(.networkConnectionLost)
        ))

        let result = await collect(makeClient(server).startTurn(request))

        // The padding makes `bytes(for:)` return, so the error comes from reading the body, not from the request.
        // URLSession can report the error before the client has read the bytes that came with it,
        // so the test does not check which events arrived before the error.
        #expect(result.gatewayError?.code == .unreachable)
    }

    @Test func mapsATimeoutInTheMiddleOfTheStreamToTimeout() async {
        let server = StubServer()
        answerTurns(server, StubResponse(
            chunks: [StubResponse.padding, turnMessage],
            ending: .fail(.timedOut)
        ))

        let result = await collect(makeClient(server).startTurn(request))

        // The padding makes `bytes(for:)` return, so the headers came and the time ran out while the body was read.
        // The gateway answered, so it can be reached: it was too slow.
        #expect(result.gatewayError?.code == .timeout)
    }

    @Test func mapsACancelledRequestToCancellationError() async {
        let server = StubServer()
        server.answer("/v1/turns", with: .failure(.cancelled))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.error is CancellationError)
    }

    // MARK: Barge-in: the consumer stops, the connection closes

    // Three shapes, because `AsyncThrowingStream` cancels the request only when the reading task is cancelled
    // or the stream is released (see the type comment of `HTTPGatewayClient`):
    // 1. a temporary stream left with `break` (released at the end of the loop),
    // 2. a stream that the caller holds, released later,
    // 3. a cancelled reading task.

    @Test func closesTheConnectionWhenATemporaryStreamIsLeftWithBreak() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [StubResponse.padding, turnMessage], ending: .holdOpen))
        let client = makeClient(server)

        // The stream is a temporary value, so the loop holds the only reference. It is released when the loop ends.
        for try await event in client.startTurn(request) {
            #expect(event == .turnStarted(id: "turn_1"))
            // The server is still talking, so nothing has stopped the request yet.
            #expect(server.stopLoadingCount == 0)
            break
        }

        #expect(await server.waitForStopLoading())
    }

    @Test func keepsTheConnectionAfterBreakWhileTheStreamIsHeldAndClosesItWhenTheStreamIsReleased() async throws {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [StubResponse.padding, turnMessage], ending: .holdOpen))
        let holder = StreamHolder(makeClient(server).startTurn(request))

        if let stream = holder.stream {
            for try await event in stream {
                #expect(event == .turnStarted(id: "turn_1"))
                break
            }
        }
        // The loop is over, but the caller still holds the stream. `break` did not cancel the request.
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.stopLoadingCount == 0)

        // Releasing the stream cancels the request.
        holder.stream = nil

        #expect(await server.waitForStopLoading())
    }

    @Test func closesTheConnectionWhenTheConsumingTaskIsCancelled() async {
        let server = StubServer()
        answerTurns(server, StubResponse(chunks: [StubResponse.padding, turnMessage], ending: .holdOpen))
        let stream = makeClient(server).startTurn(request)
        let (firstEvent, signal) = AsyncStream<Void>.makeStream()
        let consumer = Task {
            for try await _ in stream {
                signal.yield()
            }
        }
        for await _ in firstEvent {
            break
        }
        #expect(server.stopLoadingCount == 0)

        consumer.cancel()

        #expect(await server.waitForStopLoading())
        _ = await consumer.result
    }

    @Test(arguments: ["done", "error"])
    func closesTheConnectionWhenTheTurnHasEnded(lastEvent: String) async {
        let server = StubServer()
        let last = lastEvent == "done" ? doneMessage : errorMessage(code: "timeout", message: "Too slow.")
        // The server sends the last event but does not close the connection.
        answerTurns(server, StubResponse(chunks: [StubResponse.padding, turnMessage, last], ending: .holdOpen))

        let result = await collect(makeClient(server).startTurn(request))

        #expect(result.events.count == 2)
        #expect(result.error == nil)
        #expect(await server.waitForStopLoading())
    }

    // MARK: Health

    @Test func healthIsTrueOnStatus200() async throws {
        let server = StubServer()
        server.answer("/healthz", with: .response(StubResponse(chunks: [#"{"status":"ok"}"#])))

        let healthy = await makeClient(server).checkHealth()

        #expect(healthy)
        let sent = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(sent.method == "GET")
        #expect(sent.path == "/healthz")
        // The endpoint needs no authentication, so the token stays on the phone.
        #expect(sent.header("Authorization") == nil)
        #expect(sent.timeout == 5)
    }

    @Test(arguments: [500, 503, 401, 404, 204])
    func healthIsFalseOnAnyOtherStatus(status: Int) async {
        let server = StubServer()
        server.answer("/healthz", with: .response(StubResponse(status: status, chunks: [])))

        #expect(await makeClient(server).checkHealth() == false)
    }

    @Test func healthIsFalseWhenTheConnectionFails() async {
        let server = StubServer()
        server.answer("/healthz", with: .failure(.cannotConnectToHost))

        #expect(await makeClient(server).checkHealth() == false)
    }

    @Test func healthIsFalseWhenNothingIsConfigured() async {
        let server = StubServer()
        server.answer("/healthz", with: .response(StubResponse(chunks: [#"{"status":"ok"}"#])))
        let client = HTTPGatewayClient(configuration: { nil }, session: server.makeSession())

        #expect(await client.checkHealth() == false)
        #expect(server.requests.isEmpty)
    }

    // MARK: News

    /// Reads the stream to its end.
    private func collect(_ stream: AsyncThrowingStream<NewsEvent, any Error>) async -> (events: [NewsEvent], error: GatewayError?) {
        var events: [NewsEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
        } catch {
            return (events, error as? GatewayError)
        }
        return (events, nil)
    }

    @Test func holdsAConnectionForNews() async throws {
        let server = StubServer()
        server.answer("/v1/events", with: .response(StubResponse(chunks: [
            ": hello\n\n",
            sse("news", #"{"id":"n12","kind":"result","expires_seconds":1800}"#),
            sse("weather", "{}") + sse("news", "broken") + ": still here\n\n",
            sse("gone", #"{"id":"n12"}"#),
        ])))

        let result = await collect(makeClient(server, token: "secret").news(sessionID: "session-1", wearing: "w-1"))

        #expect(result.events == [.opened, .news(News(id: "n12", lifetime: .seconds(1_800))), .gone(id: "n12")])
        #expect(result.error == nil)
        let sent = try #require(server.requests.first)
        #expect(sent.method == "GET")
        #expect(sent.query == "session_id=session-1&wearing=w-1")
        #expect(sent.header("Authorization") == "Bearer secret")
        #expect(sent.header("Accept") == "text/event-stream")
        // Two comments of the gateway may get lost before the connection counts as dead.
        #expect(sent.timeout == 120)
    }

    @Test(arguments: [(404, GatewayError.Code.notFound), (401, .invalidResponse), (500, .invalidResponse)])
    func onlyA404SaysThatTheGatewayKnowsNoNews(status: Int, code: GatewayError.Code) async {
        let server = StubServer()
        server.answer("/v1/events", with: .response(StubResponse(status: status, chunks: [#"{"detail":"no"}"#])))

        let result = await collect(makeClient(server).news(sessionID: "session-1", wearing: "w-1"))

        #expect(result.events.isEmpty)
        #expect(result.error?.code == code)
    }

    @Test func closesTheConnectionForNewsWhenTheReaderIsCancelled() async {
        let server = StubServer()
        server.answer("/v1/events", with: .response(StubResponse(chunks: [StubResponse.padding], ending: .holdOpen)))
        let opened = OSAllocatedUnfairLock(initialState: false)
        let reader = Task { [client = makeClient(server)] in
            for try await _ in client.news(sessionID: "session-1", wearing: "w-1") {
                opened.withLock { $0 = true }
            }
        }
        while !opened.withLock({ $0 }) {
            await Task.yield()
        }

        reader.cancel()

        #expect(await server.waitForStopLoading())
    }
}

private extension TurnEvent {
    /// A short name of the case, for tests that check only the order of the kinds.
    var kindForTest: String {
        switch self {
        case .turnStarted: "turn"
        case .delta: "delta"
        case .audio: "audio"
        case .look: "look"
        case .measure: "measure"
        case .confirm: "confirm"
        case .done: "done"
        case .failed: "failed"
        }
    }
}
