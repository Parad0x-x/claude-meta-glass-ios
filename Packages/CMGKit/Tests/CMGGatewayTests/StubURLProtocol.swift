import Foundation
import os

/// What a `StubServer` does when a request for one path arrives.
enum StubOutcome: Sendable {
    /// The connection fails before any response. This is the error of a gateway that cannot be reached.
    case failure(URLError.Code)
    /// The server answers with a status and a body.
    case response(StubResponse)
}

/// A canned answer of a `StubServer`.
struct StubResponse: Sendable {
    /// What happens after the last chunk.
    enum Ending: Sendable {
        /// The server ends the body. The connection is complete.
        case finish
        /// The server sends no more and keeps the connection open, as a gateway that is still thinking.
        /// Only a cancel by the client ends it. The stub then gets `stopLoading()`.
        case holdOpen
        /// The connection breaks in the middle of the body.
        case fail(URLError.Code)
    }

    /// A comment line of the SSE format, with an empty line after it. A client ignores it.
    ///
    /// Put it first in the body of a response that stays open. URLSession gives the response of a custom
    /// URLProtocol to its client only after 512 bytes of body came, unless the response ends. A real
    /// connection has no such wait: a probe against a local server showed that each event arrives at once.
    /// Without the padding, a test that holds the response open waits for ever.
    static let padding = ": " + String(repeating: "-", count: 600) + "\n\n"

    var status: Int
    var chunks: [Data]
    var ending: Ending

    /// A response with the body in the given chunks. Each chunk is delivered by its own call to the client.
    init(status: Int = 200, chunks: [String], ending: Ending = .finish) {
        self.status = status
        self.chunks = chunks.map { Data($0.utf8) }
        self.ending = ending
    }

    /// A response with chunks of raw bytes. Use it to cut a body inside a character.
    init(status: Int = 200, byteChunks: [Data], ending: Ending = .finish) {
        self.status = status
        self.chunks = byteChunks
        self.ending = ending
    }
}

/// A request that reached a `StubServer`, as the server saw it.
struct RecordedRequest: Sendable {
    let method: String
    let path: String
    let query: String?
    let headers: [String: String]
    let body: Data
    /// The `timeoutInterval` of the request, in seconds.
    let timeout: TimeInterval

    /// The value of a header. The name is compared without regard to letter case, as HTTP says.
    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

/// A fake gateway for URLSession tests. Each test makes its own server with its own host name.
/// `StubURLProtocol` finds the server by host, so tests can run in parallel without sharing state.
///
/// Use `makeSession()` for the client under test and `address` for its configuration.
final class StubServer: Sendable {
    private struct State {
        var outcomes: [String: StubOutcome] = [:]
        var requests: [RecordedRequest] = []
        var stopLoadingCount = 0
    }

    private struct WeakServer: Sendable {
        weak var server: StubServer?
    }

    /// The servers of the running tests, by host. A server leaves the table when the test releases it.
    private static let servers = OSAllocatedUnfairLock(initialState: [String: WeakServer]())

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// A host name that only this server answers. `.test` is reserved, so it never reaches a real network.
    let host: String

    init() {
        host = "stub-\(UUID().uuidString.lowercased()).test"
        let server = WeakServer(server: self)
        Self.servers.withLock { $0[host] = server }
    }

    deinit {
        let host = host
        Self.servers.withLock { _ = $0.removeValue(forKey: host) }
    }

    static func server(forHost host: String) -> StubServer? {
        servers.withLock { $0[host]?.server }
    }

    /// The address to give to `GatewayConfiguration`.
    var address: String {
        "http://\(host)"
    }

    /// Makes a session that sends every request to the stub protocol, with no cache and no cookies.
    func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// Sets what the server does for requests to `path`, for example `/v1/turns`.
    func answer(_ path: String, with outcome: StubOutcome) {
        state.withLock { $0.outcomes[path] = outcome }
    }

    /// The requests that reached the server, in order.
    var requests: [RecordedRequest] {
        state.withLock { $0.requests }
    }

    /// How many times URLSession told the stub to stop. It happens when a request is cancelled, and also
    /// after a request ended. A response with `.holdOpen` never ends on its own, so any call means a cancel.
    var stopLoadingCount: Int {
        state.withLock { $0.stopLoadingCount }
    }

    /// Waits until `stopLoading()` has been called, or until the time is over. Returns whether it was called.
    func waitForStopLoading(timeout: Duration = .seconds(5)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if stopLoadingCount > 0 {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return stopLoadingCount > 0
    }

    fileprivate func record(_ request: RecordedRequest) {
        state.withLock { $0.requests.append(request) }
    }

    fileprivate func outcome(forPath path: String) -> StubOutcome? {
        state.withLock { $0.outcomes[path] }
    }

    fileprivate func recordStopLoading() {
        state.withLock { $0.stopLoadingCount += 1 }
    }
}

/// A URLProtocol that answers from a `StubServer` and never uses the network.
/// Register it on a session with `StubServer.makeSession()`.
final class StubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let host = url.host,
              let server = StubServer.server(forHost: host),
              let outcome = server.outcome(forPath: url.path)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        server.record(RecordedRequest(
            method: request.httpMethod ?? "",
            path: url.path,
            query: url.query,
            headers: request.allHTTPHeaderFields ?? [:],
            body: bodyOfRequest(),
            timeout: request.timeoutInterval
        ))
        switch outcome {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .response(let response):
            deliver(response, for: url)
        }
    }

    override func stopLoading() {
        guard let host = request.url?.host, let server = StubServer.server(forHost: host) else {
            return
        }
        server.recordStopLoading()
    }

    private func deliver(_ response: StubResponse, for url: URL) {
        guard let httpResponse = HTTPURLResponse(
            url: url,
            statusCode: response.status,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        // Each chunk is its own call, as the network delivers a body in several pieces.
        for chunk in response.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        switch response.ending {
        case .finish:
            client?.urlProtocolDidFinishLoading(self)
        case .holdOpen:
            break
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    /// URLSession moves the body of a POST into a stream, so `httpBody` is often nil here.
    private func bodyOfRequest() -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            body.append(contentsOf: buffer[..<count])
        }
        return body
    }
}
