/// Why a turn failed. The app speaks the failure, because the user wears the glasses
/// and may not look at the phone. See "Turn state machine" in docs/PLAN.md.
public enum TurnFailure: Sendable, Equatable {
    /// The gateway or the network failed.
    case gateway(GatewayError)
    /// The user did not allow the microphone.
    case microphoneDenied
    /// The user did not allow speech recognition.
    case speechDenied
    /// Speech recognition failed. The text is the system error, for logs.
    case transcriber(String)
    /// The audio engine or the audio session failed. The text is the system error, for logs.
    case audio(String)

    /// The sentence the app speaks for this failure. It is short and has no technical words.
    public var spokenSentence: String {
        switch self {
        case let .gateway(error):
            Self.sentence(for: error.code)
        case .microphoneDenied:
            "The microphone is not allowed. Allow it in Settings."
        case .speechDenied:
            "Speech recognition is not allowed. Allow it in Settings."
        case .transcriber, .audio:
            Self.generic
        }
    }

    private static let generic = "Something went wrong. Please try again."

    private static func sentence(for code: GatewayError.Code) -> String {
        switch code {
        case .unreachable:
            "I can't reach the gateway."
        case .unauthorized:
            "The gateway token is wrong. Check it in Settings."
        case .notConfigured:
            "Set the gateway address and token in Settings first."
        case .timeout:
            "The gateway took too long to answer."
        case .sessionBusy:
            "I'm still busy with the last question. Try again in a moment."
        case .upstreamOverloaded:
            "Claude is busy right now. Try again in a moment."
        case .badRequest, .payloadTooLarge, .upstreamError, .notFound, .invalidResponse, .unknown:
            generic
        }
    }
}
