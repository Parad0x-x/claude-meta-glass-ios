import CMGCore
import CMGGateway
import CMGSpeech
import SwiftUI

/// The Settings screen: gateway address, gateway token, language, wait after the last words, PC voice, glasses, armed mode,
/// news, camera, watch, Health and the question if it is the owner.
/// See "Screens" in docs/PLAN.md. The Home screen shows it as a sheet.
///
/// The address, the language, the wait and the switches go to `SettingsStore` as soon as they change.
/// The token goes to the Keychain when the user saves it. The screen never shows the saved token.
struct SettingsView: View {
    let settings: SettingsStore
    let tokens: any TokenStore
    /// Follows the switch for armed mode and the choice of the glasses at once.
    let voice: VoiceSession
    let watch: WatchHeart
    let health: PhoneHealth
    let owner: OwnerNotification
    /// Follows its switch at once.
    let news: NewsListener

    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var language: String
    /// In milliseconds.
    @State private var silenceWait: Int
    @State private var interruptsByTalking: Bool
    @State private var isArmedModeOn: Bool
    @State private var isPCVoiceOn: Bool
    @State private var speaksFirst: Bool
    /// The ID of the chosen glasses, or nil for "Automatic".
    @State private var glassesID: String?
    /// The headsets to choose from. The chosen one is always in it, or the picker shows nothing.
    @State private var glassesChoices: [AudioPort]
    /// What the user typed in the token field. It is empty after a save.
    @State private var newToken = ""
    @State private var hasToken = false
    /// The text of the last Keychain error, or nil. It never contains the token.
    @State private var tokenError: String?
    /// The languages that speech recognition supports. The saved language is added when it is not one of them.
    @State private var languageOptions: [String]
    private let supportedLanguages: [String]

    init(
        settings: SettingsStore, tokens: any TokenStore, voice: VoiceSession, watch: WatchHeart, health: PhoneHealth, owner: OwnerNotification,
        news: NewsListener
    ) {
        self.settings = settings
        self.tokens = tokens
        self.voice = voice
        self.watch = watch
        self.health = health
        self.owner = owner
        self.news = news
        _silenceWait = State(initialValue: settings.silenceWait)
        _interruptsByTalking = State(initialValue: settings.interruptsByTalking)
        _isArmedModeOn = State(initialValue: settings.isArmedModeOn)
        _isPCVoiceOn = State(initialValue: settings.isPCVoiceOn)
        _speaksFirst = State(initialValue: settings.speaksFirst)
        _glassesID = State(initialValue: settings.glasses?.id)
        _glassesChoices = State(initialValue: settings.glassesChoices(connected: []))
        _address = State(initialValue: settings.gatewayAddress)
        let saved = settings.localeIdentifier
        _language = State(initialValue: saved)
        let supported = SpeechLanguages.supported()
        supportedLanguages = supported
        // A Picker with a selection that is not in its list shows nothing. The device language can be one that
        // speech recognition does not support, for example `en-EG`, so the list must still hold it.
        _languageOptions = State(initialValue: supported.contains(saved) ? supported : [saved] + supported)
    }

