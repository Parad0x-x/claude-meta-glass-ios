import CMGCore
import Foundation
import Testing

struct HeartRateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func sent(_ watch: TurnWatch?) throws -> NSDictionary? {
        var request = TurnRequest(sessionID: "a", text: "What's my heart rate", locale: "en")
        request.watch = watch
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
        return object?["watch"] as? NSDictionary
    }

    @Test func theFieldHasTheKeysOfTheContract() throws {
        let held = HeartReading(beatsPerMinute: 72, taken: now.addingTimeInterval(-3.2))
        #expect(try sent(nil) == nil)
        #expect(try sent(TurnWatch(problem: nil, held: nil, now: now)) == ["ready": true])
        #expect(try sent(TurnWatch(problem: nil, needsTap: true, held: nil, now: now)) == ["ready": true, "tap": true])
        #expect(try sent(TurnWatch(problem: nil, held: held, now: now)) == ["ready": true, "heart_rate": 72, "age_seconds": 3])
        #expect(try sent(TurnWatch(problem: .notInstalled, needsTap: true, held: nil, now: now)) == ["ready": false, "problem": "not_installed"])
        #expect(try sent(TurnWatch(measured: held, now: now)) == ["heart_rate": 72, "age_seconds": 3])
        #expect(try sent(TurnWatch(error: .timeout, detail: nil)) == ["error": "timeout"])
        #expect(WatchProblem.notPaired.rawValue == "not_paired")
        #expect(WatchProblem.permission.rawValue == "permission")
        #expect(WatchFailure.allCases.map(\.rawValue) == ["not_worn", "unreachable", "permission", "timeout", "no_tap", "failed"])
    }

    @Test func aLongDetailIsCutAndAClockThatRunsAheadGivesNoNegativeAge() {
        #expect(TurnWatch(error: .failed, detail: String(repeating: "x", count: 300)).detail?.count == 200)
        #expect(TurnWatch(measured: HeartReading(beatsPerMinute: 60, taken: now.addingTimeInterval(2)), now: now).ageSeconds == 0)
    }

    @Test func aMessageSurvivesTheWayToThePhone() {
        for message in [
            WatchMessage.reading(HeartReading(beatsPerMinute: 72, taken: now)),
            .measuring,
            .failure(.notWorn, detail: "locked"),
            .failure(.failed, detail: nil),
        ] {
            #expect(WatchMessage(propertyList: message.propertyList) == message)
            #expect(PropertyListSerialization.propertyList(message.propertyList, isValidFor: .binary))
        }
        #expect(WatchMessage(propertyList: ["error": "from a newer app"]) == .failure(.failed, detail: nil))
        #expect(WatchMessage(propertyList: ["heart_rate": 72]) == nil)
    }
}
