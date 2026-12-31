import CMGCore
import Foundation
import HealthKit
import UIKit

/// Reads the Health app and the battery of the phone (ADR 0072). It writes nothing to Health.
@MainActor
final class PhoneHealthSource: HealthSource {
    private let reader = HKHealthStore.isHealthDataAvailable() ? HealthReader() : nil

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    var battery: PhoneBattery? {
        let device = UIDevice.current
        let level = device.batteryLevel
        guard (0...1).contains(level) else {
            return nil
        }
        return PhoneBattery(
            percent: Int((level * 100).rounded()),
            isCharging: device.batteryState == .charging || device.batteryState == .full
        )
    }

    func isAsked() async -> Bool? {
        await reader?.isAsked()
    }

    func ask() async -> String? {
        guard let reader else { return "Health is unavailable on this device." }
        return await reader.ask()
    }

    func read() async throws -> HealthSummary {
        guard let reader else { throw HealthFailure(.failed, detail: "Health is unavailable on this device.") }
        return try await reader.read()
    }
}

private extension HKQuantity {
    // HealthKit raises an Objective-C exception for an incompatible unit.
    func whole(_ unit: HKUnit, rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero) -> Int? {
        guard self.is(compatibleWith: unit) else { return nil }
        return Int(exactly: doubleValue(for: unit).rounded(rounding))
    }
}

