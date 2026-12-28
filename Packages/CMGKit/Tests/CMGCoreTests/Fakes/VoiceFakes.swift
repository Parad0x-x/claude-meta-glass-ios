import CMGCore
import Foundation
import os
import Testing

// Fakes of the voice parts of a turn. They write to the same `CallLog` as the audio fakes,
// so a test can check the order of all steps of a turn.

@MainActor
final class FakeSpeechPermission: SpeechPermission {
    private let log: CallLog
    var granted = true

    init(log: CallLog) {
        self.log = log
    }

    func request() async -> Bool {
        log.append("speech-permission")
        return granted
    }
}

@MainActor
final class FakeTranscriber: Transcriber {
    private let log: CallLog
    private var continuation: AsyncThrowingStream<TranscriptUpdate, any Error>.Continuation?
    /// True from `transcribe(locale:)` until `cancel()`.
    private(set) var isTranscribing = false
    /// The test sets it. It does not grow with the clock of the test.
    var timeSinceVoice: Duration?
    /// What the microphone has kept. A test adds to it with `speak(_:)`.
    private(set) var voice = VoiceRecording()
    var isWaitingForTheUser: Bool {
        get { voice.isWaitingForTheUser }
        set { voice.isWaitingForTheUser = newValue }
    }

    init(log: CallLog) {
        self.log = log
    }

    func transcribe(locale: String) -> AsyncThrowingStream<TranscriptUpdate, any Error> {
        log.append("transcribe(\(locale))")
        let (stream, continuation) = AsyncThrowingStream<TranscriptUpdate, any Error>.makeStream()
        self.continuation = continuation
        isTranscribing = true
        voice = VoiceRecording()
        return stream
    }

    func takeVoice() -> VoiceRecording {
        defer { voice = VoiceRecording() }
        return voice
    }

    /// A voice of half a second. All its samples have this value, so a test knows it again.
    func speak(_ value: Float) {
        [Float](repeating: value, count: 8_000).withUnsafeBufferPointer { voice.add($0, sampleRate: 16_000, isVoice: true) }
    }

    func cancel() {
        log.append("transcriber.cancel")
        voice = VoiceRecording()
        isTranscribing = false
        continuation?.finish()
        continuation = nil
    }

    /// Sends text, as if the user spoke. Does nothing after `cancel()`.
    func send(_ update: TranscriptUpdate) {
        continuation?.yield(update)
    }

    /// Ends the stream without a final text.
    func finish() {
        continuation?.finish()
    }

    /// Ends the stream with an error, as when recognition fails.
    func fail(_ error: any Error) {
        continuation?.finish(throwing: error)
    }
}

/// What the gateway gets for `FakeTranscriber.speak(_:)`.
func pcm(_ value: Float) -> Data {
    let sample = Int16((value * 32_767).rounded())
    return Data((0 ..< 8_000).flatMap { _ in [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)] })
}

/// A speaker that keeps the contract of `Speaker`: a sentence that `stopNow()` dropped never starts,
/// and `stopNow()` ends only the wait that runs at that moment.
@MainActor
final class FakeSpeaker: Speaker {
    private let log: CallLog
    var onSentenceStarted: (@MainActor () -> Void)?
    /// When set, `waitUntilFinished()` waits at this gate after logging the call, like a long sentence.
    /// `stopNow()` opens it, because the real speaker returns from the wait when it is stopped.
    /// A wait that starts later waits at the gate again. When nil, `waitUntilFinished()` returns at once.
    var finishGate: Gate?
    /// Every queued sentence, in order. `stopNow()` does not remove them, so a test can see what was queued.
    private(set) var sentences: [String] = []
    /// When true, the audio of a sentence starts as soon as it is queued. When false, the test starts
    /// the audio with `startSentence()`, as when the real voice needs a moment.
    var startsSentencesAtOnce = true
    /// The queued sentences whose audio has not started yet.
    private var waitingSentences: [String] = []

    init(log: CallLog) {
        self.log = log
    }

    /// Queues the sentence, and starts its audio when `startsSentencesAtOnce` is true.
    func enqueue(_ sentence: String) {
        log.append("speak(\(sentence))")
        sentences.append(sentence)
        if startsSentencesAtOnce {
            onSentenceStarted?()
        } else {
            waitingSentences.append(sentence)
        }
    }

    /// Logs the sound of a sentence apart from a sentence of text.
    func enqueue(_ audio: AnswerAudio) {
        log.append("play(\(audio.text), \(audio.pcm.count) bytes)")
        onSentenceStarted?()
    }

