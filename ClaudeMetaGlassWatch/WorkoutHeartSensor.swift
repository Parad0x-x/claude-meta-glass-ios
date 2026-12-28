import CMGCore
import Foundation
import HealthKit
import LocalAuthentication

/// The heart rate sensor. watchOS measures every few seconds only during a workout session, so this runs one and never saves it
/// (ADR 0064).
@MainActor
final class WorkoutHeartSensor: NSObject, HeartSensor, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    var onReading: (@MainActor (HeartReading) -> Void)?
    var onEnded: (@MainActor (String) -> Void)?
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?

    var isAllowed: Bool {
        store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized
    }

    /// watchOS shows its sheet only the first time. `isAllowed` tells the result.
    func askPermission() async {
        try? await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [HKQuantityType(.heartRate)])
    }

    func newest(since date: Date) async -> HeartReading? {
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(
                type: HKQuantityType(.heartRate),
                predicate: HKQuery.predicateForSamples(withStart: date, end: nil)
            )],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1
        )
        // An error is the same as no reading: then the session measures.
        guard let sample = try? await query.result(for: store).first else {
            return nil
        }
        return reading(sample.quantity, taken: sample.endDate)
    }

    func start() throws {
        let workout = HKWorkoutConfiguration()
        workout.activityType = .mindAndBody
        workout.locationType = .indoor
        let session = try HKWorkoutSession(healthStore: store, configuration: workout)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: workout)
        session.delegate = self
        builder.delegate = self
        self.session = session
        let now = Date()
        session.startActivity(with: now)
        Task {
            do {
                try await builder.beginCollection(at: now)
            } catch {
                ended(session, because: error.localizedDescription)
            }
        }
    }

    func stop() {
        guard let session else {
            return
        }
        // Cleared first, so the end that we asked for is not reported.
        self.session = nil
        finish(session)
    }

    func endLostSession() async {
        if let lost = try? await store.recoverActiveWorkoutSession(), lost !== session {
            finish(lost)
        }
    }

    func wristProblem() async -> String? {
        let context = LAContext()
        // Never show the passcode screen. Without it watchOS says yes only when the watch was unlocked and not taken off since.
        context.interactionNotAllowed = true
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthenticationWithWristDetection, localizedReason: "Check that you wear the watch")
            return nil
        } catch LAError.notInteractive {
            return "The watch is locked, not on the wrist, or its wrist detection is off."
        } catch {
            // For example no passcode is set. Then nobody knows.
            return nil
        }
    }

    private func finish(_ session: HKWorkoutSession) {
        session.end()
        session.associatedWorkoutBuilder().discardWorkout()
    }

    private func ended(_ session: HKWorkoutSession, because reason: String) {
        if session === self.session {
            onEnded?(reason)
        }
    }

    private func read(_ builder: HKLiveWorkoutBuilder) {
        guard let heartRate = builder.statistics(for: HKQuantityType(.heartRate)),
              let quantity = heartRate.mostRecentQuantity(),
              let taken = heartRate.mostRecentQuantityDateInterval()?.end else {
            return
        }
        onReading?(reading(quantity, taken: taken))
    }

    private func reading(_ quantity: HKQuantity, taken: Date) -> HeartReading {
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        return HeartReading(beatsPerMinute: Int(quantity.doubleValue(for: perMinute).rounded()), taken: taken)
    }

    // MARK: The delegates. HealthKit calls them on its own queue.

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        guard collectedTypes.contains(HKQuantityType(.heartRate)) else {
            return
        }
        Task { @MainActor in
            self.read(workoutBuilder)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date
    ) {
        guard toState == .ended else {
            return
        }
        Task { @MainActor in
            self.ended(workoutSession, because: "The workout session ended.")
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: any Error) {
        let reason = "\((error as NSError).domain) \((error as NSError).code): \(error.localizedDescription)"
        Task { @MainActor in
            self.ended(workoutSession, because: reason)
        }
    }
}