/// The queries. They run outside the main actor, because some of the types of HealthKit may not cross over.
private struct HealthReader: Sendable {
    private static let workoutLimit = 20
    private static let types: Set<HKObjectType> = [
        HKQuantityType(.stepCount), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.appleExerciseTime), HKQuantityType(.restingHeartRate), HKQuantityType(.heartRate), HKQuantityType(.bodyMass),
        HKCategoryType(.sleepAnalysis), HKObjectType.workoutType(), HKObjectType.activitySummaryType(),
    ]
    private static let perMinute = HKUnit.count().unitDivided(by: .minute())

    private let store = HKHealthStore()

    func isAsked() async -> Bool? {
        switch try? await store.statusForAuthorizationRequest(toShare: [], read: Self.types) {
        case .shouldRequest: false
        case .unnecessary: true
        default: nil
        }
    }

    func ask() async -> String? {
        do {
            try await store.requestAuthorization(toShare: [], read: Self.types)
            return nil
        } catch {
            return Self.text(of: error)
        }
    }

    func read() async throws -> HealthSummary {
        // The days have names that the gateway knows, whatever calendar the phone shows.
        let calendar = Calendar(identifier: .gregorian)
        let starts = HealthSummary.starts(until: Date(), in: calendar)
        guard let first = starts.first, let last = starts.last else {
            throw HealthFailure(.failed, detail: "The calendar gives no days.")
        }
        let names = starts.map { HealthSummary.day(of: $0, in: calendar) }
        var trouble: String?

        /// One value of each day, in whole units.
        func daily(_ id: HKQuantityTypeIdentifier, _ options: HKStatisticsOptions, _ unit: HKUnit,
                   _ value: (HKStatistics) -> HKQuantity?) async throws -> [Int?] {
            let days = try await attempt(&trouble) { try await statistics(id, options, since: first) }
            return starts.map { start in
                days?.statistics(for: start).flatMap(value)?.whole(unit)
            }
        }
        let steps = try await daily(.stepCount, .cumulativeSum, .count()) { $0.sumQuantity() }
        let distance = try await daily(.distanceWalkingRunning, .cumulativeSum, .meter()) { $0.sumQuantity() }
        let calories = try await daily(.activeEnergyBurned, .cumulativeSum, .kilocalorie()) { $0.sumQuantity() }
        let exercise = try await daily(.appleExerciseTime, .cumulativeSum, .minute()) { $0.sumQuantity() }
        let resting = try await daily(.restingHeartRate, .discreteAverage, Self.perMinute) { $0.averageQuantity() }
        let heart = try await attempt(&trouble) {
            try await statistics(.heartRate, [.discreteMin, .discreteAverage, .discreteMax], since: first)
        }
        let nights = try await attempt(&trouble) { try await readNights(since: first, in: calendar) }
        let rings = try await attempt(&trouble) { try await readRings(from: first, to: last, in: calendar) }

        let days = starts.indices.map { index in
            var day = HealthDay(day: names[index])
            day.steps = steps[index]
            day.distanceMeters = distance[index]
            day.activeCalories = calories[index]
            day.exerciseMinutes = exercise[index]
            day.restingHeartRate = resting[index]
            day.heartRate = heart?.statistics(for: starts[index]).flatMap(range)
            day.sleep = nights?[names[index]]
            day.rings = rings?[names[index]]
            return day
        }
        let weight = try await attempt(&trouble) { try await readWeight(in: calendar) }
        let workouts = try await attempt(&trouble) { try await readWorkouts(in: calendar) }
        return HealthSummary(days: days, weight: weight ?? nil, workouts: workouts ?? [], trouble: trouble)
    }

    /// A closed store ends the reading, so that the kept values stay. Any other failure costs only the one value, and `trouble` tells it.
    private func attempt<Value>(_ trouble: inout String?, _ work: () async throws -> Value) async throws -> Value? {
        try Task.checkCancellation()
        do {
            return try await work()
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            throw HealthFailure(.locked, detail: Self.text(of: error))
        } catch let error as HKError where error.code == .errorNoData {
            return nil
        } catch {
            trouble = trouble ?? Self.text(of: error)
            return nil
        }
    }

    /// Health itself joins the samples of the watch and the phone, so no step counts twice.
    private func statistics(_ id: HKQuantityTypeIdentifier, _ options: HKStatisticsOptions, since start: Date) async throws -> HKStatisticsCollection {
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(id), predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
            options: options, anchorDate: start, intervalComponents: DateComponents(day: 1)
        )
        return try await query.result(for: store)
    }

    private func range(_ day: HKStatistics) -> HealthRange? {
        guard let low = day.minimumQuantity()?.whole(Self.perMinute), let average = day.averageQuantity()?.whole(Self.perMinute),
              let high = day.maximumQuantity()?.whole(Self.perMinute) else {
            return nil
        }
        return HealthRange(low: low, average: average, high: high)
    }

    private func readNights(since start: Date, in calendar: Calendar) async throws -> [String: HealthSleep] {
        // The first night began on the evening before.
        let evening = start.addingTimeInterval(-12 * 60 * 60)
        let query = HKSampleQueryDescriptor(
            predicates: [.categorySample(
                type: HKCategoryType(.sleepAnalysis), predicate: HKQuery.predicateForSamples(withStart: evening, end: nil)
            )],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let pieces = try await query.result(for: store).compactMap { sample -> SleepPiece? in
            guard let value = HKCategoryValueSleepAnalysis(rawValue: sample.value), HKCategoryValueSleepAnalysis.allAsleepValues.contains(value) else {
                return nil
            }
            let stage: SleepPiece.Stage = value == .asleepDeep ? .deep : value == .asleepREM ? .rem : .other
            let zone = (sample.metadata?[HKMetadataKeyTimeZone] as? String).flatMap { TimeZone(identifier: $0) }
            return SleepPiece(stage, start: sample.startDate, end: sample.endDate, zone: zone)
        }
        return HealthSleep.nights(from: pieces, in: calendar)
    }

    private func readRings(from first: Date, to last: Date, in calendar: Calendar) async throws -> [String: HealthRings] {
        // HealthKit wants the calendar inside the components.
        func parts(_ date: Date) -> DateComponents { calendar.dateComponents([.calendar, .year, .month, .day], from: date) }
        let query = HKActivitySummaryQueryDescriptor(
            predicate: HKQuery.predicate(forActivitySummariesBetweenStart: parts(first), end: parts(last))
        )
        var rings: [String: HealthRings] = [:]
        for summary in try await query.result(for: store) {
            guard let day = calendar.date(from: summary.dateComponents(for: calendar)) else {
                continue
            }
            guard let move = summary.activeEnergyBurned.whole(.kilocalorie(), rounding: .down),
                  let exercise = summary.appleExerciseTime.whole(.minute(), rounding: .down),
                  let stand = summary.appleStandHours.whole(.count()) else { continue }
            rings[HealthSummary.day(of: day, in: calendar)] = HealthRings(
                move: move, moveGoal: summary.activeEnergyBurnedGoal.whole(.kilocalorie(), rounding: .up) ?? 0,
                exercise: exercise, exerciseGoal: summary.exerciseTimeGoal?.whole(.minute(), rounding: .up) ?? 0,
                stand: stand, standGoal: summary.standHoursGoal?.whole(.count()) ?? 0
            )
        }
        return rings
    }

    private func readWeight(in calendar: Calendar) async throws -> HealthWeight? {
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)], limit: 1
        )
        let unit = HKUnit.gramUnit(with: .kilo)
        guard let sample = try await query.result(for: store).first, sample.quantity.is(compatibleWith: unit) else { return nil }
        return HealthWeight(kilograms: sample.quantity.doubleValue(for: unit), day: HealthSummary.day(of: sample.endDate, in: calendar))
    }

    private func readWorkouts(in calendar: Calendar) async throws -> [HealthWorkout] {
        let query = HKSampleQueryDescriptor(
            predicates: [.workout()], sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: Self.workoutLimit * 5
        )
        // A heart rate measurement that was broken off can leave a workout of our own watch app behind.
        let own = Bundle.main.bundleIdentifier ?? "-"
        return try await query.result(for: store).filter {
            !$0.sourceRevision.source.bundleIdentifier.hasPrefix(own)
        }.prefix(Self.workoutLimit).map { workout in
            func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit) -> Int? {
                workout.statistics(for: HKQuantityType(id))?.sumQuantity()?.whole(unit)
            }
            return HealthWorkout(
                kind: Self.name(of: workout.workoutActivityType),
                day: HealthSummary.day(of: workout.startDate, in: calendar), time: HealthSummary.time(of: workout.startDate, in: calendar),
                minutes: Int((workout.duration / 60).rounded()), calories: sum(.activeEnergyBurned, .kilocalorie()),
                distanceMeters: sum(.distanceWalkingRunning, .meter()) ?? sum(.distanceCycling, .meter()) ?? sum(.distanceSwimming, .meter())
            )
        }
    }

    /// The gateway puts these words into its answer, so a kind without a name of its own is only "other".
    private static func name(of activity: HKWorkoutActivityType) -> String {
        switch activity {
        case .running: "running"
        case .walking: "walking"
        case .hiking: "hiking"
        case .cycling: "cycling"
        case .swimming: "swimming"
        case .rowing: "rowing"
        case .elliptical: "elliptical"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "strength"
        case .coreTraining: "core"
        case .highIntensityIntervalTraining: "interval"
        case .mixedCardio: "cardio"
        case .stairClimbing, .stairs, .stepTraining: "stairs"
        case .jumpRope: "jump rope"
        case .yoga: "yoga"
        case .pilates: "pilates"
        case .flexibility: "stretching"
        case .cooldown: "cooldown"
        case .cardioDance, .socialDance: "dance"
        case .basketball: "basketball"
        case .soccer: "soccer"
        case .americanFootball: "football"
        case .baseball: "baseball"
        case .volleyball: "volleyball"
        case .tennis: "tennis"
        case .tableTennis: "table tennis"
        case .badminton: "badminton"
        case .pickleball: "pickleball"
        case .cricket: "cricket"
        case .golf: "golf"
        case .bowling: "bowling"
        case .boxing: "boxing"
        case .kickboxing: "kickboxing"
        case .martialArts: "martial arts"
        case .climbing: "climbing"
        default: "other"
        }
    }

    /// As in `PhoneWatchLink`: the code is what one can search for.
    private static func text(of error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code): \(error.localizedDescription)"
    }
}
