import CMGCore
import Testing

struct AudioRouteTests {
    private let glasses = AudioPort(id: "glasses-hfp", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private let airPods = AudioPort(id: "airpods-hfp", name: "AirPods Pro", kind: .bluetoothHFP)
    private let phoneMicrophone = AudioPort(id: "built-in-mic", name: "iPhone Microphone", kind: .builtInMicrophone)
    private let receiver = AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)

    @Test func routeWithHFPInputUsesTheGlassesMicrophone() {
        let route = AudioRoute(inputs: [glasses], outputs: [glasses])
        #expect(route.hasBluetoothHFPInput)
        #expect(route.usesGlasses(GlassesRule()))
    }

    @Test func routeWithAnotherHeadsetDoesNotUseTheGlasses() {
        let route = AudioRoute(inputs: [airPods], outputs: [airPods])
        #expect(route.hasBluetoothHFPInput)
        #expect(!route.usesGlasses(GlassesRule()))
        // The user can choose it.
        #expect(route.usesGlasses(GlassesRule(chosenID: airPods.id)))
    }

    /// The input is what counts. Glasses that only play the sound do not hear the user.
    @Test func glassesThatAreOnlyTheOutputAreNotUsed() {
        #expect(!AudioRoute(inputs: [airPods], outputs: [glasses]).usesGlasses(GlassesRule()))
    }

    @Test func routeWithOnlyThePhoneMicrophoneDoesNotUseHFP() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(!route.hasBluetoothHFPInput)
    }

    @Test func emptyRouteDoesNotUseHFP() {
        #expect(!AudioRoute.none.hasBluetoothHFPInput)
    }

    @Test func preferredInputIsTheHFPPortWhenSeveralInputsExist() {
        let preferred = AudioRoute.preferredInput(among: [phoneMicrophone, glasses], glasses: GlassesRule())
        #expect(preferred == glasses)
    }

    @Test func theGlassesArePreferredToAnotherHeadset() {
        #expect(AudioRoute.preferredInput(among: [phoneMicrophone, airPods, glasses], glasses: GlassesRule()) == glasses)
        let choice = GlassesRule(chosenID: airPods.id)
        #expect(AudioRoute.preferredInput(among: [phoneMicrophone, glasses, airPods], glasses: choice) == airPods)
    }

    /// The talk button works with any microphone, and a headset is closer to the mouth than the phone.
    @Test func withoutTheGlassesAnotherHeadsetIsPreferred() {
        #expect(AudioRoute.preferredInput(among: [phoneMicrophone, airPods], glasses: GlassesRule()) == airPods)
    }

    @Test func noPreferredInputWithoutAnHFPPort() {
        #expect(AudioRoute.preferredInput(among: [phoneMicrophone], glasses: GlassesRule()) == nil)
    }

    @Test func thePhoneMicrophoneIsLeftForTheGlasses() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: nil, glasses: GlassesRule()) == glasses)
        // A request for another device does not count.
        #expect(
            route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: phoneMicrophone.id, glasses: GlassesRule()) == glasses
        )
    }

    @Test func anotherHeadsetIsLeftForTheGlasses() {
        let route = AudioRoute(inputs: [airPods], outputs: [airPods])
        #expect(route.inputToAskFor(among: [airPods, glasses], askedFor: nil, glasses: GlassesRule()) == glasses)
        #expect(route.inputToAskFor(among: [airPods, glasses], askedFor: airPods.id, glasses: GlassesRule()) == glasses)
    }

    /// iOS has chosen between two headsets that are not the glasses. The app has no reason to know better.
    @Test func anotherHeadsetIsNotLeftForAThirdOne() {
        let other = AudioPort(id: "bose", name: "Bose QC45", kind: .bluetoothHFP)
        let route = AudioRoute(inputs: [airPods], outputs: [airPods])
        #expect(route.inputToAskFor(among: [other, airPods], askedFor: nil, glasses: GlassesRule()) == nil)
    }

    @Test func nothingIsAskedWhenTheGlassesAreInUseOrAway() {
        let onGlasses = AudioRoute(inputs: [glasses], outputs: [glasses])
        #expect(onGlasses.inputToAskFor(among: [phoneMicrophone, airPods, glasses], askedFor: nil, glasses: GlassesRule()) == nil)
        let onPhone = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(onPhone.inputToAskFor(among: [phoneMicrophone], askedFor: nil, glasses: GlassesRule()) == nil)
    }

    /// Every request can cause a route change, and a route change asks again. So the same request is not made twice.
    @Test func theSameRequestIsNotMadeTwice() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: glasses.id, glasses: GlassesRule()) == nil)
    }

    /// iOS may use a headset and not list it, or list it and not use it.
    @Test func headsetsAreTheOnesInUseAndTheOnesInTheList() {
        let route = AudioRoute(inputs: [airPods], outputs: [airPods])
        #expect(route.headsets(among: [phoneMicrophone, glasses]) == [glasses, airPods])
        #expect(route.headsets(among: [phoneMicrophone, glasses, airPods]) == [glasses, airPods])
        #expect(AudioRoute.none.headsets(among: [phoneMicrophone]).isEmpty)
    }

    @Test(arguments: [
        (AudioPortKind.bluetoothHFP, "Bluetooth HFP"),
        (.builtInMicrophone, "iPhone microphone"),
        (.builtInReceiver, "iPhone earpiece"),
        (.builtInSpeaker, "iPhone speaker"),
        (.other("MysteryPort"), "MysteryPort"),
    ])
    func portKindLabel(kind: AudioPortKind, label: String) {
        #expect(kind.label == label)
    }

    @Test func portSummaryShowsNameAndKind() {
        #expect(glasses.summary == "Ray-Ban Meta (Bluetooth HFP)")
    }

    @Test func routeSummariesListEveryPortOrSayNone() {
        let route = AudioRoute(inputs: [glasses], outputs: [])
        #expect(route.inputSummary == "Ray-Ban Meta (Bluetooth HFP)")
        #expect(route.outputSummary == "none")
    }
}
