import CMGCore
import Foundation
import Testing

struct PhoneLocationTests {
    @Test func aFixIsSentAsTheGatewayKeys() throws {
        let fix = PhoneFix(latitude: 30.27, longitude: -97.74, accuracyMeters: 65, ageSeconds: 4.5)
        let request = TurnRequest(sessionID: "a", text: "What's the weather", locale: "en", location: fix)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let sent = try #require(object["location"] as? [String: Double])
        #expect(sent == ["latitude": 30.27, "longitude": -97.74, "accuracy_meters": 65, "age_seconds": 4.5])
    }

    @Test func noFixLeavesTheFieldOut() throws {
        let request = TurnRequest(sessionID: "a", text: "What's the weather", locale: "en")
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        #expect(object["location"] == nil)
    }
}
