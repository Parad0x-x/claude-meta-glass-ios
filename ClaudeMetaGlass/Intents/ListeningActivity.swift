import ActivityKit
import CMGCore
import Foundation

/// Shows on the Lock Screen that the app listens, after `StartArmedIntent` started it without the screen (ADR 0061).
/// iOS stops the recording of such an intent when the app has no Live Activity.
@MainActor
final class ListeningActivity {
    private var id: String?
    /// How many intents look for the glasses now. Armed mode can stop and start again in that time, and Bluetooth can connect twice.
    private var startCount = 0
    private var isPaused = false
    /// Tells iOS every 4 minutes that the text is still true. An app that iOS ended cannot take it back, so it counts as old after 10.
    private var renewal: Task<Void, Never>?

    init() {
        // An app that iOS ended could not end its own.
        let old = Activity<ListeningAttributes>.activities.map(\.id)
        Task { await Self.end(old) }
    }

    /// Call it before the recording starts, and `finish(_:)` after it. Throws when the user turned Live Activities off.
    func start() throws {
        // iOS ends an activity after 8 hours, and the user can swipe it away.
        if !Activity<ListeningAttributes>.activities.contains(where: { $0.id == id && ($0.activityState == .active || $0.activityState == .stale) }) {
            id = try Activity.request(attributes: ListeningAttributes(), content: Self.content(isPaused: false)).id
            renewal?.cancel()
            renewal = nil
        }
        startCount += 1
    }

    func finish(_ state: ArmedState) {
        startCount -= 1
        follow(state)
    }

    /// Shows what armed mode does now, and ends the activity when it does not listen any more.
    func follow(_ state: ArmedState) {
        guard let id else {
            return
        }
        switch state {
        case .starting, .armed:
            show(id, isPaused: false)
        case .paused:
            show(id, isPaused: true)
        case .off, .stopped:
            guard startCount == 0 else {
                return
            }
            self.id = nil
            renewal?.cancel()
            renewal = nil
            Task { await Self.end([id]) }
        }
    }

    private func show(_ id: String, isPaused: Bool) {
        guard renewal == nil || isPaused != self.isPaused else {
            return
        }
        self.isPaused = isPaused
        renewal?.cancel()
        renewal = Task {
            while !Task.isCancelled {
                await Self.update(id, isPaused: isPaused)
                try? await Task.sleep(for: .seconds(240))
            }
        }
    }

    private nonisolated static func content(isPaused: Bool) -> ActivityContent<ListeningAttributes.ContentState> {
        .init(state: .init(isPaused: isPaused), staleDate: .now + 600)
    }

    private nonisolated static func update(_ id: String, isPaused: Bool) async {
        for activity in Activity<ListeningAttributes>.activities where activity.id == id {
            await activity.update(content(isPaused: isPaused))
        }
    }

    private nonisolated static func end(_ ids: [String]) async {
        for activity in Activity<ListeningAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
