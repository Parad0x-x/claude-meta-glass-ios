import Foundation

// The audio parts of the app, as protocols. `CMGAudio` has the real versions.
// Tests replace them with fakes. See "Audio session" in docs/PLAN.md.

/// The mode of the audio session. The plan asks to test both on the glasses and
/// keep the one that gives better speech recognition (a VERIFY item of Milestone 2).
public enum AudioSessionMode: String, Sendable, CaseIterable {
    /// Apple's `.default` mode. No extra voice processing.
    case standard = "default"
    /// Apple's `.voiceChat` mode. It is tuned for two-way voice and adds echo cancelling.
    case voiceChat
}

/// What happens to the audio of other apps, for example music, while our session is active (ADR 0043).
/// The microphone is the same in both.
public enum AudioSharing: String, Sendable, CaseIterable {
    /// Other apps play on, at call quality in the glasses. Music that starts does not interrupt our session.
    case mixed
    /// Other apps pause. They play on when our session is deactivated.
    case exclusive
}

/// Why iOS changed the audio route. The values follow Apple's `AVAudioSession.RouteChangeReason`.
public enum AudioRouteChangeReason: Sendable, Hashable {
    case unknown
    /// A device was connected, for example the glasses were unfolded.
    case newDeviceAvailable
    /// The device in use went away, for example the glasses were folded.
    case oldDeviceUnavailable
    case categoryChange
    case override
    case wakeFromSleep
    case noSuitableRouteForCategory
    case routeConfigurationChange
}

/// Something that happened to the audio session.
public enum AudioSessionEvent: Sendable, Equatable {
    case routeChanged(AudioRoute, reason: AudioRouteChangeReason)
    /// A microphone appeared or went away. The route may be the same, for example when iOS lists the glasses late.
    case inputsChanged
    /// Another app or a phone call took the audio. iOS has deactivated our session.
    case interruptionBegan
    /// The interruption ended. `shouldResume` is iOS's hint that the app may start audio again.
    case interruptionEnded(shouldResume: Bool)
    /// iOS has restarted its audio services. The session is not active any more, and every audio object of the app
    /// is dead and must be built again.
    case mediaServicesReset
}

/// The short sounds that tell the user what the app does. See "Audio session" in docs/PLAN.md.
public enum Cue: String, Sendable, CaseIterable {
    /// The app starts to listen.
    case start
    /// The app heard the question.
    case confirm
    /// The app stops listening.
    case end
    /// Aternis is about to speak although nobody asked (ADR 0066).
    case news
}

/// Configures, activates and watches the app's audio session.
public protocol AudioSessionManaging: Sendable {
    /// Route changes, interruptions and resets of the media services.
    var events: AsyncStream<AudioSessionEvent> { get }

    /// The route iOS uses now, also when the session is not active.
    func currentRoute() async -> AudioRoute

    /// True while another app plays audio that an `exclusive` session pauses, for example music.
    func isOtherAudioPlaying() async -> Bool

    /// Sets the category for recording and playback with Bluetooth HFP, sets the mode,
    /// activates the session and prefers the glasses, or else another Bluetooth HFP microphone when one exists.
    /// On an active session it changes only the mode and the sharing.
    /// Returns the route after activation.
    func activate(mode: AudioSessionMode, sharing: AudioSharing) async throws -> AudioRoute

    /// Asks iOS for the glasses when the active session uses another microphone and they are there. When they are not,
    /// and the session uses no Bluetooth HFP microphone, it asks for the one of another headset.
    /// Returns the route now. iOS may change it a moment later, and then sends a route change.
    func preferBluetoothInput() async -> AudioRoute

    /// The Bluetooth HFP microphones that are there: iOS uses them now, or lists them. Works without
    /// an active session and does not activate it, so armed mode can wait for the glasses (ADR 0044).
    func bluetoothInputs() async -> [AudioPort]

    /// Deactivates the session, so other apps can play again at full quality.
    /// Throws when iOS refuses, for example while audio input or output still runs.
    /// The session is then still active.
    func deactivate() async throws
}

/// Records a few seconds from the microphone and plays them back.
/// Milestone 2 uses it to prove that the glasses microphone and speakers work.
@MainActor
public protocol AudioLoopback: AnyObject {
    /// Records from the current input for `duration`. Throws `CancellationError` when cancelled.
    func record(for duration: Duration) async throws

    /// Plays the last recording on the current output and returns when it has played.
    func playRecording() async throws

    /// Stops all audio input and output. Call it before the session is deactivated.
    func stop()
}

/// Plays the cue sounds through the same audio path as the recording.
@MainActor
public protocol CuePlaying: AnyObject {
    /// Plays the cue and returns when it has played.
    func play(_ cue: Cue) async throws
}

/// Plays the sound of the answer (`AnswerAudio.pcm`) through the same audio path as the cue sounds (ADR 0046).
@MainActor
public protocol AnswerPlaying: AnyObject {
    /// Called when the engine went away while sound was still playing or waiting. `onPlayed` is not called for that
    /// sound, so play it again. Do that later, not inside this call.
    var onAnswerLost: (@MainActor () -> Void)? { get set }

    /// Plays the sound right after the sound that is playing or waiting, with no gap. With none, it starts at once.
    /// `onPlayed` is called when the user has heard it to its end.
    /// Throws when no engine runs. A later call builds a new one.
    func playAnswer(_ pcm: Data, onPlayed: @escaping @MainActor () -> Void) throws

    /// Stops at once and drops what waits. Nothing calls `onPlayed` or `onAnswerLost` for it.
    func stopAnswer()

    /// Stops as `stopAnswer()` does, and throws the engine away because its sound does not move on. The microphone tap uses
    /// the same engine, so without this the recogniser would next listen to an engine that stands still.
    func dropStuckEngine()
}

/// The running state of the audio engine, for `VoiceSession`.
@MainActor
public protocol EngineKeeping: AnyObject {
    /// Called when iOS stopped the engine, for example because the route changed.
    var onEngineStopped: (@MainActor () -> Void)? { get set }

    /// Starts the engine when it does not run. Does nothing when it runs.
    func keepRunning() throws

    /// Stops all audio input and output of the engine. Call it before the session is deactivated.
    func stop()
}

/// The microphone permission of iOS.
public protocol MicrophonePermission: Sendable {
    /// Asks the user the first time. Later calls return the stored answer.
    /// Returns true when the app may use the microphone.
    func request() async -> Bool
}
