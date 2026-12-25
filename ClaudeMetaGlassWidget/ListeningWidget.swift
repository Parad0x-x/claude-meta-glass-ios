import ActivityKit
import SwiftUI
import WidgetKit

/// Draws the Live Activity "Listening" on the Lock Screen and in the Dynamic Island (ADR 0061). A tap opens the app.
@main
struct ListeningWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningAttributes.self) { context in
            label(context).padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { label(context) }
            } compactLeading: {
                Image(systemName: "eyeglasses")
            } compactTrailing: {
                Image(systemName: icon(context))
            } minimal: {
                Image(systemName: icon(context))
            }
        }
    }

    private func label(_ context: ActivityViewContext<ListeningAttributes>) -> some View {
        Label(text(context), systemImage: icon(context))
            .font(.headline)
    }

    /// Stale: the app has not said for 10 minutes that it listens, so iOS has ended or suspended it.
    private func text(_ context: ActivityViewContext<ListeningAttributes>) -> String {
        context.isStale ? "Not listening. Open the app." : context.state.isPaused ? "Paused by a call or another app" : "Listening for \"Hey Aternis\""
    }

    private func icon(_ context: ActivityViewContext<ListeningAttributes>) -> String {
        context.isStale ? "mic.slash" : context.state.isPaused ? "pause.circle" : "mic.fill"
    }
}
