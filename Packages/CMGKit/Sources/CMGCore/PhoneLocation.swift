import Foundation

/// Where the phone is, as the gateway takes it. The phone measures how old the fix is, so the gateway needs no clock in common with it.
public struct PhoneFix: Sendable, Equatable, Encodable {
    public let latitude: Double
    public let longitude: Double
    public let accuracyMeters: Double
    public let ageSeconds: Double

    public init(latitude: Double, longitude: Double, accuracyMeters: Double, ageSeconds: Double) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.ageSeconds = ageSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case latitude
        case longitude
        case accuracyMeters = "accuracy_meters"
        case ageSeconds = "age_seconds"
    }
}

/// Gives the position for one question, or nil when the owner has not allowed it or no fix comes in time.
@MainActor
public protocol PhoneLocating: AnyObject {
    func currentFix() async -> PhoneFix?
}
