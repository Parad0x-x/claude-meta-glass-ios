import CMGCore
import Foundation

/// The gateway client that talks HTTP. It sends the question with `POST /v1/turns` and turns the SSE
/// (server-sent events) answer into `TurnEvent`s. The contract is `api/openapi.yaml` in the gateway repository.
///
/// How the stream ends:
/// - The gateway sends `done`: the stream yields `.done` and finishes.
/// - The gateway sends an `error` event: the stream yields `.failed` and finishes. The turn has failed,
///   but the connection worked, so this is not a thrown error.
/// - The request fails before any event (no configuration, no connection, a status other than 200):
///   the stream throws a `GatewayError`. A cancelled request throws `CancellationError`.
/// - No bytes come for 20 seconds (180 with a recording): before the headers, the stream throws `GatewayError(.unreachable)`;
///   in the body, it throws `GatewayError(.timeout)` (ADR 0026).
/// - The body ends without `done` or `error`, or the gateway sends bad data: the stream throws
///   `GatewayError(.invalidResponse)`. A cut connection must not look like a finished answer.
///
/// How the request is cancelled (this is how barge-in, the user interrupts the answer, reaches the gateway):
/// - The task that reads the stream is cancelled. This is the way to interrupt an answer: cancel that task.
/// - The stream is released: no reference to it is left.
///
/// In both cases the connection closes, and the gateway stops the call to Claude.
///
/// A `break` out of the `for try await` loop does not cancel the request while the caller still holds the
/// stream, for example in a local value or a property. `AsyncThrowingStream` ends the request only when
/// the reading task is cancelled or the stream is released. Until then the request keeps running and
/// its events are buffered without limit. So do not rely on `break`. Cancel the task, or release the stream.
public final class HTTPGatewayClient: GatewayClient {
    /// The largest part of a stream that may arrive without a complete message, in bytes.
    /// An `audio` message has a whole sentence in base64, about 64 KB for each second of speech, so this is about 2 minutes.
    static let defaultMaxMessageBytes = 8 * 1_048_576
    /// How much of an error body is read, in bytes.
    private static let maxErrorBodyBytes = 64 * 1024
    /// The time `checkHealth()` waits for an answer, in seconds.
    private static let healthTimeout: TimeInterval = 5
    /// The time a turn request waits for its next bytes, in seconds (ADR 0026). URLSession starts this wait again
    /// with every byte that arrives. The gateway sends its headers at once and a comment line every 15 seconds,
    /// so a working gateway never reaches it. The default of 60 seconds would keep the user waiting, because
    /// the talk button is off while the app thinks (ADR 0032).
    private static let turnTimeout: TimeInterval = 20
    /// The server reads the whole recording before sending headers. Do not depend on outgoing bytes
    /// resetting the wait for incoming data on a slow mobile connection (ADR 0055).
    private static let recordingTimeout: TimeInterval = 180
    /// The gateway sends a comment on the connection for news about every 50 seconds. Without one for this long, in seconds, the
    /// connection is dead (ADR 0066).
    private static let newsTimeout: TimeInterval = 120

    private let configuration: @Sendable () -> GatewayConfiguration?
    private let session: URLSession
    private let maxMessageBytes: Int

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - configuration: Returns the address and the token. The client calls it at the start of every request,
    ///     so a change in Settings applies at once, and the client keeps no copy of the token (ADR 0019).
    ///     It returns nil when the user has not set the gateway up. It must be quick and safe to call from any thread.
    ///   - session: The URL session for the requests. Tests give it a session with a stub network.
    public convenience init(
        configuration: @escaping @Sendable () -> GatewayConfiguration?,
        session: URLSession = .shared
    ) {
        self.init(configuration: configuration, session: session, maxMessageBytes: Self.defaultMaxMessageBytes)
    }

    /// Creates a client with a set limit for one message. Tests use a small limit.
    init(
        configuration: @escaping @Sendable () -> GatewayConfiguration?,
        session: URLSession,
        maxMessageBytes: Int
    ) {
        self.configuration = configuration
        self.session = session
        self.maxMessageBytes = maxMessageBytes
    }

