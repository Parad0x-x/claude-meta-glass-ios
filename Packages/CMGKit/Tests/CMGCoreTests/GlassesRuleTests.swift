import CMGCore
import Testing

/// Which Bluetooth microphone counts as the glasses (ADR 0050).
struct GlassesRuleTests {
    private func headset(_ name: String, id: String = "headset") -> AudioPort {
        AudioPort(id: id, name: name, kind: .bluetoothHFP)
    }

    @Test(arguments: [
        "Ray-Ban Meta",
        "Ray-Ban | Meta 0A1B",
        "RayBan Meta",
        "ray ban",
        "RB Meta 00XY",
        "Oakley Meta HSTN",
        "META_12",
    ])
    func theNamesOfMetaGlassesMatch(name: String) {
        #expect(GlassesRule().matches(headset(name)))
    }

    @Test(arguments: ["AirPods Pro", "Metallica speaker", "Beta Metal", "Banray", "Bose QC45", ""])
    func theNamesOfOtherHeadsetsDoNotMatch(name: String) {
        #expect(!GlassesRule().matches(headset(name)))
    }

    /// Over A2DP the glasses are only speakers, so there is no microphone to listen with.
    @Test(arguments: [AudioPortKind.bluetoothA2DP, .bluetoothLE, .builtInMicrophone])
    func onlyAnHFPPortMatches(kind: AudioPortKind) {
        let port = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: kind)
        #expect(!GlassesRule().matches(port))
        #expect(!GlassesRule(chosenID: "glasses").matches(port))
    }

    /// The owner can give the glasses any name. The choice then replaces the rule of the names.
    @Test func onlyTheChosenHeadsetMatches() {
        let rule = GlassesRule(chosenID: "renamed")
        #expect(rule.matches(headset("Sunnies", id: "renamed")))
        #expect(!rule.matches(headset("Ray-Ban Meta", id: "glasses")))
    }
}
