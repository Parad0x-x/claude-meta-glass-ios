import CMGCore
import HealthKit
import SwiftUI
@preconcurrency import UserNotifications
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
                    // The sheet of Health took the app off the screen. This starts again when it is back, with the answer.
                    guard !Task.isCancelled else {
                        return
                    }
                    await delegate.meter.measure()
                }
        }
    }
}

@MainActor
final class WatchDelegate: NSObject, WKApplicationDelegate, UNUserNotificationCenterDelegate {
    let sensor: WorkoutHeartSensor
    let meter: HeartMeter

    override init() {
        let sensor = WorkoutHeartSensor()
        let phone = PhoneLink()
        self.sensor = sensor
        meter = HeartMeter(sensor: sensor, clock: SystemTurnClock(), send: { phone.send($0) })
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// The phone called `startWatchApp`. Only then may the app start a session without being on the screen.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) {
        Task { await meter.measure() }
    }

    /// The app crashed during a measurement. Its session would run on, and nobody waits for it any more.
    func handleActiveWorkoutRecovery() {
        Task { await sensor.endLostSession() }
    }

    /// A notification of the phone arrived while this app is on the screen. The one that asks for a tap (ADR 0071) needs none here:
    /// the app measures at once. Any other one is shown, which watchOS does not do by itself.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        guard notification.request.content.categoryIdentifier == WatchHeart.notificationCategory else {
            completionHandler([.banner, .list, .sound])
            return
        }
        Task { @MainActor in
            await self.meter.measure()
        }
        completionHandler(.sound)
    }
}
