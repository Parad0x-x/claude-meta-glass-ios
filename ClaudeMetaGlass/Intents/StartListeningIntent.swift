import AppIntents
import CMGCore
import UIKit

/// Trigger T2 of docs/PLAN.md: starts a question from the Action Button, a Shortcut, Back Tap or Siri.
///
/// It does the same as a press of the talk button. So while the app listens it stops the turn, and while the app speaks
/// it interrupts the voice.
///
/// iOS lets an app start to record only while it is on the screen. So the intent has two ways (ADR 0037):
/// - Armed mode has the audio, or a turn runs: it works in the background, also while the phone is locked.
/// - Otherwise it brings the app to the screen first. On a locked phone, iOS asks to unlock it.
struct StartListeningIntent: AppIntent, ForegroundContinuableIntent {
    static let title: LocalizedStringResource = "Talk to Claude"
    static let description = IntentDescription(
        "Starts a question through your glasses. While Claude speaks, it interrupts the answer."
    )
    /// Also on a locked phone. That is the reason for this intent.
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    /// From iOS 26 this replaces `ForegroundContinuableIntent`: start in the background, and come to the screen when needed.
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }

    /// The app registers it when it starts (`ClaudeMetaGlassApp.init`).
    @Dependency private var coordinator: TurnCoordinator

    /// Returns as soon as the turn has started, so Siri gives the audio back. The turn goes on in the app.
    @MainActor
    func perform() async throws -> some IntentResult {
        if !coordinator.canStartInBackground {
            try await comeToTheScreen()
        }
        switch coordinator.trigger(from: .appIntent) {
        // `ignoredCommand` is only for commands of a headset and for the wake phrase.
        case .accepted, .ignoredWhileThinking, .ignoredCommand:
            return .result()
        case .audioInUse:
            throw StartListeningError.audioInUse
        }
    }

    @MainActor
    private func comeToTheScreen() async throws {
        if #available(iOS 26.0, *) {
            if systemContext.currentMode == .background {
                try await continueInForeground(alwaysConfirm: false)
            }
        } else if UIApplication.shared.applicationState != .active {
            try await requestToContinueInForeground()
        }
    }
}

/// What iOS shows or says when the intent cannot start a turn.
enum StartListeningError: Error, CustomLocalizedStringResourceConvertible {
    /// The audio check uses the audio (ADR 0033).
    case audioInUse

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .audioInUse: "Turn off the audio check in the app first."
        }
    }
}
