import Foundation

// What the Health app of the phone knows about the last two weeks, on its way to the gateway (ADR 0072).

/// The values that the app keeps and the gateway gets. A value is nil when Health has none, or does not let the app read it: it never tells
/// the two apart.
public struct HealthSummary: Sendable, Equatable, Codable {
    /// Today and the days before it. The week before this one can begin 13 days ago.
    public static let dayCount = 14

    /// The oldest day first.
    public var days: [HealthDay]
    public var weight: HealthWeight?
    /// The newest first, from any time.
    public var workouts: [HealthWorkout]
    /// Why Health could not read one of them. The gateway then knows that a missing value says nothing.
    public var trouble: String?

    public init(days: [HealthDay], weight: HealthWeight? = nil, workouts: [HealthWorkout] = [], trouble: String? = nil) {
        self.days = days
        self.weight = weight
        self.workouts = workouts
        self.trouble = trouble
    }

    /// The beginning of each day, the oldest first.
    public static func starts(until now: Date, in calendar: Calendar) -> [Date] {
        (0..<dayCount).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now)) }
    }

    /// The names of the days and times in the values. Both are what the clock and the calendar of the phone show.
    public static func day(of date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func time(of date: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// For Settings: what the app found and what it did not. Only the owner can tell a missing permission from a missing value.
    public var found: (yes: [String], no: [String]) {
        let list: [(String, Bool)] = [
            ("steps", days.contains { $0.steps != nil }),
            ("distance", days.contains { $0.distanceMeters != nil }),
            ("active calories", days.contains { $0.activeCalories != nil }),
            ("exercise minutes", days.contains { $0.exerciseMinutes != nil }),
            ("sleep", days.contains { $0.sleep != nil }),
            ("rings", days.contains { $0.rings != nil }),
            ("heart rate", days.contains { $0.heartRate != nil }),
            ("resting heart rate", days.contains { $0.restingHeartRate != nil }),
            ("weight", weight != nil),
            ("workouts", !workouts.isEmpty),
        ]
        return (list.filter(\.1).map(\.0), list.filter { !$0.1 }.map(\.0))
    }
}

public struct HealthDay: Sendable, Equatable, Codable {
    /// For example `2026-12-30`.
    public let day: String
    public var steps: Int?
    public var distanceMeters: Int?
    public var activeCalories: Int?
    public var exerciseMinutes: Int?
    public var restingHeartRate: Int?
    public var heartRate: HealthRange?
    /// The night that ended on this day.
    public var sleep: HealthSleep?
    public var rings: HealthRings?

    public init(day: String) {
        self.day = day
    }

    private enum CodingKeys: String, CodingKey {
        case day, steps, sleep, rings
        case distanceMeters = "distance_meters"
        case activeCalories = "active_calories"
        case exerciseMinutes = "exercise_minutes"
        case restingHeartRate = "resting_heart_rate"
        case heartRate = "heart_rate"
    }
}

public struct HealthRange: Sendable, Equatable, Codable {
    public var low: Int
    public var average: Int
    public var high: Int

    public init(low: Int, average: Int, high: Int) {
        self.low = low
        self.average = average
        self.high = high
    }
}

/// The activity rings of a day: what was done, and the goal.
public struct HealthRings: Sendable, Equatable, Codable {
    public var move: Int
    public var moveGoal: Int
    public var exercise: Int
    public var exerciseGoal: Int
    public var stand: Int
    public var standGoal: Int

    public init(move: Int, moveGoal: Int, exercise: Int, exerciseGoal: Int, stand: Int, standGoal: Int) {
        self.move = move
        self.moveGoal = moveGoal
        self.exercise = exercise
        self.exerciseGoal = exerciseGoal
        self.stand = stand
        self.standGoal = standGoal
    }

    private enum CodingKeys: String, CodingKey {
        case move, exercise, stand
        case moveGoal = "move_goal"
        case exerciseGoal = "exercise_goal"
        case standGoal = "stand_goal"
    }
}

public struct HealthWeight: Sendable, Equatable, Codable {
    public var kilograms: Double
    public var day: String

    public init(kilograms: Double, day: String) {
        self.kilograms = kilograms
        self.day = day
    }
}

public struct HealthWorkout: Sendable, Equatable, Codable {
    /// In plain words, for example `running`.
    public var kind: String
    public var day: String
    /// When it began, for example `18:02`.
    public var time: String
    public var minutes: Int
    public var calories: Int?
    public var distanceMeters: Int?

    public init(kind: String, day: String, time: String, minutes: Int, calories: Int?, distanceMeters: Int?) {
        self.kind = kind
        self.day = day
        self.time = time
        self.minutes = minutes
        self.calories = calories
        self.distanceMeters = distanceMeters
    }

    private enum CodingKeys: String, CodingKey {
        case kind, day, time, minutes, calories
        case distanceMeters = "distance_meters"
    }
}

/// One piece of sleep, as a watch or an app wrote it down. Waking and lying in bed are none.
public struct SleepPiece: Sendable, Equatable {
    public enum Stage: Sendable {
        case deep, rem, other
    }

    public let stage: Stage
    public let start: Date
    public let end: Date
    /// Where it was slept, if the watch or the app wrote that down.
    public let zone: TimeZone?

    public init(_ stage: Stage, start: Date, end: Date, zone: TimeZone? = nil) {
        self.stage = stage
        self.start = start
        self.end = end
        self.zone = zone
    }
}

public struct HealthSleep: Sendable, Equatable, Codable {
    /// Awake for longer than this ends the night.
    private static let longestBreak: TimeInterval = 90 * 60
    /// Nobody naps for longer than this.
    private static let longestNap: TimeInterval = 4 * 60 * 60

    public var minutes: Int
    public var deepMinutes: Int
    public var remMinutes: Int
    /// The times on the clock when the first piece began and the last one ended, for example `23:40`.
    public var from: String
    public var to: String

    /// The nights by the day on which they ended, on the clock of the place where they were slept (ADR 0073). Short sleep that began after noon
    /// and ended on the same day is a nap and does not count.
    public static func nights(from pieces: [SleepPiece], in calendar: Calendar) -> [String: HealthSleep] {
        var nights: [String: [SleepPiece]] = [:]
        var block: [SleepPiece] = []
        var blockEnd = Date.distantPast
        func local(_ pieces: [SleepPiece]) -> Calendar {
            var local = calendar
            local.timeZone = pieces.last?.zone ?? calendar.timeZone
            return local
        }
        func close() {
            let local = local(block)
            guard let start = block.first?.start,
                  !local.isDate(start, inSameDayAs: blockEnd) || local.component(.hour, from: start) < 12
                  || blockEnd.timeIntervalSince(start) > longestNap else {
                return
            }
            nights[HealthSummary.day(of: blockEnd, in: local), default: []] += block
        }
        for piece in pieces.sorted(by: { $0.start < $1.start }) where piece.end > piece.start {
            if piece.start.timeIntervalSince(blockEnd) > longestBreak {
                close()
                block = []
            }
            block.append(piece)
            blockEnd = max(blockEnd, piece.end)
        }
        close()
        return nights.compactMapValues { pieces in
            guard let start = pieces.first?.start, let end = pieces.map(\.end).max() else {
                return nil
            }
            // If two sources disagree about the stage, only the total sleep is known for that interval.
            let deep = seconds(pieces.filter { $0.stage == .deep })
            let rem = seconds(pieces.filter { $0.stage == .rem })
            let overlap = deep + rem - seconds(pieces.filter { $0.stage != .other })
            let local = local(pieces)
            return HealthSleep(
                minutes: Int((seconds(pieces) / 60).rounded()),
                deepMinutes: Int(((deep - overlap) / 60).rounded()),
                remMinutes: Int(((rem - overlap) / 60).rounded()),
                from: HealthSummary.time(of: start, in: local),
                to: HealthSummary.time(of: end, in: local)
            )
        }
    }

    /// The watch and another app can write down the same night, so a minute counts only once.
    private static func seconds(_ pieces: [SleepPiece]) -> TimeInterval {
        var total: TimeInterval = 0
        var reached = Date.distantPast
        for piece in pieces where piece.end > reached {
            total += piece.end.timeIntervalSince(max(piece.start, reached))
            reached = piece.end
        }
        return total
    }

    private enum CodingKeys: String, CodingKey {
        case minutes, from, to
        case deepMinutes = "deep_minutes"
        case remMinutes = "rem_minutes"
    }
}

/// Why there are no new values.
public struct HealthFailure: Error, Sendable, Equatable {
    /// The raw value goes to the gateway, which says it in words.
    public enum Reason: String, Sendable, CaseIterable, Encodable {
        /// iOS closes Health some minutes after the phone was locked.
        case locked
        /// The owner was not asked yet. That one was refused, the app never learns.
        case permission
        case timeout
        case failed
    }

    public let reason: Reason
    /// For the log and the screen.
    public let detail: String?

    public init(_ reason: Reason, detail: String? = nil) {
        self.reason = reason
        self.detail = detail
    }
}

public struct PhoneBattery: Sendable, Equatable {
    public var percent: Int
    public var isCharging: Bool

    public init(percent: Int, isCharging: Bool) {
        self.percent = percent
        self.isCharging = isCharging
    }
}

/// What a question says about Health and the battery: `health` in `POST /v1/turns`. JSONEncoder leaves out nil fields.
public struct TurnHealth: Sendable, Equatable, Encodable {
    /// Nil in the second request: that one brings the values and does not offer to read them again.
    public let ready: Bool?
    public let problem: HealthFailure.Reason?
    /// In percent. It needs no permission and works while the phone is locked, so it goes along with every question.
    public internal(set) var battery: Int?
    public internal(set) var charging: Bool?
    public let values: HealthSummary?
    /// The age of `values`.
    public let ageSeconds: Int?
    public let error: HealthFailure.Reason?
    /// The reason of `error`, or why `values` are not new.
    public let detail: String?

    /// For a question.
    public init(isAsked: Bool, battery: PhoneBattery?) {
        ready = isAsked
        problem = isAsked ? nil : .permission
        self.battery = battery?.percent
        charging = battery?.isCharging
        values = nil
        ageSeconds = nil
        error = nil
        detail = nil
    }

    /// For the second request. `failure` says why the values are not new.
    public init(values: HealthSummary, taken: Date, now: Date, failure: HealthFailure?) {
        ready = nil
        problem = nil
        battery = nil
        charging = nil
        self.values = values
        // The clock of the phone can have been set back.
        ageSeconds = max(0, Int(now.timeIntervalSince(taken).rounded()))
        error = nil
        detail = failure?.detail.map(shortDetail)
    }

    /// For the second request, when there are no values at all.
    public init(failure: HealthFailure) {
        ready = nil
        problem = nil
        battery = nil
        charging = nil
        values = nil
        ageSeconds = nil
        error = failure.reason
        detail = failure.detail.map(shortDetail)
    }

    private enum CodingKeys: String, CodingKey {
        case ready, problem, battery, charging, values, error, detail
        case ageSeconds = "age_seconds"
    }
}
