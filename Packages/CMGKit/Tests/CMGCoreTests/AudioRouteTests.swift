import CMGCore
import Testing

struct AudioRouteTests {
    private let glasses = AudioPort(id: "glasses-hfp", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private let phoneMicrophone = AudioPort(id: "built-in-mic", name: "iPhone Microphone", kind: .builtInMicrophone)
    private let receiver = AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)

    @Test func routeWithHFPInputUsesTheGlassesMicrophone() {
        let route = AudioRoute(inputs: [glasses], outputs: [glasses])
        #expect(route.hasBluetoothHFPInput)
    }

    @Test func routeWithOnlyThePhoneMicrophoneDoesNotUseHFP() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(!route.hasBluetoothHFPInput)
    }

    @Test func emptyRouteDoesNotUseHFP() {
        #expect(!AudioRoute.none.hasBluetoothHFPInput)
    }

    @Test func preferredInputIsTheHFPPortWhenSeveralInputsExist() {
        let preferred = AudioRoute.preferredInput(among: [phoneMicrophone, glasses])
        #expect(preferred == glasses)
    }

    @Test func noPreferredInputWithoutAnHFPPort() {
        #expect(AudioRoute.preferredInput(among: [phoneMicrophone]) == nil)
    }

    @Test func thePhoneMicrophoneIsLeftForTheGlasses() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: nil) == glasses)
        // A request for another device does not count.
        #expect(route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: phoneMicrophone.id) == glasses)
    }

    @Test func nothingIsAskedWhenTheGlassesAreInUseOrAway() {
        let onGlasses = AudioRoute(inputs: [glasses], outputs: [glasses])
        #expect(onGlasses.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: nil) == nil)
        let onPhone = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(onPhone.inputToAskFor(among: [phoneMicrophone], askedFor: nil) == nil)
    }

    /// Every request can cause a route change, and a route change asks again. So the same request is not made twice.
    @Test func theSameRequestIsNotMadeTwice() {
        let route = AudioRoute(inputs: [phoneMicrophone], outputs: [receiver])
        #expect(route.inputToAskFor(among: [phoneMicrophone, glasses], askedFor: glasses.id) == nil)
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
