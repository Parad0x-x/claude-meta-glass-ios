import CMGCore
import Foundation
import Observation
@preconcurrency import UserNotifications

/// Asks "Was that you?" with a notification (ADR 0068), and for the tap that starts a measurement (ADR 0071). iOS decides where it appears: on the phone when that is unlocked and its
/// screen is on, else on the watch when it is worn and unlocked, else on the phone.
@MainActor
@Observable
final class OwnerNotification: NSObject, OwnerPrompt, UNUserNotificationCenterDelegate {
    private nonisolated static let category = "owner"
    private nonisolated static let yes = "owner.yes"
    private nonisolated static let no = "owner.no"

    private(set) var isAllowed = false
    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    /// The question on the screen, by the ID of its notification. An older one has no say.
    @ObservationIgnored private var waiting: (id: String, taps: AsyncStream<Bool>.Continuation)?

    override init() {
        super.init()
        center.delegate = self
        // Yes needs an unlocked device, so nobody can say it on a phone that lies around.
        let owner = UNNotificationCategory(
            identifier: Self.category,
            actions: [
                UNNotificationAction(identifier: Self.yes, title: "Yes, that's me", options: .authenticationRequired),
                UNNotificationAction(identifier: Self.no, title: "No", options: .destructive),
            ],
            intentIdentifiers: []
        )
        // `.foreground` opens the app on the device where it was tapped, so a tap on the watch opens the watch app.
        let measure = UNNotificationAction(identifier: "heart.measure", title: "Measure", options: .foreground)
        center.setNotificationCategories([
            owner, UNNotificationCategory(identifier: WatchHeart.notificationCategory, actions: [measure], intentIdentifiers: []),
        ])
        Task { await refresh() }
    }

    /// The owner can change it in the iOS Settings at any time.
    func refresh() async {
        isAllowed = await center.notificationSettings().authorizationStatus == .authorized
    }

    /// iOS shows its question only once.
    func askPermission() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refresh()
    }

    func ask(after seconds: Int) async -> Bool? {
        await ask(
            "Was that you?", "Somebody with your glasses asked Aternis for something of yours.", category: Self.category, after: seconds
        )
    }

    /// Returns true after a tap on the phone. A tap on the watch opens the watch app, and this goes on waiting until its task is
    /// cancelled. Then, and when iOS shows no notification, it returns false.
    func askToMeasure() async -> Bool {
        await ask("Your heart rate", "Tap Measure to take it now.", category: WatchHeart.notificationCategory, after: 0) == true
    }

    private func ask(_ title: String, _ body: String, category: String, after seconds: Int) async -> Bool? {
        let id = UUID().uuidString
        let (taps, continuation) = AsyncStream.makeStream(of: Bool.self)
        waiting?.taps.finish()
        waiting = (id, continuation)
        defer {
            if waiting?.id == id { waiting = nil }
            center.removePendingNotificationRequests(withIdentifiers: [id])
            center.removeDeliveredNotifications(withIdentifiers: [id])
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        // The watch taps the wrist only for a notification with a sound.
        content.sound = .default
        // iOS keeps the time, not the app: it stops the app when the phone is locked and armed mode is off.
        let trigger = seconds > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(seconds), repeats: false) : nil
        do {
            try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        } catch {
            await refresh()
            return nil
        }
        for await isOwner in taps {
            return isOwner
        }
        return nil
    }

    private func answered(_ isOwner: Bool, to id: String) {
        guard let waiting, waiting.id == id else { return }
        waiting.taps.yield(isOwner)
    }

    // MARK: UNUserNotificationCenterDelegate. Apple does not say on which thread it calls these.

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let id = response.notification.request.identifier
        // A tap on the notification itself only opens the app. That is no answer to "Was that you?", but all that a measurement needs.
        let isMeasure = response.notification.request.content.categoryIdentifier == WatchHeart.notificationCategory
        if isMeasure || action == Self.yes || action == Self.no {
            Task { @MainActor in
                self.answered(isMeasure || action == Self.yes, to: id)
            }
        }
        completionHandler()
    }

    /// Without this, iOS shows nothing while the app is on the screen. A banner goes away after a few seconds; `.list` keeps the
    /// question in Notification Center until its time is over.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
