import Foundation

// The heart rate on its way from the watch to the phone and to the gateway (ADR 0064). Nothing here is saved or logged.

/// One heart rate, as the watch measured it.
public struct HeartReading: Sendable, Equatable {
    /// An answer to "what's my heart rate" takes no older reading, in seconds.
    public static let freshFor: TimeInterval = 30

    public let beatsPerMinute: Int
    public let taken: Date

    public init(beatsPerMinute: Int, taken: Date) {
        self.beatsPerMinute = beatsPerMinute
        self.taken = taken
    }

    /// In seconds. The clocks of the watch and the phone can differ a little, so it is never less than zero.
    public func age(at now: Date) -> TimeInterval {
        max(0, now.timeIntervalSince(taken))
    }
}

/// Why no reading came. The raw value goes to the gateway, which says it in words.
public enum WatchFailure: String, Sendable, CaseIterable, Encodable {
    /// The watch is not on the wrist, or it is locked: watchOS does not tell the two apart.
    case notWorn = "not_worn"
    /// The phone could not start the watch app, or does not know if it started.
    case unreachable
    /// Health is not allowed for the app, on the phone or on the watch.
    case permission
    /// The watch app started, but no reading came in time.
    case timeout
    /// iOS did not let the phone start the watch app, and nobody tapped to open it (ADR 0071).
    case noTap = "no_tap"
    case failed
}

/// What the watch app tells the phone.
public enum WatchMessage: Sendable, Equatable {
    /// The watch app runs and measures. A reading may still come, or not.
    case measuring
    case reading(HeartReading)
    case failure(WatchFailure, detail: String?)

    /// WatchConnectivity takes only property lists.
    public var propertyList: [String: Any] {
        switch self {
        case .measuring:
            return ["measuring": true]
        case let .reading(reading):
            return ["heart_rate": reading.beatsPerMinute, "taken": reading.taken]
        case let .failure(failure, detail):
            var list = ["error": failure.rawValue]
            list["detail"] = detail
            return list
        }
    }

    /// Nil when it is not a message of the watch app.
    public init?(propertyList: [String: Any]) {
        if let rate = propertyList["heart_rate"] as? Int, let taken = propertyList["taken"] as? Date {
            self = .reading(HeartReading(beatsPerMinute: rate, taken: taken))
        } else if let error = propertyList["error"] as? String {
            // A newer watch app may know more reasons.
            self = .failure(WatchFailure(rawValue: error) ?? .failed, detail: propertyList["detail"] as? String)
        } else if propertyList["measuring"] as? Bool == true {
            self = .measuring
        } else {
            return nil
        }
    }
}

/// The step that is missing before the watch can measure. The raw value goes to the gateway, which says it in words.
public enum WatchProblem: String, Sendable, Encodable {
    case notPaired = "not_paired"
    case notInstalled = "not_installed"
    case permission
}

/// What a question says about the watch: `watch` in `POST /v1/turns`. JSONEncoder leaves out nil fields.
public struct TurnWatch: Sendable, Equatable, Encodable {
    /// Nil in the second request: that one brings the result of a measurement and offers no other.
    public let ready: Bool?
    public let problem: WatchProblem?
    /// True when a measurement needs a tap on the watch, so that the gateway can say it at once. Else nil.
    public let tap: Bool?
    public let heartRate: Int?
    public let ageSeconds: Int?
    public let error: WatchFailure?
    /// The reason of `error`.
    public let detail: String?

    /// For a question. `held` is a reading that the phone has already.
    public init(problem: WatchProblem?, needsTap: Bool = false, held: HeartReading?, now: Date) {
        ready = problem == nil
        self.problem = problem
        tap = problem == nil && needsTap ? true : nil
        heartRate = held?.beatsPerMinute
        ageSeconds = held.map { Int($0.age(at: now).rounded()) }
        error = nil
        detail = nil
    }

    /// For the second request, after a measurement.
    public init(measured: HeartReading, now: Date) {
        ready = nil
        problem = nil
        tap = nil
        heartRate = measured.beatsPerMinute
        ageSeconds = Int(measured.age(at: now).rounded())
        error = nil
        detail = nil
    }

    /// For the second request, when no reading came.
    public init(error: WatchFailure, detail: String?) {
        ready = nil
        problem = nil
        tap = nil
        heartRate = nil
        ageSeconds = nil
        self.error = error
        self.detail = detail.map(shortDetail)
    }

    private enum CodingKeys: String, CodingKey {
        case ready, problem, tap, error, detail
        case heartRate = "heart_rate"
        case ageSeconds = "age_seconds"
    }
}

/// The event `measure`: the gateway needs a new reading, or the values of Health, before it can answer.
public struct MeasureRequest: Sendable, Equatable, Decodable {
    public enum Kind: String, Sendable, Decodable {
        case heartRate = "heart_rate"
        /// The values that Health on the phone has already (ADR 0072).
        case health
    }

    public let kind: Kind
    /// The app gives up after this time.
    public let seconds: Int

    public init(kind: Kind = .heartRate, seconds: Int) {
        self.kind = kind
        self.seconds = seconds
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(Kind.self, forKey: .kind)
        seconds = try values.decode(Int.self, forKey: .seconds)
        guard (1...60).contains(seconds) else {
            throw DecodingError.dataCorruptedError(forKey: .seconds, in: values, debugDescription: "Not from 1 to 60.")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind, seconds
    }
}
