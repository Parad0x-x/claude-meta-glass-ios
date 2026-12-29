import Foundation

// "Is that you?", asked on the watch or the phone when the gateway is not sure who speaks (ADR 0068).

/// What came of the question. The raw value goes to the gateway.
public enum OwnerAnswer: String, Sendable, Equatable, Encodable {
    case yes
    case no
    /// Nobody answered in time, or the question could not be shown.
    case timeout
}

/// Asks the owner on their own device. The app target has the real one, with a notification.
@MainActor
public protocol OwnerPrompt: AnyObject {
    /// False until the owner has allowed notifications.
    var isAllowed: Bool { get }

    /// Shows the question after so many seconds and waits for yes (true) or no (false). Returns nil when it could not be shown, and
    /// soon after the calling task is cancelled; then the question is gone from the screen too, or never comes.
    func ask(after seconds: Int) async -> Bool?
}

extension OwnerPrompt {
    /// Asks, and gives up when the question has been on the screen for the limit. `seconds`: how long the owner has to lock the phone
    /// before it comes (ADR 0070). A question of the gateway comes at once.
    public func answer(within limit: Duration, after seconds: Int = 0, clock: any TurnClock) async -> OwnerAnswer {
        let question = Task { await ask(after: seconds) }
        let timer = Task {
            try await clock.sleep(for: .seconds(seconds) + limit)
            question.cancel()
        }
        defer { timer.cancel() }
        let isOwner = await withTaskCancellationHandler {
            await question.value
        } onCancel: {
            question.cancel()
        }
        return isOwner.map { $0 ? .yes : .no } ?? .timeout
    }
}

/// `confirm` in `POST /v1/turns`.
public enum TurnConfirm: Sendable, Equatable, Encodable {
    /// The app can ask. JSON: `true`.
    case offered
    /// For the second request. The ID is the one of the event.
    case answered(id: String, OwnerAnswer)

    private enum CodingKeys: String, CodingKey {
        case id, answer
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .offered:
            var value = encoder.singleValueContainer()
            try value.encode(true)
        case let .answered(id, answer):
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(answer, forKey: .answer)
        }
    }
}

/// The event `confirm`: the gateway wants to know if it is the owner before it answers.
public struct ConfirmRequest: Sendable, Equatable, Decodable {
    /// Goes back with the answer, so that no other answer counts.
    public let id: String
    /// The app gives up after this time.
    public let seconds: Int

    public init(id: String, seconds: Int) {
        self.id = id
        self.seconds = seconds
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        seconds = try values.decode(Int.self, forKey: .seconds)
        guard (1...60).contains(seconds) else {
            throw DecodingError.dataCorruptedError(forKey: .seconds, in: values, debugDescription: "Not from 1 to 60.")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, seconds
    }
}
