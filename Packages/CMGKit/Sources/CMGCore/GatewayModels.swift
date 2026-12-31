import Foundation

// The data that goes to the gateway and comes back from it. The names follow the
// gateway's API contract (`api/openapi.yaml` in the gateway repository).

/// One question for the gateway. It becomes the JSON body of `POST /v1/turns`.
public struct TurnRequest: Sendable, Equatable, Encodable {
    /// The conversation. The gateway keeps the history, the app keeps only this ID.
    public let sessionID: String
    /// What the user said, as text. Nil when the request asks for news.
    public let text: String?
    /// The ID of the news to tell. The user has said nothing then (ADR 0066).
    public let news: String?
    /// The language of the text, for example `en-US`.
    public let locale: String
    /// The time zone the phone is in, for example `America/New_York`: the gateway tells and understands times by it (ADR 0067).
    public let timeZone: String
    /// `AnswerAudio.requestFormat` asks the gateway to send the answer as sound too. Nil leaves the field out.
    public let audio: String?

    /// Only a question without media may offer a camera (ADR 0053).
    public let camera: Bool?
    /// Why the camera is not offered, so the gateway can say what to do (ADR 0059).
    public let cameraProblem: CameraProblem.Step?
    /// The reason of `cameraProblem`.
    public let cameraDetail: String?
    /// If the watch can measure, or what it measured (ADR 0064). Nil leaves the field out: there is no watch.
    public var watch: TurnWatch?
    /// If the app can read Health, or what it read, and the battery of the phone (ADR 0072). Nil leaves the field out.
    public var health: TurnHealth?
    /// If the app can ask the owner on the watch or the phone, or what came of it (ADR 0068). Nil leaves the field out.
    public var confirm: TurnConfirm?
    public let media: TurnMedia?
    /// Where the phone is, when the owner allowed it. Nil leaves the field out, and the gateway then uses no position.
    public let location: PhoneFix?
    /// How the question sounded. Only a question without media has it: the gateway knows the voice by then (ADR 0063).
    public internal(set) var voice: TurnVoice?

    public init(
        sessionID: String, text: String?, news: String? = nil, locale: String, audio: String? = nil,
        camera: Bool = false, cameraProblem: CameraProblem? = nil, media: TurnMedia? = nil, location: PhoneFix? = nil,
        voice: TurnVoice? = nil, timeZone: String = TimeZone.autoupdatingCurrent.identifier
    ) {
        self.sessionID = sessionID
        self.text = text
        self.news = news
        self.locale = locale
        self.timeZone = timeZone
        self.audio = audio
        self.location = location
        self.camera = camera && media == nil ? true : nil
        let problem = camera || media != nil ? nil : cameraProblem
        self.cameraProblem = problem?.step
        cameraDetail = problem?.detail.map(shortDetail)
        self.media = media
        self.voice = media == nil ? voice : nil
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case text
        case news
        case locale
        case timeZone = "time_zone"
        case audio
        case camera
        case cameraProblem = "camera_problem"
        case cameraDetail = "camera_detail"
        case watch
        case health
        case confirm
        case media
        case location
        case voice
    }
}

/// The voice of one question, so the gateway can tell who speaks (ADR 0063). JSONEncoder writes the sound as base64.
public struct TurnVoice: Sendable, Equatable, Encodable {
    /// The format of `data`: mono, 16 bits signed, the low byte first, 16 kHz.
    public let format = "pcm_s16le_16000"
    /// Only the parts with a voice, at most 4 seconds. Empty when nothing could be kept.
    public let data: Data
    /// Names one wearing of the glasses: another value each time they connect. It tells nothing about the glasses.
    public let wearing: String
    /// True when the question began while the app spoke, so its voice can be in `data`. Nil leaves the field out.
    public let overAnswer: Bool?

    public init(data: Data, wearing: String, isOverAnswer: Bool = false) {
        self.data = data
        self.wearing = wearing
        overAnswer = isOverAnswer ? true : nil
    }

    private enum CodingKeys: String, CodingKey {
        case format, data, wearing
        case overAnswer = "over_answer"
    }
}

/// The gateway takes at most 200 characters, and it counts Unicode scalars, not the letters on the screen.
func shortDetail(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.prefix(200)))
}

/// The result of one look. JSONEncoder writes the recording as base64 and leaves out nil fields.
public struct TurnMedia: Sendable, Equatable, Encodable {
    public let kind: LookRequest.Kind
    public let format: String?
    public let durationMilliseconds: Int?
    public let data: Data?
    public let error: String?
    /// The reason of `error`.
    public let detail: String?

