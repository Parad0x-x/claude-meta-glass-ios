import CMGCore
import Foundation
import Testing

struct HealthSummaryTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }()

    /// A time in March 2027. The clocks change on the 14th.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private func nights(_ pieces: [SleepPiece]) -> [String: HealthSleep] {
        HealthSleep.nights(from: pieces, in: calendar)
    }

    private func night(_ minutes: Int, deep: Int = 0, rem: Int = 0, _ from: String, _ to: String) -> HealthSleep? {
        var night = nights([SleepPiece(.other, start: at(1, 1), end: at(1, 2))])["2027-03-01"]
        night?.minutes = minutes
        night?.deepMinutes = deep
        night?.remMinutes = rem
        night?.from = from
        night?.to = to
        return night
    }

    @Test func theDaysAreTwoWeeksAndSurviveAChangeOfTheClock() {
        let starts = HealthSummary.starts(until: at(20, 15), in: calendar)
        #expect(starts.count == 14)
        #expect(starts.map { HealthSummary.day(of: $0, in: calendar) }.first == "2027-03-07")
        #expect(starts.map { HealthSummary.day(of: $0, in: calendar) }.last == "2027-03-20")
        #expect(starts.allSatisfy { HealthSummary.time(of: $0, in: calendar) == "00:00" })
    }

    @Test func aNightBelongsToTheDayOnWhichItEnds() {
        let result = nights([
            SleepPiece(.other, start: at(3, 23, 40), end: at(4, 1)),
            SleepPiece(.deep, start: at(4, 1), end: at(4, 2)),
            // Awake for 20 minutes.
            SleepPiece(.rem, start: at(4, 2, 20), end: at(4, 3, 5)),
            SleepPiece(.other, start: at(4, 3, 5), end: at(4, 7, 5)),
        ])
        #expect(result == ["2027-03-04": night(425, deep: 60, rem: 45, "23:40", "07:05")])
    }

    @Test func twoAppsForOneNightCountOnce() {
        let result = nights([
            SleepPiece(.other, start: at(4, 0), end: at(4, 6)),
            SleepPiece(.deep, start: at(4, 1), end: at(4, 2)),
            SleepPiece(.other, start: at(4, 5), end: at(4, 7)),
        ])
        #expect(result == ["2027-03-04": night(420, deep: 60, "00:00", "07:00")])
    }

    @Test func aNapIsNoNight() {
        #expect(nights([SleepPiece(.other, start: at(4, 14), end: at(4, 15))]).isEmpty)
        #expect(nights([SleepPiece(.other, start: at(4, 19), end: at(4, 20))]).isEmpty)
        // Two hours awake in the middle of the night, and then a late morning.
        let result = nights([
            SleepPiece(.other, start: at(4, 0, 30), end: at(4, 2)),
            SleepPiece(.other, start: at(4, 4), end: at(4, 12, 30)),
        ])
        #expect(result == ["2027-03-04": night(600, "00:30", "12:30")])
    }

    @Test func aNightKeepsTheClockOfThePlaceWhereItWasSlept() {
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
        let home = calendar.timeZone
        let night = SleepPiece(.other, start: at(3, 23, 30), end: at(4, 7, 30), zone: home)
        let nap = SleepPiece(.other, start: at(4, 19), end: at(4, 21), zone: home)
        #expect(HealthSleep.nights(from: [night, nap], in: tokyo) == nights([night]))
        #expect(nights([night])["2027-03-04"]?.from == "23:30")
        // An app that does not write down the zone: eight hours are a night at any time of the day.
        let bare = HealthSleep.nights(from: [SleepPiece(.other, start: at(3, 23, 30), end: at(4, 7, 30))], in: tokyo)
        #expect(bare.values.map(\.minutes) == [480])
    }

    @Test func awakeForAnHourAfterAnEarlyStartIsStillOneNight() {
        let result = nights([
            SleepPiece(.other, start: at(3, 21), end: at(3, 23)),
            SleepPiece(.other, start: at(4, 0, 10), end: at(4, 6)),
        ])
        #expect(result == ["2027-03-04": night(470, "21:00", "06:00")])
        // A nap before dinner stays a nap.
        let nap = nights([
            SleepPiece(.other, start: at(3, 18), end: at(3, 19)),
            SleepPiece(.other, start: at(3, 23), end: at(4, 7)),
        ])
        #expect(nap == ["2027-03-04": night(480, "23:00", "07:00")])
    }

    @Test func noonIsLocalEvenWhenTheClocksChange() {
        #expect(nights([SleepPiece(.other, start: at(14, 12, 15), end: at(14, 13))]).isEmpty)
        let fall = calendar.date(from: DateComponents(year: 2027, month: 11, day: 7, hour: 11, minute: 30)) ?? .distantPast
        #expect(nights([SleepPiece(.other, start: fall, end: fall.addingTimeInterval(3600))])["2027-11-07"]?.minutes == 60)
        #expect(nights([SleepPiece(.other, start: at(13, 23), end: at(14, 7))])["2027-03-14"]?.minutes == 420)
    }

    @Test func conflictingStagesCannotAddUpToMoreThanSleep() {
        let sleep = nights([
            SleepPiece(.deep, start: at(3, 23), end: at(4, 1)),
            SleepPiece(.rem, start: at(4, 0), end: at(4, 2)),
        ])["2027-03-04"]
        #expect(sleep?.minutes == 180)
        #expect(sleep?.deepMinutes == 60)
        #expect(sleep?.remMinutes == 60)
    }

    @Test func aPieceWithoutLengthIsNothing() {
        #expect(nights([SleepPiece(.other, start: at(4, 2), end: at(4, 2)), SleepPiece(.deep, start: at(4, 3), end: at(4, 2))]).isEmpty)
        #expect(nights([]).isEmpty)
    }

    @Test func settingsShowsWhatHealthGave() {
        var day = HealthDay(day: "2027-03-04")
        day.steps = 0
        let found = HealthSummary(days: [HealthDay(day: "2027-03-03"), day], weight: HealthWeight(kilograms: 72.5, day: "2027-03-01")).found
        #expect(found.yes == ["steps", "weight"])
        #expect(found.no.count == 8)
    }

    @Test func theFieldHasTheKeysOfTheContract() throws {
        func sent(_ health: TurnHealth?) throws -> NSDictionary? {
            var request = TurnRequest(sessionID: "a", text: "How many steps today", locale: "en")
            request.health = health
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
            return object?["health"] as? NSDictionary
        }
        let now = at(4, 12)
        #expect(try sent(nil) == nil)
        #expect(try sent(TurnHealth(isAsked: true, battery: PhoneBattery(percent: 64, isCharging: true)))
            == ["ready": true, "battery": 64, "charging": true])
        #expect(try sent(TurnHealth(isAsked: false, battery: nil)) == ["ready": false, "problem": "permission"])
        #expect(try sent(TurnHealth(failure: HealthFailure(.locked, detail: String(repeating: "x", count: 300))))
            == ["error": "locked", "detail": String(repeating: "x", count: 200)])
        #expect(HealthFailure.Reason.allCases.map(\.rawValue) == ["locked", "permission", "timeout", "failed"])

        var day = HealthDay(day: "2027-03-04")
        day.steps = 6_200
        day.distanceMeters = 4_300
        day.activeCalories = 410
        day.exerciseMinutes = 22
        day.restingHeartRate = 58
        day.heartRate = HealthRange(low: 49, average: 71, high: 141)
        day.sleep = night(425, deep: 60, rem: 45, "23:40", "07:05")
        day.rings = HealthRings(move: 410, moveGoal: 500, exercise: 22, exerciseGoal: 30, stand: 8, standGoal: 12)
        let values = HealthSummary(
            days: [day], weight: HealthWeight(kilograms: 72.5, day: "2027-03-01"),
            workouts: [HealthWorkout(kind: "running", day: "2027-03-03", time: "18:02", minutes: 32, calories: nil, distanceMeters: 5_000)]
        )
        let expected: NSDictionary = [
            "age_seconds": 1_200, "detail": "code 6",
            "values": [
                "days": [[
                    "day": "2027-03-04", "steps": 6_200, "distance_meters": 4_300, "active_calories": 410, "exercise_minutes": 22,
                    "resting_heart_rate": 58, "heart_rate": ["low": 49, "average": 71, "high": 141],
                    "sleep": ["minutes": 425, "deep_minutes": 60, "rem_minutes": 45, "from": "23:40", "to": "07:05"],
                    "rings": ["move": 410, "move_goal": 500, "exercise": 22, "exercise_goal": 30, "stand": 8, "stand_goal": 12],
                ]],
                "weight": ["kilograms": 72.5, "day": "2027-03-01"],
                "workouts": [["kind": "running", "day": "2027-03-03", "time": "18:02", "minutes": 32, "distance_meters": 5_000]],
            ],
        ]
        let failure = HealthFailure(.failed, detail: "code 6")
        #expect(try sent(TurnHealth(values: values, taken: now.addingTimeInterval(-1_200), now: now, failure: failure)) == expected)
        #expect(TurnHealth(values: values, taken: now.addingTimeInterval(60), now: now, failure: nil).ageSeconds == 0)
    }

    @Test func theGatewayCanAskForHealth() throws {
        let request = try JSONDecoder().decode(MeasureRequest.self, from: Data(#"{"kind":"health","seconds":8}"#.utf8))
        #expect(request == MeasureRequest(kind: .health, seconds: 8))
    }
}
