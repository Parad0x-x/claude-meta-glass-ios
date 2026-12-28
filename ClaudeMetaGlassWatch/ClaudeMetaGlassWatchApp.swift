import CMGCore
import HealthKit
import SwiftUI
import WatchKit

/// The watch app. It measures the heart rate when the phone asks, and shows the last reading (ADR 0064).
@main
struct ClaudeMetaGlassWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate

    var body: some Scene {
        WindowGroup {
            HeartView(meter: delegate.meter)
                .task { await delegate.sensor.askPermission() }
        }
    }
}

@MainActor
final class WatchDelegate: NSObject, WKApplicationDelegate {
    let sensor: WorkoutHeartSensor
    let meter: HeartMeter

    override init() {
        let sensor = WorkoutHeartSensor()
        let phone = PhoneLink()
        self.sensor = sensor
        meter = HeartMeter(sensor: sensor, clock: SystemTurnClock(), send: { phone.send($0) })
        super.init()
    }

    /// The phone called `startWatchApp`. Only now may the app start a session without being on the screen.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { await meter.measure() }
    }

    /// The app crashed during a measurement. Its session would run on, and nobody waits for it any more.
    func handleActiveWorkoutRecovery() {
        Task { await sensor.endLostSession() }
    }
}
