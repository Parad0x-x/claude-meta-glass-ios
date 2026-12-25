import AppIntents
import CMGCore

/// Starts to listen for "Hey Aternis" without opening the app, also while the phone is locked (ADR 0061). It is made for a Shortcuts
/// automation that runs when the glasses connect, and works from the Action Button, Back Tap and Siri too.
///
/// iOS lets an app start to record only while it is on the screen. An `AudioRecordingIntent` with a Live Activity is the exception, and as a
/// `LiveActivityIntent` it may start that activity from the background.
@available(iOS 26.0, *)
struct StartArmedIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Listen for Hey Aternis"
    static let description = IntentDescription(
        "Turns armed mode on, so the glasses hear \"Hey Aternis\", without opening the app. Use it in an automation for the Bluetooth of your glasses."
    )
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    /// The app registers it when it starts (`ClaudeMetaGlassApp.init`).
    @Dependency private var composition: AppComposition

    @MainActor
    func perform() async throws -> some IntentResult {
        let state = try await composition.armWithoutScreen()
        guard case let .stopped(reason) = state else {
            return .result()
        }
        guard case .refused = reason, systemContext.currentMode.canContinueInForeground else {
            throw StartArmedError.stopped(reason)
        }
        // With the app on the screen iOS allows it, and the app then arms by itself.
        try await continueInForeground(alwaysConfirm: false)
        return .result()
    }
}

/// What iOS shows or says when the app does not listen.
enum StartArmedError: Error, CustomLocalizedStringResourceConvertible {
    case stopped(ArmedStop)
    /// The user turned Live Activities off for this app.
    case noLiveActivity

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .stopped(.microphoneDenied): "Allow the microphone for this app in the Settings app."
        case .stopped(.audioInUse): "Turn off the audio check in the app first."
        case .stopped(.noGlasses): "Your glasses are not connected. Put them on and try again."
        case .stopped(.refused): "iOS did not allow the microphone. Open the app once."
        case .noLiveActivity: "Allow Live Activities for this app in the Settings app."
        }
    }
}