    var body: some View {
        NavigationStack {
            Form {
                addressSection
                tokenSection
                languageSection
                listeningSection
                voiceSection
                glassesSection
                armedSection
                newsSection
                CameraSection()
                WatchSection(heart: watch)
                HealthSection(health: health)
                OwnerSection(owner: owner)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                }
            }
        }
        .onAppear {
            hasToken = tokens.load() != nil
        }
        .task {
            glassesChoices = settings.glassesChoices(connected: await voice.connectedHeadsets())
        }
        .onChange(of: address) { _, newAddress in
            settings.gatewayAddress = newAddress
        }
        .onChange(of: language) { _, newLanguage in
            settings.localeIdentifier = newLanguage
        }
        .onChange(of: silenceWait) { _, newWait in
            settings.silenceWait = newWait
        }
        .onChange(of: interruptsByTalking) { _, isOn in
            settings.interruptsByTalking = isOn
        }
        .onChange(of: isPCVoiceOn) { _, isOn in
            settings.isPCVoiceOn = isOn
        }
        .onChange(of: speaksFirst) { _, isOn in
            settings.speaksFirst = isOn
            news.isOn = isOn
        }
        .onChange(of: glassesID) { _, newID in
            settings.glasses = glassesChoices.first { $0.id == newID }
            voice.followGlassesChoice()
        }
        .onChange(of: isArmedModeOn) { _, isOn in
            settings.isArmedModeOn = isOn
            Task { await voice.setArmed(isOn) }
        }
        // A swipe down must not throw away a token that the user typed and did not save.
        .interactiveDismissDisabled(hasTypedToken)
    }

    private var addressSection: some View {
        Section {
            TextField("http://192.168.1.5:8080", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        } header: {
            Text("Gateway address")
        } footer: {
            Text("The address of the gateway, for example http://192.168.1.5:8080. The app adds http:// when you leave it out.")
        }
    }

    private var tokenSection: some View {
        Section {
            SecureField("Gateway token", text: $newToken)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(saveToken)
            Text(hasToken ? "A token is saved" : "No token saved")
                .foregroundStyle(.secondary)
            Button("Save token", action: saveToken)
                .disabled(!hasTypedToken)
            if hasToken {
                Button("Delete token", role: .destructive, action: deleteToken)
            }
            if let tokenError {
                Text(tokenError)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Gateway token")
        } footer: {
            Text("The token is kept in the Keychain. The app never shows it again. Typing a new token replaces the saved one.")
        }
    }

    private var languageSection: some View {
        Section {
            Picker("Language", selection: $language) {
                ForEach(languageOptions, id: \.self) { identifier in
                    Text(Self.name(of: identifier)).tag(identifier)
                }
            }
            .pickerStyle(.navigationLink)
        } header: {
            Text("Language")
        } footer: {
            if supportedLanguages.contains(language) {
                Text("The language you speak, and the language of the answer's voice.")
            } else {
                Text("Speech recognition does not support this language. Choose another one.")
            }
        }
    }

    private var listeningSection: some View {
        Section {
            Stepper(value: $silenceWait, in: SettingsStore.silenceWaitRange, step: 200) {
                LabeledContent("Wait after you stop talking", value: String(format: "%.1f s", Double(silenceWait) / 1_000))
            }
            Toggle("Talking stops the answer", isOn: $interruptsByTalking)
        } header: {
            Text("Listening")
        } footer: {
            Text("""
            How long the app waits before it sends your question. It waits 1.8 seconds longer when your sentence sounds \
            unfinished. Choose more when it cuts you off, and less when you wait too long for the answer.

            With "Talking stops the answer", what you say over an answer is your next question. Turn it off when the answer stops \
            by itself. Then only "Hey Aternis" stops it.
            """)
        }
    }

    private var voiceSection: some View {
        Section {
            Toggle("PC voice", isOn: $isPCVoiceOn)
        } header: {
            Text("Voice")
        } footer: {
            Text("Plays the answer with the voice of the PC. The iPhone voice speaks when it is off, or when the PC sends no sound.")
        }
    }

    private var glassesSection: some View {
        Section {
            Picker("Glasses", selection: $glassesID) {
                Text("Automatic (Meta glasses)").tag(nil as String?)
                ForEach(glassesChoices) { headset in
                    Text(headset.name).tag(headset.id as String?)
                }
            }
        } header: {
            Text("Glasses")
        } footer: {
            Text("""
            Armed mode listens only through your glasses, and not through AirPods or another headset. "Automatic" knows Meta \
            glasses by their name. If you gave yours another name, connect them, open Settings again and choose them here.
            """)
        }
    }

    private var armedSection: some View {
        Section {
            Toggle("Armed mode", isOn: $isArmedModeOn)
        } header: {
            Text("Locked phone")
        } footer: {
            Text("""
            Keeps the microphone ready while the phone is locked, so a trigger can start a question. \
            iOS shows the orange microphone dot, and the battery drains faster. Music of other apps goes on, but \
            the glasses play it at phone call quality. It pauses while Claude answers. Without the glasses the \
            microphone is off.

            To start it without opening the app: in Shortcuts, Automation, choose Bluetooth and your glasses, then "Run Immediately" \
            and the action "Listen for Hey Aternis".
            """)
        }
    }

    private var newsSection: some View {
        Section {
            Toggle("Let Aternis speak first", isOn: $speaksFirst)
        } footer: {
            Text("In armed mode, Aternis tells you its news by itself, after a soft tone and only when nobody has talked for a moment.")
        }
    }

    /// True when the token field holds something other than white space.
    private var hasTypedToken: Bool {
        !newToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func saveToken() {
        guard hasTypedToken else {
            return
        }
        do {
            try tokens.save(newToken)
            newToken = ""
            tokenError = nil
            hasToken = tokens.load() != nil
        } catch {
            tokenError = Self.message(for: error, action: "save")
        }
    }

    private func deleteToken() {
        do {
            try tokens.delete()
            tokenError = nil
            hasToken = tokens.load() != nil
        } catch {
            tokenError = Self.message(for: error, action: "delete")
        }
    }

    /// Saves a token that the user typed and did not save, then closes. The sheet stays open when the save fails.
    private func done() {
        if hasTypedToken {
            saveToken()
            guard tokenError == nil else {
                return
            }
        }
        dismiss()
    }

    /// The name of a language for the picker, for example `English (United States) (en-US)`.
    private static func name(of identifier: String) -> String {
        guard let name = Locale.current.localizedString(forIdentifier: identifier) else {
            return identifier
        }
        return "\(name) (\(identifier))"
    }

    /// The error text for the screen. It names the Keychain code and never prints the error as it is,
    /// so the token cannot appear in it.
    private static func message(for error: any Error, action: String) -> String {
        guard let error = error as? KeychainError else {
            return "The Keychain could not \(action) the token."
        }
        return "The Keychain could not \(action) the token (error \(error.status))."
    }
}
