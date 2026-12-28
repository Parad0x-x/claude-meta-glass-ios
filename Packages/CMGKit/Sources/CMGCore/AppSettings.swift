import Foundation

/// Keeps the gateway token. The token is a secret, so the app stores it only in the Keychain
/// (`KeychainTokenStore` in `CMGGateway`). Tests use a store that keeps it in memory.
///
/// A `TokenStore` must be safe to call from any thread, because the gateway client reads the token
/// at the start of every request (ADR 0019).
public protocol TokenStore: Sendable {
    /// The saved token, or nil when there is none or it cannot be read.
    func load() -> String?
    /// Saves the token and replaces the old one. A token that is empty or has only white space deletes the saved token.
    func save(_ token: String) throws
    /// Deletes the saved token. It is not an error when there is none.
    func delete() throws
}

/// The plain settings of the app: where the gateway is, the language of speech, the wait after the last words, the glasses, and
/// the switches for armed mode, the PC voice and news.
/// It keeps them in `UserDefaults`. It never keeps the token, because that is a secret (see `TokenStore`).
public final class SettingsStore: @unchecked Sendable {
    private enum Key {
        static let gatewayAddress = "cmg.gatewayAddress"
        static let localeIdentifier = "cmg.localeIdentifier"
        static let armedMode = "cmg.armedMode"
        static let glassesCamera = "cmg.glassesCamera"
        static let pcVoice = "cmg.pcVoice"
        static let silenceWait = "cmg.silenceWait"
        static let interruptsByTalking = "cmg.interruptsByTalking"
        static let speaksFirst = "cmg.speaksFirst"
        static let glassesID = "cmg.glassesID"
        static let glassesName = "cmg.glassesName"
    }

    // UserDefaults is thread-safe, but this SDK does not mark it Sendable. `Locale` is Sendable.
    private let defaults: UserDefaults
    private let deviceLocale: Locale

    /// Creates a store on top of `defaults`. The app passes `.standard`. Tests pass a private suite.
    ///
    /// - Parameter deviceLocale: The locale of the device. It gives the language that `localeIdentifier` starts with.
    ///   Tests pass a fixed locale.
    public init(defaults: UserDefaults, deviceLocale: Locale = .current) {
        self.defaults = defaults
        self.deviceLocale = deviceLocale
    }

    /// The gateway address as the user typed it, for example `192.168.1.5:8080`. It is empty until the user sets it.
    /// `GatewayConfiguration` cleans it up when the client uses it.
    public var gatewayAddress: String {
        get { defaults.string(forKey: Key.gatewayAddress) ?? "" }
        set { defaults.set(newValue, forKey: Key.gatewayAddress) }
    }

    /// The language of speech, as a BCP 47 identifier (a language tag such as `en-US`).
    ///
    /// Until the user chooses a language, it is the language of the device, written as the language code
    /// and the region of the language, joined with `-`. Rules:
    /// - The region setting of the device is ignored. A device set to English with the region Netherlands has the
    ///   locale `en-US-u-rg-nlzzzz`. The `-u-rg-` part changes formats such as dates, not the language, and the
    ///   speech recogniser does not list it. The language gives `en-US`.
    /// - The script is dropped: `zh-Hans-CN` gives `zh-CN`.
    /// - A language with no region gives the language code alone: `en` gives `en`.
    /// - A locale with no language gives `en-US`.
    ///
    /// A language that the user has chosen is kept as it is.
    public var localeIdentifier: String {
        get { defaults.string(forKey: Key.localeIdentifier) ?? Self.languageIdentifier(of: deviceLocale) }
        set { defaults.set(newValue, forKey: Key.localeIdentifier) }
    }

    /// True when the user turned armed mode on (ADR 0035). It is off until then, because it costs battery
    /// and music plays at call quality. The app arms again when it opens and this is true.
    public var isArmedModeOn: Bool {
        get { defaults.bool(forKey: Key.armedMode) }
        set { defaults.set(newValue, forKey: Key.armedMode) }
    }

