import CMGCore
import SwiftUI

/// Settings, "Apple Watch": says what is missing, asks for Health and takes a test reading (ADR 0064).
struct WatchSection: View {
    let heart: WatchHeart
    @State private var result: String?
    @State private var isMeasuring = false

    var body: some View {
        let watch = heart.report()
        Section {
            Text(status(of: watch))
            if let watch, watch.problem == nil || watch.problem == .permission {
                Button("Measure now", action: measure)
                    .disabled(isMeasuring)
            }
            if isMeasuring {
                ProgressView("Measuring…")
            }
            if let result {
                Text(result)
            }
        } header: {
            Text("Apple Watch")
        } footer: {
            Text("""
            When you ask for your heart rate, the watch measures it and the app sends it with your question to your gateway. For a \
            minute it also goes along with your next questions. The app saves no reading and no workout.
            """)
        }
    }

    private func status(of watch: TurnWatch?) -> String {
        guard let watch else {
            return "No Apple Watch is paired with this iPhone."
        }
        return switch watch.problem {
        case nil: "Ready"
        case .notPaired: "Missing: no Apple Watch is paired with this iPhone now."
        case .notInstalled: "Missing: the app is not on the watch."
        case .permission: "Missing: Health is not allowed yet."
        }
    }

    private func measure() {
        isMeasuring = true
        result = nil
        Task {
            defer { isMeasuring = false }
            if heart.report()?.problem == .permission {
                let failure = await heart.askPermission()
                guard heart.report()?.problem == nil else {
                    result = failure ?? "Allow it in the Health app: your picture, Apps."
                    return
                }
            }
            let reading = await heart.measure(within: .seconds(30))
            if let rate = reading.heartRate {
                result = "\(rate) beats per minute, measured \(reading.ageSeconds ?? 0) s ago"
            } else {
                result = "No reading (\(reading.error?.rawValue ?? "failed")). \(reading.detail ?? "")"
            }
        }
    }
}
