import ActivityKit

/// The Live Activity "Listening" (ADR 0061). The app starts it and the widget draws it, so both targets compile this file.
struct ListeningAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// A call or another app has the audio.
        var isPaused = false
    }
}
