import AppIntents
import CMGAudio
import CMGCore
import CMGGateway
import CMGGlasses
import CMGSpeech
import CMGTriggers
import Network
import SwiftUI
import UIKit

/// Entry point of the app. It creates the real parts and hands them to the views.
@main
struct ClaudeMetaGlassApp: App {
    @State private var composition: AppComposition

    init() {
        let composition = AppComposition()
        _composition = State(initialValue: composition)
        // iOS can start the app only to run the intent, with no screen. So the coordinator is registered here, not in a view.
        AppDependencyManager.shared.add(dependency: composition.coordinator)
        AppDependencyManager.shared.add(dependency: composition)
    }

    var body: some Scene {
        WindowGroup {
            HomeView(composition: composition)
                .onOpenURL { url in
                    Task { await composition.camera.open(url) }
                }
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
    let camera: MetaGlassesCamera
    let watch: WatchHeart
    /// Steps, sleep and the like, kept for the time when the phone is locked (ADR 0072).
    let health: PhoneHealth
    private let healthObservers = HealthObservers()
    let owner: OwnerNotification
    let voice: VoiceSession
    let audioCheck: AudioCheck
    let coordinator: TurnCoordinator
    /// A tap on the glasses, as a media button. It works only while armed mode is on (ADR 0041).
    private let mediaButton = RemoteCommandTrigger()
    private let listeningActivity = ListeningActivity()
    /// "Hey Aternis". It listens only while armed mode holds the glasses microphone and no turn runs (ADR 0044).
    let wakePhrase: WakePhraseListener
    /// Lets Aternis speak first while armed mode is on (ADR 0066).
    let news: NewsListener

    init() {
        let settings = SettingsStore(defaults: .standard)
        let camera = MetaGlassesCamera(settings: settings)
        self.camera = camera
        let tokens = KeychainTokenStore()
        let session = AudioSessionManager(glasses: { settings.glassesRule })
        // One engine plays the cues and records, and its input tap feeds the speech recogniser.
        let engine = AudioEngineController()
        // The client asks for the address and the token on every request, so a change in Settings applies at once (ADR 0019).
        let gateway = HTTPGatewayClient(configuration: { gatewayConfiguration(settings: settings, tokens: tokens) })
        let microphone = SystemMicrophonePermission()
        // The audio check and voice cannot use the audio together, whatever starts them (ADR 0033).
        let ownership = AudioOwnership()

        let clock = SystemTurnClock()
        let owner = OwnerNotification()
        self.owner = owner
        let watch = WatchHeart(link: PhoneWatchLink(notification: owner), clock: clock)
        self.watch = watch
        let health = PhoneHealth(source: PhoneHealthSource(), file: .cachesDirectory.appending(path: "health.json"), clock: clock)
        self.health = health
        let voice = VoiceSession(
            session: session,
            engine: engine,
            microphone: microphone,
            ownership: ownership,
            clock: clock,
            glasses: { settings.glassesRule }
        )

        let wakePhrase = WakePhraseListener(engine: engine, locale: { settings.localeIdentifier })
        self.wakePhrase = wakePhrase
        self.settings = settings
        self.tokens = tokens
        self.gateway = gateway
        self.ownership = ownership
        self.voice = voice
        audioCheck = AudioCheck(session: session, loopback: engine, cues: engine, permission: microphone, ownership: ownership)
        let transcriber = SystemTranscriber(engine: engine)
        coordinator = TurnCoordinator(
            voice: voice,
            cues: engine,
            microphone: microphone,
            speech: SpeechRecognitionPermission(),
            transcriber: transcriber,
            // The sound of the answer plays through the same engine as the cues (ADR 0046).
            speaker: AnswerSpeaker(player: engine, systemVoice: SystemSpeaker(locale: { settings.localeIdentifier }), clock: clock),
            gateway: gateway,
            camera: camera,
            watch: watch,
            health: health,
            owner: owner,
            location: PhoneLocationProvider(),
            clock: clock,
            locale: { settings.localeIdentifier },
            wantsAnswerAudio: { settings.isPCVoiceOn },
            limits: { settings.listeningLimits }
        )
        news = NewsListener(
            gateway: gateway,
            coordinator: coordinator,
            voice: voice,
            clock: clock,
            isOn: settings.speaksFirst,
            quietTime: { wakePhrase.quietTime },
            onWords: { transcriber.learn($0) }
        )
        observeAudioSession()
        followMediaButton()
        followNetwork()
        followHealth()
        voice.onArmedState = { [listeningActivity] in listeningActivity.follow($0) }
        followWakePhrase(wakePhrase, voice: voice, coordinator: coordinator, interruptsByTalking: { settings.interruptsByTalking })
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

    /// Tells the listener for news when the phone has a network again, for as long as the app runs.
    private func followNetwork() {
        Task { [news] in
            for await path in NWPathMonitor() {
                news.networkChanged(isThere: path.status == .satisfied)
            }
        }
    }

    /// Reads Health when the app starts, when the phone is unlocked and just before iOS locks its files, for as long as the app runs. In armed
    /// mode it runs in the background too (ADR 0072).
    private func followHealth() {
        Task { [health] in
            await health.refresh()
        }
        for name in [UIApplication.protectedDataDidBecomeAvailableNotification, UIApplication.protectedDataWillBecomeUnavailableNotification] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak health] _ in
                Task { await health?.refresh() }
            }
            healthObservers.tokens.append(observer)
        }
    }

    private final class HealthObservers {
        var tokens: [any NSObjectProtocol] = []

        deinit {
            for token in tokens {
                NotificationCenter.default.removeObserver(token, name: nil, object: nil)
            }
        }
    }

    /// Turns armed mode on for `StartArmedIntent`, which can run with no screen (ADR 0061).
    func armWithoutScreen() async throws -> ArmedState {
        do {
            // Also when armed mode has the audio already: iOS wants an activity for as long as the app records.
            try listeningActivity.start()
        } catch {
            throw StartArmedError.noLiveActivity
        }
        settings.isArmedModeOn = true
        // iOS may have stopped the app before, so it missed the last time that the phone was unlocked.
        Task { [health] in
            await health.refresh()
        }
        let state = await voice.armWithoutScreen()
        listeningActivity.finish(state)
        return state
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