    /// Opt in before configuring Meta's toolkit or asking for Bluetooth access (ADR 0054).
    public var usesGlassesCamera: Bool {
        get { defaults.bool(forKey: Key.glassesCamera) }
        set { defaults.set(newValue, forKey: Key.glassesCamera) }
    }

    /// True when the answer plays with the voice of the gateway, and not with the one of the phone (ADR 0046).
    /// It is on until the user turns it off.
    public var isPCVoiceOn: Bool {
        get { defaults.object(forKey: Key.pcVoice) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.pcVoice) }
    }

    /// How long the app waits after the last words before it sends the question, in milliseconds (ADR 0051).
    public var silenceWait: Int {
        get {
            let saved = defaults.object(forKey: Key.silenceWait) as? Int ?? Int(ListeningLimits().silence / .milliseconds(1))
            return min(max(saved, Self.silenceWaitRange.lowerBound), Self.silenceWaitRange.upperBound)
        }
        set { defaults.set(newValue, forKey: Key.silenceWait) }
    }

    /// True when any words of the user stop the answer. When it is false, only "Hey Aternis" does (ADR 0052).
    public var interruptsByTalking: Bool {
        get { defaults.object(forKey: Key.interruptsByTalking) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.interruptsByTalking) }
    }

    /// True when Aternis may start to speak without a question (ADR 0066). It is on until the user turns it off.
    public var speaksFirst: Bool {
        get { defaults.object(forKey: Key.speaksFirst) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.speaksFirst) }
    }

    /// The values that the user can choose for `silenceWait`.
    public static let silenceWaitRange = 1_000 ... 4_000

    /// The limits of the next question. Read them again for every question, because the user can change the wait.
    public var listeningLimits: ListeningLimits {
        ListeningLimits(silence: .milliseconds(silenceWait))
    }

    /// The headset that the user chose as the glasses (ADR 0050). Nil until then: the app knows the glasses by their name.
    public var glasses: AudioPort? {
        get {
            defaults.string(forKey: Key.glassesID).map { id in
                AudioPort(id: id, name: defaults.string(forKey: Key.glassesName) ?? id, kind: .bluetoothHFP)
            }
        }
        set {
            defaults.set(newValue?.id, forKey: Key.glassesID)
            defaults.set(newValue?.name, forKey: Key.glassesName)
        }
    }

    /// Tells which headset is the glasses. Read it again for every use, because the user can change it.
    public var glassesRule: GlassesRule {
        GlassesRule(chosenID: glasses?.id)
    }

    /// The headsets to choose from in Settings: the connected ones, and the chosen one also when it is away.
    public func glassesChoices(connected: [AudioPort]) -> [AudioPort] {
        guard let glasses, !connected.contains(where: { $0.id == glasses.id }) else {
            return connected
        }
        return connected + [glasses]
    }

    /// The language used when the device locale has no language.
    private static let fallbackLocaleIdentifier = "en-US"

    private static func languageIdentifier(of locale: Locale) -> String {
        // `Locale.Language.region` is the region of the language (US in `en-US`), not the `rg` override.
        guard let code = locale.language.languageCode?.identifier else {
            return fallbackLocaleIdentifier
        }
        guard let region = locale.language.region?.identifier else {
            return code
        }
        return "\(code)-\(region)"
    }
}

/// Builds the gateway configuration from the saved address and the saved token.
///
/// Returns nil when the user has not set the gateway up: no token, or an address that cannot work
/// (see `GatewayConfiguration.init(address:token:)`). Call it again for every request, and do not keep the result.
public func gatewayConfiguration(settings: SettingsStore, tokens: any TokenStore) -> GatewayConfiguration? {
    GatewayConfiguration(address: settings.gatewayAddress, token: tokens.load() ?? "")
}
