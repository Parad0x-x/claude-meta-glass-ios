import CMGCore
import HealthKit
import SwiftUI
import WatchKit

/// The watch app. It measures the heart rate when the phone asks (ADR 0064) or when it is opened (ADR 0071), and shows the last reading.
@main
struct ClaudeMetaGlassWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            HeartView(meter: delegate.meter)
                .task(id: phase) {
                    guard phase == .active else {
                        return
                    }
                    await delegate.sensor.askPermission()
                    await delegate.meter.measure()
                }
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

    /// The phone called `startWatchApp`. Only then may the app start a session without being on the screen.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { await meter.measure() }
    }

    /// The app crashed during a measurement. Its session would run on, and nobody waits for it any more.
    func handleActiveWorkoutRecovery() {
        Task { await sensor.endLostSession() }
    }
}
