import CMGCore
import Foundation
import HealthKit
import UIKit
import WatchConnectivity

/// The phone's way to the watch app (ADR 0064). It only starts the watch app and never reads from Health on the phone: iOS
/// closes that store while the phone is locked.
@MainActor
final class PhoneWatchLink: NSObject, WatchLink, WCSessionDelegate {
    private nonisolated static let hadWatchKey = "hadWatch"

    var onMessage: (@MainActor (WatchMessage) -> Void)?
    private let store = HKHealthStore()
    private let notification: OwnerNotification

    init(notification: OwnerNotification) {
        self.notification = notification
        super.init()
        guard WCSession.isSupported() else {
            return
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    var state: WatchState? {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else {
            return nil
        }
        return WatchState(
            isPaired: WCSession.default.isPaired,
            wasPaired: UserDefaults.standard.bool(forKey: Self.hadWatchKey),
            isInstalled: WCSession.default.isWatchAppInstalled,
            isAllowed: store.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized,
            needsTap: UIApplication.shared.applicationState == .background
        )
    }

    func askPermission() async -> String? {
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [])
            return nil
        } catch {
            return Self.text(of: error)
        }
    }

    func startWatchApp() async -> WatchMessage? {
        let workout = HKWorkoutConfiguration()
        workout.activityType = .mindAndBody
        workout.locationType = .indoor
        do {
            try await store.startWatchApp(toHandle: workout)
            return nil
        } catch {
            let code = (error as? HKError)?.code
            let isDenied = code == .errorAuthorizationDenied || code == .errorAuthorizationNotDetermined
            return .failure(isDenied ? .permission : .unreachable, detail: Self.text(of: error))
        }
    }

    func askForTap() async -> Bool {
        guard await notification.askToMeasure() else {
            return false
        }
        // The tap was on the phone. iOS starts the watch app only once this app is on the screen.
        while UIApplication.shared.applicationState != .active {
            guard (try? await Task.sleep(for: .milliseconds(200))) != nil else {
                return false
            }
        }
        return true
    }

    /// The code is what one can search for. The words alone are often the same for different causes.
    private static func text(of error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code): \(error.localizedDescription)"
    }

    // MARK: WCSessionDelegate. WatchConnectivity calls it on its own queue.

    private nonisolated func receive(_ list: [String: Any]) {
        guard let message = WatchMessage(propertyList: list) else {
            return
        }
        Task { @MainActor in
            self.onMessage?(message)
        }
    }

    private nonisolated func remember(_ session: WCSession) {
        if session.activationState == .activated, session.isPaired {
            UserDefaults.standard.set(true, forKey: Self.hadWatchKey)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receive(message)
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        receive(userInfo)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        remember(session)
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        remember(session)
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The owner changed to another watch.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
