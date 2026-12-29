import CMGCore
import SwiftUI

/// Settings, "Is that you?": allows the question on the watch or the phone, and tries it (ADR 0068).
struct OwnerSection: View {
    /// Time to lock the phone. On an unlocked phone iOS shows the question there and never on the watch.
    private static let wait = 5

    let owner: OwnerNotification
    @State private var result: String?
    @State private var isAsking = false

    var body: some View {
        Section {
            Text(owner.isAllowed ? "Ready" : "Missing: notifications are not allowed yet.")
            Button("Try it", action: tryIt)
                .disabled(isAsking)
            if isAsking {
                ProgressView("Lock the phone now to see it on the watch. The question comes \(Self.wait) seconds after your tap.")
            }
            if let result {
                Text(result)
            }
        } header: {
            Text("Is that you?")
        } footer: {
            Text("""
            When your gateway is not sure who speaks and the question is personal, you get a notification with Yes and No, on the watch \
            or on the phone. Yes counts until you take the glasses off.
            """)
        }
        .task { await owner.refresh() }
    }

    private func tryIt() {
        isAsking = true
        result = nil
        Task {
            defer { isAsking = false }
            if !owner.isAllowed {
                await owner.askPermission()
                guard owner.isAllowed else {
                    result = "Allow it in the iOS Settings: Notifications, this app."
                    return
                }
            }
            let clock = ContinuousClock()
            let start = clock.now + .seconds(Self.wait)
            let answer = await owner.answer(within: .seconds(20), after: Self.wait, clock: SystemTurnClock())
            let seconds = (clock.now - start).formatted(.units(allowed: [.seconds], width: .wide, fractionalPart: .show(length: 1)))
            result = switch answer {
            case .yes: "You said yes after \(seconds)."
            case .no: "You said no after \(seconds)."
            case .timeout: "No answer in 20 seconds."
            }
        }
    }
}