    // MARK: GatewayClient

    /// Sends `POST /v1/turns` and streams the events of the answer. The request starts when this method is called.
    /// It is cancelled when the task that reads the stream is cancelled, or when the stream is released.
    /// A `break` while the caller still holds the stream does not cancel it. See the type comment for how the stream ends.
    public func startTurn(_ request: TurnRequest) -> AsyncThrowingStream<TurnEvent, any Error> {
        Self.stream { try await self.run(request, into: $0) }
    }

    /// Sends `GET /v1/events` and streams what the gateway says about its news. It ends as `startTurn(_:)` does. A message that the app
    /// cannot read is skipped.
    public func news(sessionID: String, wearing: String) -> AsyncThrowingStream<NewsEvent, any Error> {
        Self.stream { try await self.holdNews(sessionID: sessionID, wearing: wearing, into: $0) }
    }

    private static func stream<Event: Sendable>(
        _ work: @escaping @Sendable (AsyncThrowingStream<Event, any Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<Event, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await work(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.failure(from: error))
                }
            }
            // AsyncThrowingStream calls this when the reading task is cancelled or when the stream is released.
            // A plain `break` does not call it while the stream is still held. Cancelling the task cancels the request.
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Sends `GET /healthz`. Returns true only for the status 200. Any error, and a missing configuration, give false.
    /// The request waits 5 seconds at most.
    public func checkHealth() async -> Bool {
        guard let configuration = configuration() else {
            return false
        }
        // `/healthz` needs no authentication, so the request carries no token.
        var urlRequest = URLRequest(
            url: configuration.baseURL.appending(path: "healthz"),
            timeoutInterval: Self.healthTimeout
        )
        urlRequest.httpMethod = "GET"
        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            // Only the status matters. Cancelling closes the connection without reading the body.
            bytes.task.cancel()
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    // MARK: The turn

    /// Sends the request and yields the events until the turn ends. Returns after `done` or an `error` event.
    private func run(
        _ request: TurnRequest,
        into continuation: AsyncThrowingStream<TurnEvent, any Error>.Continuation
    ) async throws {
        // The configuration is read here, for this request only. The token stays in this function.
        guard let configuration = configuration() else {
            throw GatewayError(code: .notConfigured, message: "The gateway address or token is not set.")
        }
        let urlRequest = try Self.makeTurnRequest(request, configuration: configuration)
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await session.bytes(for: urlRequest)
        } catch let error as URLError where error.code == .timedOut {
            // No headers came in time. The gateway sends them at once, so it was not reached: for example
            // the Mac sleeps, or the Wi-Fi loses the packets. A time-out later, in the body, stays `timeout`.
            throw GatewayError(
                code: .unreachable,
                message: "The gateway did not answer within \(Int(urlRequest.timeoutInterval)) seconds."
            )
        }
        // Whatever ends the work, the request is cancelled, so the connection does not stay open.
        defer { bytes.task.cancel() }
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GatewayError(code: .invalidResponse, message: "The gateway did not answer with HTTP.")
        }
        guard httpResponse.statusCode == 200 else {
            throw try await Self.error(forStatus: httpResponse.statusCode, body: bytes)
        }
        try await readEvents(from: bytes, into: continuation)
    }

    private static func makeTurnRequest(
        _ request: TurnRequest,
        configuration: GatewayConfiguration
    ) throws -> URLRequest {
        var urlRequest = URLRequest(
            url: configuration.baseURL.appending(path: "v1/turns"),
            timeoutInterval: request.media?.data == nil ? turnTimeout : recordingTimeout
        )
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = try JSONEncoder().encode(request)
        return urlRequest
    }

    /// Yields each event as soon as its message is complete. Returns after `done` or an `error` event.
    private func readEvents(
        from bytes: URLSession.AsyncBytes,
        into continuation: AsyncThrowingStream<TurnEvent, any Error>.Continuation
    ) async throws {
        let decoder = JSONDecoder()
        let isComplete = try await readMessages(from: bytes) { message in
            guard let event = try Self.event(from: message, decoder: decoder) else {
                return false
            }
            continuation.yield(event)
            return event.endsTurn
        }
        // The parser drops a half message, so only a complete `done` or `error` counts.
        guard isComplete else {
            throw GatewayError(
                code: .invalidResponse,
                message: "The answer ended before the gateway said that it was done."
            )
        }
    }

    /// Reads the SSE body byte by byte, until `endsStream` returns true for a message. Returns false when the body ended before.
    private func readMessages(
        from bytes: URLSession.AsyncBytes,
        until endsStream: (SSEMessage) throws -> Bool
    ) async throws -> Bool {
        var parser = SSEParser()
        var bytesSinceLastMessage = 0
        for try await byte in bytes {
            bytesSinceLastMessage += 1
            // Without this limit, a gateway that never ends a message could fill the memory of the phone.
            guard bytesSinceLastMessage <= maxMessageBytes else {
                throw GatewayError(
                    code: .invalidResponse,
                    message: "A message of the gateway is larger than \(maxMessageBytes) bytes."
                )
            }
            let messages = parser.feed(CollectionOfOne(byte))
            if !messages.isEmpty {
                bytesSinceLastMessage = 0
            }
            for message in messages where try endsStream(message) {
                return true
            }
        }
        return false
    }

    // MARK: The connection for news

    /// Holds the connection until the gateway or the reader ends it, or until nothing came for `newsTimeout`.
    private func holdNews(
        sessionID: String,
        wearing: String,
        into continuation: AsyncThrowingStream<NewsEvent, any Error>.Continuation
    ) async throws {
        guard let configuration = configuration() else {
            throw GatewayError(code: .notConfigured, message: "The gateway address or token is not set.")
        }
        var urlRequest = URLRequest(
            url: configuration.baseURL.appending(path: "v1/events").appending(queryItems: [
                URLQueryItem(name: "session_id", value: sessionID), URLQueryItem(name: "wearing", value: wearing),
            ]),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: Self.newsTimeout
        )
        urlRequest.setValue("Bearer \(configuration.token)", forHTTPHeaderField: "Authorization")
        urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: urlRequest)
        defer { bytes.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            // Nobody sees or hears the reason, so the body is not read.
            throw GatewayError(
                code: status == 404 ? .notFound : .invalidResponse, message: "The gateway answered with the status \(status ?? 0).")
        }
        continuation.yield(.opened)
        _ = try await readMessages(from: bytes) { message in
            if let event = NewsEvent(name: message.event, data: message.data) {
                continuation.yield(event)
            }
            return false
        }
    }

    /// Reads the JSON of one message. Returns nil for an event that this app does not know.
    private static func event(from message: SSEMessage, decoder: JSONDecoder) throws -> TurnEvent? {
        let data = Data(message.data.utf8)
        do {
            switch message.event {
            case "turn":
                return .turnStarted(id: try decoder.decode(TurnEventData.self, from: data).turnID)
            case "delta":
                return .delta(try decoder.decode(DeltaEventData.self, from: data).text)
            case "audio":
                return .audio(try decoder.decode(AudioEventData.self, from: data).audio)
            case "look":
                let look = try decoder.decode(LookEventData.self, from: data)
                guard (200...30_000).contains(look.milliseconds) else {
                    throw GatewayError(code: .invalidResponse, message: "The recording length is out of range.")
                }
                return .look(LookRequest(kind: look.kind, duration: .milliseconds(look.milliseconds)))
            case "measure":
                return .measure(try decoder.decode(MeasureRequest.self, from: data))
            case "confirm":
                return .confirm(try decoder.decode(ConfirmRequest.self, from: data))
            case "done":
                let done = try decoder.decode(DoneEventData.self, from: data)
                return .done(TurnSummary(
                    stopReason: done.stopReason,
                    firstTokenMilliseconds: done.timing.firstToken,
                    totalMilliseconds: done.timing.total
                ))
            case "error":
                let error = try decoder.decode(ErrorBody.self, from: data)
                return .failed(GatewayError(rawCode: error.code, message: error.message))
            default:
                return nil
            }
        } catch is DecodingError {
            throw GatewayError(
                code: .invalidResponse,
                message: "The gateway sent a '\(message.event)' event with data that is not valid."
            )
        }
    }

    // MARK: Failures

    /// Makes the error for a status other than 200. Reads the start of the body, because the gateway
    /// explains the failure there as `{"code","message"}`.
    private static func error(forStatus status: Int, body bytes: URLSession.AsyncBytes) async throws -> GatewayError {
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= maxErrorBodyBytes {
                    break
                }
            }
        } catch {
            // The status already tells what happened, so a body that breaks off is not important.
            // A cancelled task must still stop here.
            try Task.checkCancellation()
        }
        if let decoded = try? JSONDecoder().decode(ErrorBody.self, from: body) {
            return GatewayError(rawCode: decoded.code, message: decoded.message)
        }
        if status == 401 {
            return GatewayError(code: .unauthorized, message: "The gateway token is missing or wrong.")
        }
        return GatewayError(code: .invalidResponse, message: "The gateway answered with the status \(status).")
    }

    /// Maps what a request can throw to what the stream throws.
    private static func failure(from error: any Error) -> any Error {
        if error is GatewayError || error is CancellationError {
            return error
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return CancellationError()
            case .timedOut:
                // `run` maps a time-out before the headers to `unreachable`. One that reaches this point came in the body.
                return GatewayError(code: .timeout, message: "The gateway stopped sending in the middle of the answer.")
            default:
                return GatewayError(
                    code: .unreachable,
                    message: "The gateway cannot be reached: \(urlError.localizedDescription)"
                )
            }
        }
        return GatewayError(code: .unknown, message: "The request failed: \(error.localizedDescription)")
    }
}

