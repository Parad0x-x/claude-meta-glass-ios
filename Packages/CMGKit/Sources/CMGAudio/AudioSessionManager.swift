import AVFAudio
import CMGCore
import os

/// The app's audio session: recording and playback through the glasses over Bluetooth HFP.
/// See "Audio session" in docs/PLAN.md.
///
/// The class holds no mutable state, so it is `Sendable`. Its async methods run off the
/// main actor, because `setActive` can block for a noticeable time.
public final class AudioSessionManager: AudioSessionManaging {
    private static let logger = Logger(subsystem: "ClaudeMetaGlass", category: "AudioSession")

    private let session: AVAudioSession
    private let glasses: @Sendable () -> GlassesRule

    /// - Parameter glasses: Tells which headset is the glasses. It is read for every request, because the user can change it.
    public init(glasses: @escaping @Sendable () -> GlassesRule = { GlassesRule() }) {
        session = .sharedInstance()
        self.glasses = glasses
    }

    /// Each read returns a new stream with its own notification observers.
    /// The observers are added while the stream is made, so no event is lost between
    /// reading `events` and the first `next()`. They are removed when the reader stops.
    public var events: AsyncStream<AudioSessionEvent> {
        let session = session
        return AsyncStream { continuation in
            let center = NotificationCenter.default
            let routeObserver = center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: nil
            ) { notification in
                let reason = AudioRouteChangeReason(userInfo: notification.userInfo)
                continuation.yield(.routeChanged(AudioRoute(session.currentRoute), reason: reason))
            }
            let interruptionObserver = center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: nil
            ) { notification in
                if let event = AudioSessionEvent.interruption(userInfo: notification.userInfo) {
                    continuation.yield(event)
                }
            }
            // From any sender. There is only one kind of reset, so nothing needs to be told apart.
            let resetObserver = center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: nil,
                queue: nil
            ) { _ in
                Self.logger.error("iOS has restarted its media services. The audio is built again.")
                continuation.yield(.mediaServicesReset)
            }
            var tokens = [routeObserver, interruptionObserver, resetObserver]
            if #available(iOS 26, *) {
                // iOS can list the glasses as a microphone a moment after they connect, with no route change.
                tokens.append(center.addObserver(
                    forName: AVAudioSession.availableInputsChangeNotification,
                    object: nil,
                    queue: nil
                ) { _ in
                    continuation.yield(.inputsChanged)
                })
            }
            let observers = NotificationObservers(tokens)
            continuation.onTermination = { _ in
                observers.removeAll()
            }
        }
    }

    public func currentRoute() async -> AudioRoute {
        AudioRoute(session.currentRoute)
    }

    public func isOtherAudioPlaying() async -> Bool {
        // Apple recommends this property, not `isOtherAudioPlaying`: that one is also true for audio that goes on
        // next to ours, such as the sounds of a game.
        session.secondaryAudioShouldBeSilencedHint
    }

    public func activate(mode: AudioSessionMode, sharing: AudioSharing) async throws -> AudioRoute {
        do {
            try session.setCategory(.playAndRecord, mode: mode.appleMode, options: sharing.appleOptions)
            try session.setActive(true)
        } catch {
            Self.logger.error("Activating the audio session (\(sharing.rawValue)) failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        // A new activation asks again, also when iOS still remembers the last request.
        askForBluetoothHFPInput(askedFor: nil)
        return AudioRoute(session.currentRoute)
    }

    public func preferBluetoothInput() async -> AudioRoute {
        askForBluetoothHFPInput(askedFor: session.preferredInput?.uid)
        return AudioRoute(session.currentRoute)
    }

    public func bluetoothInputs() async -> [AudioPort] {
        // iOS lists only the microphones that the category can use. Before the first activation there are none.
        // A category that lists the glasses stays as it is: the audio check may hold the session with it.
        if session.category != .playAndRecord || !session.categoryOptions.contains(.allowBluetoothHFP) {
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: AudioSharing.mixed.appleOptions)
            } catch {
                Self.logger.error("Setting the category to look for the glasses failed: \(String(describing: error), privacy: .public)")
            }
        }
        return AudioRoute(session.currentRoute).headsets(among: (session.availableInputs ?? []).map(AudioPort.init))
    }

    public func deactivate() async throws {
        do {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            Self.logger.error("Deactivating the audio session failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// Asks iOS to use the glasses when the current input is another one, for example when AirPods are also connected.
    /// Without the glasses it asks for another Bluetooth HFP microphone, for a question by hand.
    private func askForBluetoothHFPInput(askedFor: String?) {
        let available = session.availableInputs ?? []
        guard
            let input = AudioRoute(session.currentRoute)
                .inputToAskFor(among: available.map(AudioPort.init), askedFor: askedFor, glasses: glasses()),
            let port = available.first(where: { $0.uid == input.id })
        else {
            return
        }
        do {
            try session.setPreferredInput(port)
        } catch {
            // Not fatal: the session works with another microphone, and the Home screen shows which one.
            Self.logger.error("Preferring the Bluetooth HFP input failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// The observer tokens of one events stream.
///
/// `@unchecked Sendable`: the tokens never change after `init`, and `NotificationCenter`
/// may remove observers from any thread.
private final class NotificationObservers: @unchecked Sendable {
    private let tokens: [any NSObjectProtocol]

    init(_ tokens: [any NSObjectProtocol]) {
        self.tokens = tokens
    }

    func removeAll() {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
