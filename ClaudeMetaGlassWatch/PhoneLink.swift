import CMGCore
import WatchConnectivity

/// Sends what the watch measured to the phone.
@MainActor
final class PhoneLink: NSObject, WCSessionDelegate {
    /// The newest message from before the connection was ready.
    private var unsent: WatchMessage?

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ message: WatchMessage) {
        guard WCSession.default.activationState == .activated else {
            unsent = message
            return
        }
        // `@Sendable`, because WatchConnectivity calls it on its own queue. Without it the closure would belong to the main
        // actor, and Swift 6 stops the app there.
        WCSession.default.sendMessage(message.propertyList, replyHandler: nil) { @Sendable _ in
            Task { @MainActor in
                self.queue(message)
            }
        }
    }

    /// The phone was out of reach. watchOS delivers this one when it can, and only the newest is kept for that.
    private func queue(_ message: WatchMessage) {
        for older in WCSession.default.outstandingUserInfoTransfers {
            older.cancel()
        }
        WCSession.default.transferUserInfo(message.propertyList)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
        Task { @MainActor in
            if let message = self.unsent {
                self.unsent = nil
                self.send(message)
            }
        }
    }
}
