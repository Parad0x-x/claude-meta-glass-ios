import Foundation

/// Something that Aternis wants to say without a question. It holds no words: the app fetches those when the moment is good (ADR 0066).
public struct News: Sendable, Equatable {
    public let id: String
    /// After this time it is too old to be told.
    public let lifetime: Duration

    public init(id: String, lifetime: Duration) {
        self.id = id
        self.lifetime = lifetime
    }
}

/// One event of the connection for news, `GET /v1/events`.
public enum NewsEvent: Sendable, Equatable {
    /// The gateway has accepted the connection. The client sends this one, not the gateway.
    case opened
    /// What the recogniser has to learn for questions (ADR 0068).
    case words([UncommonWord])
    case news(News)
    /// It was told in another way, or is not true any more.
    case gone(id: String)

    /// Reads one message of the stream. Nil when this app does not know it or cannot read it. The connection goes on then.
    public init?(name: String, data: String) {
        struct Fields: Decodable {
            let id: String
            let expires_seconds: Double?
        }
        struct Words: Decodable {
            let words: [UncommonWord]
        }
        if name == "words" {
            guard let list = try? JSONDecoder().decode(Words.self, from: Data(data.utf8)) else {
                return nil
            }
            self = .words(list.words)
            return
        }
        guard let fields = try? JSONDecoder().decode(Fields.self, from: Data(data.utf8)) else {
            return nil
        }
        switch (name, fields.expires_seconds) {
        case let ("news", seconds?):
            // `Duration` ends the app for a number that it cannot hold.
            self = .news(News(id: fields.id, lifetime: .seconds(min(max(seconds, 0), 86_400))))
        case ("gone", _):
            self = .gone(id: fields.id)
        default:
            return nil
        }
    }
}