    public init(kind: LookRequest.Kind, result: Result<CameraRecording, CameraFailure>, detail: String? = nil) {
        self.kind = kind
        switch result {
        case let .success(recording):
            format = "hevc"
            durationMilliseconds = Int((recording.duration / .milliseconds(1)).rounded())
            data = recording.hevc
            error = nil
            self.detail = nil
        case let .failure(failure):
            format = nil
            durationMilliseconds = nil
            data = nil
            error = failure.rawValue
            self.detail = detail.map(shortDetail)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, format, data, error, detail
        case durationMilliseconds = "duration_ms"
    }
}

/// A piece of the answer, spoken by the voice of the gateway. It is a sentence, or a part of a long one (ADR 0046).
public struct AnswerAudio: Sendable, Equatable {
    /// The value of `audio` in the request that asks for this sound.
    public static let requestFormat = "pcm_s16le_24000"
    public static let sampleRate = 24_000

    public let text: String
    /// Mono samples of 16 bits, signed, the low byte first, at `sampleRate`. Empty when there is no sound to play:
    /// then the app speaks `text`.
    public let pcm: Data

    public init(text: String, pcm: Data) {
        self.text = text
        self.pcm = pcm
    }
}

/// The numbers the gateway sends when an answer is complete.
public struct TurnSummary: Sendable, Equatable {
    /// Why Claude stopped, for example `end_turn`.
    public let stopReason: String
    /// The time until the first text from Claude. It is nil when no text came.
    public let firstTokenMilliseconds: Int?
    /// The time of the whole call to Claude.
    public let totalMilliseconds: Int

    public init(stopReason: String, firstTokenMilliseconds: Int?, totalMilliseconds: Int) {
        self.stopReason = stopReason
        self.firstTokenMilliseconds = firstTokenMilliseconds
        self.totalMilliseconds = totalMilliseconds
    }

    /// The user said goodbye, or sent the app to sleep. Then the app listens to no more questions until the next trigger (ADR 0052).
    var endsConversation: Bool {
        stopReason == "end_conversation"
    }
}

/// One event of the answer stream.
public enum TurnEvent: Sendable, Equatable {
    /// The gateway accepted the question and gave the turn an ID.
    case turnStarted(id: String)
    /// A piece of the answer text.
    case delta(String)
    /// The sound of a sentence. Its text came before, as `delta`. It comes only when the request asked for it.
    case audio(AnswerAudio)
    /// The gateway needs a recording before it can answer (ADR 0053).
    case look(LookRequest)
    /// The gateway needs a new reading of the watch (ADR 0064) or the values of Health (ADR 0072) before it can answer.
    case measure(MeasureRequest)
    /// The gateway wants to know if it is the owner before it answers (ADR 0068).
    case confirm(ConfirmRequest)
    /// The answer is complete.
    case done(TurnSummary)
    /// The gateway or Claude failed during the turn.
    case failed(GatewayError)
}

/// An error from the gateway, or a failure to reach it.
public struct GatewayError: Error, Sendable, Equatable {
    /// The error codes of the gateway contract, plus the ones the app finds itself.
    public enum Code: String, Sendable {
        case unauthorized
        case badRequest = "bad_request"
        case payloadTooLarge = "payload_too_large"
        case sessionBusy = "session_busy"
        case upstreamOverloaded = "upstream_overloaded"
        case upstreamError = "upstream_error"
        case timeout
        /// The app found it: the phone cannot reach the gateway.
        case unreachable
        /// The app found it: there is no gateway address or token yet.
        case notConfigured = "not_configured"
        /// The app found it: the gateway is too old to have news (ADR 0066).
        case notFound = "not_found"
        /// The app found it: the answer of the gateway is not valid.
        case invalidResponse = "invalid_response"
        /// A code this app version does not know.
        case unknown
    }

    public let code: Code
    /// A text for logs and the screen. The app never speaks it.
    public let message: String

    public init(code: Code, message: String) {
        self.code = code
        self.message = message
    }

    /// Reads the code as the gateway writes it, for example `session_busy`.
    /// A string that is not a known code becomes `.unknown`, so a newer gateway does not break the app.
    public init(rawCode: String, message: String) {
        self.init(code: Code(rawValue: rawCode) ?? .unknown, message: message)
    }
}
