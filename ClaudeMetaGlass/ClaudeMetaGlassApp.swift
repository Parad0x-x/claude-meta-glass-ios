import AppIntents
import CMGAudio
import CMGCore
import CMGGateway
import CMGSpeech
import CMGTriggers
import SwiftUI

/// Entry point of the app. It creates the real parts and hands them to the views.
///
/// Milestone 5 adds the toolkit set-up here: `Wearables.configure()` at start
/// and the URL callback in `.onOpenURL`.
@main
struct ClaudeMetaGlassApp: App {
    @State private var composition: AppComposition

    init() {
        let composition = AppComposition()
        _composition = State(initialValue: composition)
        // iOS can start the app only to run the intent, with no screen. So the coordinator is registered here, not in a view.
        AppDependencyManager.shared.add(dependency: composition.coordinator)
    }

    var body: some Scene {
        WindowGroup {
            HomeView(composition: composition)
        }
    }
}

/// The real parts of the app, built once. The App creates one in its `@State`, so no view body builds them again.
///
/// There is one audio session manager, one audio engine, one settings store and one Keychain token store.
/// The audio check, the turn coordinator and the transcriber share the engine, so the cues, the recording
/// and the speech recogniser all use the same audio route (ADR 0024).
@MainActor
final class AppComposition {
    let settings: SettingsStore
    let tokens: any TokenStore
    let gateway: any GatewayClient
    let ownership: AudioOwnership
    let voice: VoiceSession
    let audioCheck: AudioCheck
    let coordinator: TurnCoordinator
    /// A tap on the glasses, as a media button. It works only while armed mode is on (ADR 0041).
    private let mediaButton = RemoteCommandTrigger()
    /// "Hey Aternis". It listens only while armed mode holds the glasses microphone and no turn runs (ADR 0044).
    let wakePhrase: WakePhraseListener

    init() {
        let settings = SettingsStore(defaults: .standard)
        let tokens = KeychainTokenStore()
        let session = AudioSessionManager()
        // One engine plays the cues and records, and its input tap feeds the speech recogniser.
        let engine = AudioEngineController()
        // The client asks for the address and the token on every request, so a change in Settings applies at once (ADR 0019).
        let gateway = HTTPGatewayClient(configuration: { gatewayConfiguration(settings: settings, tokens: tokens) })
        let microphone = SystemMicrophonePermission()
        // The audio check and voice cannot use the audio together, whatever starts them (ADR 0033).
        let ownership = AudioOwnership()

        let clock = SystemTurnClock()
        let voice = VoiceSession(session: session, engine: engine, microphone: microphone, ownership: ownership, clock: clock)

        wakePhrase = WakePhraseListener(engine: engine, locale: { settings.localeIdentifier })
        self.settings = settings
        self.tokens = tokens
        self.gateway = gateway
        self.ownership = ownership
        self.voice = voice
        audioCheck = AudioCheck(session: session, loopback: engine, cues: engine, permission: microphone, ownership: ownership)
        coordinator = TurnCoordinator(
            voice: voice,
            cues: engine,
            microphone: microphone,
            speech: SpeechRecognitionPermission(),
            transcriber: SystemTranscriber(engine: engine),
            // The sound of the answer plays through the same engine as the cues (ADR 0045).
            speaker: AnswerSpeaker(player: engine, systemVoice: SystemSpeaker(locale: { settings.localeIdentifier }), clock: clock),
            gateway: gateway,
            clock: clock,
            locale: { settings.localeIdentifier },
            wantsAnswerAudio: { settings.isPCVoiceOn }
        )
        observeAudioSession()
        followMediaButton()
        followWakePhrase()
    }

    /// Follows the events of the audio session for as long as the app runs. The Home screen does not start this,
    /// because a trigger can start the app without that screen (ADR 0043).
    private func observeAudioSession() {
        Task { [audioCheck] in
            await audioCheck.observeSession()
        }
        Task { [coordinator] in
            await coordinator.observeAudioSession()
        }
    }

    /// Sends every press of a media button to the coordinator, for as long as the app runs.
    private func followMediaButton() {
        voice.onArmedSwitch = { [mediaButton] isOn in
            if isOn {
                mediaButton.start()
            } else {
                mediaButton.stop()
            }
        }
        Task { [mediaButton, coordinator] in
            for await kind in mediaButton.events {
                coordinator.trigger(from: kind)
            }
        }
    }

    /// Listens for "Hey Aternis" while armed mode has the audio and no turn runs, and sends what it hears to the coordinator.
    /// `.armed` means the glasses microphone, never the one of the phone (ADR 0044).
    private func followWakePhrase() {
        // Any trigger can start a turn; the listener gives the microphone tap back before the turn's transcriber takes it.
        coordinator.willStartTurn = { [wakePhrase] in
            wakePhrase.stop()
        }
        Task { [wakePhrase, coordinator] in
            for await kind in wakePhrase.events {
                coordinator.trigger(from: kind)
            }
        }
        Task { [voice, coordinator, wakePhrase] in
            while true {
                if voice.armedState == .armed, coordinator.state == .idle {
                    wakePhrase.start()
                } else {
                    wakePhrase.stop()
                }
                await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
                    withObservationTracking {
                        _ = voice.armedState
                        _ = coordinator.state
                    } onChange: {
                        changed.resume()
                    }
                }
                // onChange runs before the new value is stored; read it after the setter has finished.
                await Task.yield()
            }
        }
    }

    /// Starts armed mode when the setting is on, or starts it again after it lost the audio. Music goes on (ADR 0043).
    /// Call it when the app comes to the screen: iOS lets an app start to record only then (ADR 0035).
    func followArmedSetting() async {
        guard settings.isArmedModeOn else {
            return
        }
        // One or the other: `setArmed` has its own attempts, so a refused start is not tried twice in a row.
        if voice.armedState == .off {
            await voice.setArmed(true)
        } else {
            await voice.rearmIfNeeded()
        }
    }
}