    /// Starts the audio of the next queued sentence: calls `onSentenceStarted`.
    /// Records a test issue when no sentence waits, for example because `stopNow()` dropped it.
    func startSentence(sourceLocation: SourceLocation = #_sourceLocation) {
        guard !waitingSentences.isEmpty else {
            Issue.record("No queued sentence waits to start.", sourceLocation: sourceLocation)
            return
        }
        waitingSentences.removeFirst()
        onSentenceStarted?()
    }

    func rebuild() {
        log.append("speaker.rebuild")
    }

    func waitUntilFinished() async {
        log.append("speaker.wait")
        if let finishGate {
            await finishGate.wait()
        }
    }

    /// Drops the sentences that have not started, and ends the wait that runs now.
    func stopNow() {
        log.append("speaker.stop")
        waitingSentences.removeAll()
        finishGate?.open()
    }
}

/// Remembers that the consumer cancelled an answer stream. `onTermination` can run on any thread,
/// so the value sits behind a lock.
final class StreamCancelFlag: Sendable {
    private let value = OSAllocatedUnfairLock(initialState: false)

    var isSet: Bool {
        value.withLock { $0 }
    }

    func set() {
        value.withLock { $0 = true }
    }
}

/// `GatewayClient.startTurn(_:)` is not isolated to the main actor, so it cannot be a
/// main-actor method. The coordinator calls it on the main actor, and `assumeIsolated`
/// stops the test if that changes.
@MainActor
final class FakeGateway: GatewayClient {
    private let log: CallLog
    private(set) var requests: [TurnRequest] = []
    private var continuation: AsyncThrowingStream<TurnEvent, any Error>.Continuation?
    private var lastCancelFlag: StreamCancelFlag?

    init(log: CallLog) {
        self.log = log
    }

    /// True when the consumer cancelled the answer stream of the last request: its task was cancelled,
    /// or it released the stream before the stream ended. This is how a real request is cancelled.
    var lastStreamWasCancelled: Bool {
        lastCancelFlag?.isSet ?? false
    }

    nonisolated func startTurn(_ request: TurnRequest) -> AsyncThrowingStream<TurnEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<TurnEvent, any Error>.makeStream()
        let cancelFlag = StreamCancelFlag()
        continuation.onTermination = { termination in
            if case .cancelled = termination {
                cancelFlag.set()
            }
        }
        MainActor.assumeIsolated {
            log.append("startTurn(\(request.text ?? "news \(request.news ?? "")"))")
            requests.append(request)
            self.continuation = continuation
            lastCancelFlag = cancelFlag
        }
        return stream
    }

    func checkHealth() async -> Bool {
        true
    }

    // MARK: The connection for news

    struct NewsConnection: Equatable {
        let sessionID: String
        let wearing: String
    }

    private(set) var newsConnections: [NewsConnection] = []
    private var newsContinuation: AsyncThrowingStream<NewsEvent, any Error>.Continuation?
    private var newsFlags: [StreamCancelFlag] = []

    /// The connections that nobody has closed, neither the app nor the test.
    var openNewsConnections: Int {
        newsFlags.filter { !$0.isSet }.count
    }

    var lastNewsConnectionWasClosed: Bool {
        newsFlags.last?.isSet ?? false
    }

    nonisolated func news(sessionID: String, wearing: String) -> AsyncThrowingStream<NewsEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<NewsEvent, any Error>.makeStream()
        let flag = StreamCancelFlag()
        continuation.onTermination = { _ in
            flag.set()
        }
        MainActor.assumeIsolated {
            newsConnections.append(NewsConnection(sessionID: sessionID, wearing: wearing))
            newsContinuation = continuation
            newsFlags.append(flag)
        }
        return stream
    }

    func sendNews(_ event: NewsEvent) {
        newsContinuation?.yield(event)
    }

    /// The connection breaks.
    func finishNews(throwing error: (any Error)? = nil) {
        newsContinuation?.finish(throwing: error)
    }

    /// Sends an event of the answer of the last request.
    func send(_ event: TurnEvent) {
        continuation?.yield(event)
    }

    /// Ends the answer stream of the last request, with an error when one is given.
    func finish(throwing error: (any Error)? = nil) {
        continuation?.finish(throwing: error)
        continuation = nil
    }
}

/// Lets the main-actor tasks of the code under test handle what the fakes sent.
/// Use it only before a check that something did NOT happen: there is nothing to wait for then.
/// The main actor runs its jobs in order, so a few hops are enough. 100 is far more than needed.
@MainActor
func settle() async {
    for _ in 0..<100 {
        await Task.yield()
    }
}
