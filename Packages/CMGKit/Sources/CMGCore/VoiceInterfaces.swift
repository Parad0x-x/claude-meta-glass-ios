// The voice parts of the app, as protocols. `CMGSpeech` and `CMGGateway` have the real
// versions. Tests replace them with fakes. See "Speech to text" and "Text to speech" in docs/PLAN.md.

/// What the speech recogniser hears.
public enum TranscriptUpdate: Sendable, Equatable {
    /// The text so far. It can still change.
    case partial(String)
    /// The text of the whole question. It does not change.
    case final(String)
}

/// Turns the user's speech into text.
@MainActor
public protocol Transcriber: AnyObject {
    /// Starts to listen and sends the text while the user speaks.
    /// The stream throws when recognition fails.
    func transcribe(locale: String) -> AsyncThrowingStream<TranscriptUpdate, any Error>

    /// How long ago the microphone last heard a voice, also one that said no words, such as "ummm" (ADR 0051).
    /// Nil when it heard none since the last `transcribe(locale:)`.
    var timeSinceVoice: Duration? { get }

    /// True while the app speaks and the user has said no word. Then only the last voice is kept: see
    /// `VoiceRecording.isWaitingForTheUser`. It is false again after `transcribe(locale:)` and `takeVoice()`.
    var isWaitingForTheUser: Bool { get set }

    /// Hands over the voice that was heard until now, and goes on with an empty recording (ADR 0063).
    func takeVoice() -> VoiceRecording

    /// Stops listening and drops the text and the voice.
    func cancel()
}

/// Speaks the answer, one sentence at a time. A sentence is text, or sound that the gateway made (ADR 0046).
///
/// `TurnCoordinator` depends on this contract, so every speaker must keep it:
/// - `waitUntilFinished()` returns when every sentence enqueued so far has finished playing,
///   or when `stopNow()` was called.
/// - A wait that starts after `stopNow()` waits for the sentences enqueued after it.
/// - After `stopNow()`, a sentence that it stopped or dropped never ends a later wait and never calls
///   `onSentenceStarted`, also when its audio started on another thread just before `stopNow()`.
@MainActor
public protocol Speaker: AnyObject {
    /// Called when the audio of a sentence starts to play. The first call marks the first sound.
    /// After `stopNow()`, it is never called for a sentence that `stopNow()` stopped or dropped.
    var onSentenceStarted: (@MainActor () -> Void)? { get set }

    /// Adds a sentence to the end of the queue.
    func enqueue(_ sentence: String)

    /// Adds a sentence with its sound to the end of the same queue.
    func enqueue(_ audio: AnswerAudio)

    /// Returns when every sentence enqueued so far has finished playing, or when `stopNow()` was called.
    func waitUntilFinished() async

    /// Stops the current sentence and drops the queue. A wait that runs now returns.
    func stopNow()

    /// Builds the voice again after iOS has restarted its audio services. Stops first, as `stopNow()` does.
    func rebuild()
}

public extension Speaker {
    /// A speaker that cannot play sound speaks the text.
    func enqueue(_ audio: AnswerAudio) {
        enqueue(audio.text)
    }
}

/// Sends a question to the gateway and streams the answer.
public protocol GatewayClient: Sendable {
    /// Sends the request and streams the events of the answer.
    /// The stream throws a `GatewayError` when the gateway cannot be reached.
    ///
    /// The request is cancelled when the task that reads the stream is cancelled, or when the stream is released.
    /// A `break` out of the loop while the caller still holds the stream does not cancel it.
    func startTurn(_ request: TurnRequest) -> AsyncThrowingStream<TurnEvent, any Error>

    /// Holds the connection on which the gateway says that it has news (ADR 0066). `wearing` tells it for whom.
    /// The stream throws when the connection fails, when it is dead, and `GatewayError.Code.notFound` when the gateway knows no news.
    /// It is closed in the same ways as the one of `startTurn(_:)`.
    func news(sessionID: String, wearing: String) -> AsyncThrowingStream<NewsEvent, any Error>

    /// Asks the gateway if it is up. Returns true when it answers.
    func checkHealth() async -> Bool
}

/// The speech recognition permission of iOS.
public protocol SpeechPermission: Sendable {
    /// Asks the user the first time. Later calls return the stored answer.
    /// Returns true when the app may use speech recognition.
    func request() async -> Bool
}

/// The clock of a turn. Tests replace it, so they do not wait for real time.
public protocol TurnClock: Sendable {
    /// The time since the clock was created.
    func now() -> Duration

    /// Waits for `duration`. Throws `CancellationError` when the task is cancelled.
    func sleep(for duration: Duration) async throws
}

/// The real clock. It uses `ContinuousClock`, which also counts the time the device sleeps.
public struct SystemTurnClock: TurnClock {
    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant

    public init() {
        start = clock.now
    }

    public func now() -> Duration {
        start.duration(to: clock.now)
    }

    public func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}
