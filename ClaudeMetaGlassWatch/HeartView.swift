import CMGCore
import SwiftUI

/// The only screen: the last reading and what the app does.
struct HeartView: View {
    let meter: HeartMeter

    var body: some View {
        VStack(spacing: 6) {
            if let last = meter.last {
                Text("\(last.beatsPerMinute)")
                    .font(.system(.largeTitle, design: .rounded).bold())
                    .accessibilityLabel("\(last.beatsPerMinute) beats per minute")
                Text("BPM, \(last.taken, style: .relative) ago")
                    .font(.footnote)
            }
            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    private var status: String {
        switch meter.state {
        case .idle: "Ask through your glasses: what's my heart rate?"
        case .measuring: "Measuring…"
        case .failed(.permission): "Allow Health for this app in the Health app of the iPhone."
        case .failed: "The last measurement failed."
        }
    }
}
