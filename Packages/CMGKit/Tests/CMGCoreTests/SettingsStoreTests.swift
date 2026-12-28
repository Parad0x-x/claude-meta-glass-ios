import CMGCore
import Foundation
import Testing

// One at a time: on Linux, `UserDefaults` sometimes loses a value when several suites change at once.
@Suite(.serialized)
struct SettingsStoreTests {
    /// Makes a `UserDefaults` that is private to one test, and removes it when the test ends.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suiteName = "cmg.tests.settings.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Could not create the UserDefaults suite \(suiteName)")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(defaults)
    }

    @Test func glassesCameraRequiresAnExplicitOptIn() {
        withDefaults { defaults in
            let store = SettingsStore(defaults: defaults)
            #expect(!store.usesGlassesCamera)
            store.usesGlassesCamera = true
            #expect(SettingsStore(defaults: defaults).usesGlassesCamera)
            store.usesGlassesCamera = false
            #expect(!SettingsStore(defaults: defaults).usesGlassesCamera)
        }
    }

    @Test func gatewayAddressIsEmptyByDefault() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults).gatewayAddress == "")
        }
    }

    // MARK: The default language

    /// The default language for a device locale, with nothing saved.
    private func defaultLanguage(of deviceLocale: Locale) -> String {
        var identifier = ""
        withDefaults { defaults in
            identifier = SettingsStore(defaults: defaults, deviceLocale: deviceLocale).localeIdentifier
        }
        return identifier
    }

    @Test func theDefaultLanguageIsTheLanguageAndRegionOfTheDevice() {
        #expect(defaultLanguage(of: Locale(identifier: "en_US")) == "en-US")
        #expect(defaultLanguage(of: Locale(identifier: "ar_EG")) == "ar-EG")
    }

    @Test func theDefaultLanguageIgnoresTheRegionOverrideOfTheDevice() {
        // "-u-rg-" (the region setting of the device) changes formats like dates, not the language.
        // The recogniser lists `en-US`, and does not list `en-US-u-rg-nlzzzz`.
        #expect(defaultLanguage(of: Locale(identifier: "en_US@rg=nlzzzz")) == "en-US")
        #expect(defaultLanguage(of: Locale(identifier: "en-US-u-rg-nlzzzz")) == "en-US")
    }

    @Test func theDefaultLanguageDropsTheScript() {
        #expect(defaultLanguage(of: Locale(identifier: "zh_Hans_CN")) == "zh-CN")
        #expect(defaultLanguage(of: Locale(identifier: "zh_Hant_TW")) == "zh-TW")
    }

    @Test func aDeviceLanguageWithNoRegionGivesTheLanguageAlone() {
        #expect(defaultLanguage(of: Locale(identifier: "en")) == "en")
    }

    @Test func aDeviceLocaleWithNoLanguageGivesEnglishUS() {
        #expect(defaultLanguage(of: Locale(identifier: "")) == "en-US")
    }

    @Test func aLanguageThatTheUserChoseWinsOverTheDevice() {
        withDefaults { defaults in
            let chosen = SettingsStore(defaults: defaults, deviceLocale: Locale(identifier: "en_US"))
            chosen.localeIdentifier = "de-DE"
            let later = SettingsStore(defaults: defaults, deviceLocale: Locale(identifier: "ar_EG"))
            #expect(later.localeIdentifier == "de-DE")
        }
    }

    @Test func theDefaultLanguageFollowsTheDeviceLocaleOfTheStore() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults, deviceLocale: Locale(identifier: "fr_FR")).localeIdentifier == "fr-FR")
            #expect(SettingsStore(defaults: defaults, deviceLocale: Locale(identifier: "es_ES")).localeIdentifier == "es-ES")
        }
    }

    @Test func gatewayAddressRoundTrips() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.gatewayAddress = "mac.local:8080"
            #expect(settings.gatewayAddress == "mac.local:8080")
        }
    }

    @Test func localeIdentifierRoundTrips() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.localeIdentifier = "ar-EG"
            #expect(settings.localeIdentifier == "ar-EG")
        }
    }

    @Test func armedModeIsOffUntilTheUserTurnsItOn() {
        withDefaults { defaults in
            #expect(!SettingsStore(defaults: defaults).isArmedModeOn)

            SettingsStore(defaults: defaults).isArmedModeOn = true

            #expect(SettingsStore(defaults: defaults).isArmedModeOn)
        }
    }

    @Test func thePCVoiceIsOnUntilTheUserTurnsItOff() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults).isPCVoiceOn)

            SettingsStore(defaults: defaults).isPCVoiceOn = false

            #expect(!SettingsStore(defaults: defaults).isPCVoiceOn)
        }
    }

    @Test func aternisSpeaksFirstUntilTheUserTurnsItOff() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults).speaksFirst)

            SettingsStore(defaults: defaults).speaksFirst = false

            #expect(!SettingsStore(defaults: defaults).speaksFirst)
        }
    }

    // MARK: The wait after the last words (ADR 0051)

    @Test func theWaitIsTheOneOfTheLimitsUntilTheUserChanges() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults).silenceWait == 2_200)

            SettingsStore(defaults: defaults).silenceWait = 3_000

            #expect(SettingsStore(defaults: defaults).silenceWait == 3_000)
            #expect(SettingsStore(defaults: defaults).listeningLimits.silence == .seconds(3))
        }
    }

    @Test func aWaitOutsideTheRangeIsMovedIntoIt() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.silenceWait = 0
            #expect(settings.silenceWait == 1_000)
            settings.silenceWait = 60_000
            #expect(settings.silenceWait == 4_000)
        }
    }

    // MARK: The glasses (ADR 0050)

    private let sunnies = AudioPort(id: "sunnies", name: "Sunnies", kind: .bluetoothHFP)
    private let airPods = AudioPort(id: "airpods", name: "AirPods Pro", kind: .bluetoothHFP)

    @Test func theGlassesAreKnownByTheirNameUntilTheUserChoosesThem() {
        withDefaults { defaults in
            #expect(SettingsStore(defaults: defaults).glasses == nil)
            #expect(SettingsStore(defaults: defaults).glassesRule == GlassesRule())

            SettingsStore(defaults: defaults).glasses = sunnies
            #expect(SettingsStore(defaults: defaults).glasses == sunnies)
            #expect(SettingsStore(defaults: defaults).glassesRule == GlassesRule(chosenID: "sunnies"))

            SettingsStore(defaults: defaults).glasses = nil
            #expect(SettingsStore(defaults: defaults).glasses == nil)
            #expect(SettingsStore(defaults: defaults).glassesRule == GlassesRule())
        }
    }

    /// A picker shows nothing when its selection is not in its list, so the chosen glasses stay in it while they are away.
    @Test func theChosenGlassesAreAlwaysInTheList() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            #expect(settings.glassesChoices(connected: [airPods]) == [airPods])

            settings.glasses = sunnies
            #expect(settings.glassesChoices(connected: []) == [sunnies])
            #expect(settings.glassesChoices(connected: [airPods]) == [airPods, sunnies])
            // With the new name, when the user has renamed them.
            let renamed = AudioPort(id: "sunnies", name: "Shades", kind: .bluetoothHFP)
            #expect(settings.glassesChoices(connected: [renamed, airPods]) == [renamed, airPods])
        }
    }

    @Test func aNewStoreOnTheSameDefaultsSeesTheSavedValues() {
        withDefaults { defaults in
            let first = SettingsStore(defaults: defaults)
            first.gatewayAddress = "192.168.1.5:8080"
            first.localeIdentifier = "de-DE"

            let second = SettingsStore(defaults: defaults)
            #expect(second.gatewayAddress == "192.168.1.5:8080")
            #expect(second.localeIdentifier == "de-DE")
        }
    }

    // MARK: gatewayConfiguration(settings:tokens:)

    @Test func noTokenGivesNoConfiguration() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.gatewayAddress = "mac.local:8080"
            #expect(gatewayConfiguration(settings: settings, tokens: InMemoryTokenStore()) == nil)
        }
    }

    @Test func noAddressGivesNoConfiguration() {
        withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            #expect(gatewayConfiguration(settings: settings, tokens: InMemoryTokenStore(token: "secret")) == nil)
        }
    }

    @Test func addressAndTokenGiveAConfigurationWithTheNormalisedURL() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            settings.gatewayAddress = " mac.local:8080/ "
            let configuration = try #require(
                gatewayConfiguration(settings: settings, tokens: InMemoryTokenStore(token: "secret"))
            )
            #expect(configuration.baseURL.absoluteString == "http://mac.local:8080")
            #expect(configuration.token == "secret")
        }
    }

    @Test func theConfigurationFollowsLaterChanges() throws {
        try withDefaults { defaults in
            let settings = SettingsStore(defaults: defaults)
            let tokens = InMemoryTokenStore()
            settings.gatewayAddress = "mac.local:8080"
            #expect(gatewayConfiguration(settings: settings, tokens: tokens) == nil)

            try tokens.save("first")
            #expect(gatewayConfiguration(settings: settings, tokens: tokens)?.token == "first")

            try tokens.delete()
            #expect(gatewayConfiguration(settings: settings, tokens: tokens) == nil)
        }
    }
}
