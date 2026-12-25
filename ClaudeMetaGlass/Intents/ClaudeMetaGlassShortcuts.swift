import AppIntents

/// Offers the intent to Siri, Spotlight, the Shortcuts app and the Action Button, with no set-up by the user.
/// Every phrase must contain the name of the app. That is a rule of iOS.
/// iOS 17.4 is the first that allows `if #available` in this list.
@available(iOS 17.4, *)
struct ClaudeMetaGlassShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartListeningIntent(),
            phrases: [
                "Talk to \(.applicationName)",
                "Ask \(.applicationName)",
            ],
            shortTitle: "Talk",
            systemImageName: "eyeglasses"
        )
        if #available(iOS 26.0, *) {
            AppShortcut(
                intent: StartArmedIntent(),
                phrases: ["Start listening with \(.applicationName)"],
                shortTitle: "Listen",
                systemImageName: "mic"
            )
        }
    }
}