// MARK: JSON of the gateway

// Only the fields that the app uses are read. A field that the gateway adds later does not break the app.

private struct TurnEventData: Decodable {
    let turnID: String

    private enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
    }
}

private struct DeltaEventData: Decodable {
    let text: String
}

private struct AudioEventData: Decodable {
    let text: String
    let format: String
    let sampleRate: Int
    let data: String

    private enum CodingKeys: String, CodingKey {
        case text
        case format
        case sampleRate = "sample_rate"
        case data
    }

    /// Sound that the app cannot play counts as no sound. The text is still there to speak, so the turn goes on.
    var audio: AnswerAudio {
        guard format == "pcm_s16le", sampleRate == AnswerAudio.sampleRate,
              let pcm = Data(base64Encoded: data), pcm.count >= MemoryLayout<Int16>.size
        else {
            return AnswerAudio(text: text, pcm: Data())
        }
        return AnswerAudio(text: text, pcm: pcm)
    }
}

private struct LookEventData: Decodable {
    let kind: LookRequest.Kind
    let milliseconds: Int
}

private struct DoneEventData: Decodable {
    struct Timing: Decodable {
        /// Missing when no text came.
        let firstToken: Int?
        let total: Int

        private enum CodingKeys: String, CodingKey {
            case firstToken = "first_token"
            case total
        }
    }

    let stopReason: String
    let timing: Timing

    private enum CodingKeys: String, CodingKey {
        case stopReason = "stop_reason"
        case timing = "timing_ms"
    }
}

/// The `Error` schema of the contract. It is the body of a 4xx answer and the data of an `error` event.
private struct ErrorBody: Decodable {
    let code: String
    let message: String
}

private extension TurnEvent {
    /// True for the events that end a turn: `done`, and a failure that the gateway reported.
    var endsTurn: Bool {
        switch self {
        case .done, .failed:
            true
        case .turnStarted, .delta, .audio, .look, .measure, .confirm:
            false
        }
    }
}
