@testable import CMGCore
import Foundation
import Testing

/// Tests of `wearing`, the name of one wearing of the glasses for the gateway (ADR 0063).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct WearingTests {
    private nonisolated static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private nonisolated static let airPods = AudioPort(id: "airpods", name: "AirPods Pro", kind: .bluetoothHFP)
    private nonisolated static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private nonisolated static let airPodsRoute = AudioRoute(inputs: [airPods], outputs: [airPods])
    private nonisolated static let phoneRoute = AudioRoute(
        inputs: [AudioPort(id: "mic", name: "iPhone Microphone", kind: .builtInMicrophone)],
        outputs: [AudioPort(id: "receiver", name: "Receiver", kind: .builtInReceiver)]
    )

    private let log = CallLog()
    private let session: FakeAudioSession
    private let voice: VoiceSession

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        voice = makeVoiceSession(log: log, session: session)
    }

    @Test func eachStartOfTheAppIsAnotherWearing() {
        #expect(makeVoiceSession(log: log, session: session).wearing != voice.wearing)
    }

    /// Also when they are back before the app has looked for them.
    @Test(arguments: [true, false], [true, false])
    func foldingAndUnfoldingTheGlassesIsAnotherWearing(isArmed: Bool, isQuick: Bool) async {
        if isArmed {
            await voice.setArmed(true)
        } else {
            voice.handle(.routeChanged(Self.glassesRoute, reason: .categoryChange))
        }
        let first = voice.wearing

        session.routeAfterActivation = Self.phoneRoute
        voice.handle(.routeChanged(Self.phoneRoute, reason: .oldDeviceUnavailable))
        // A question to the microphone of the phone does not count as the person who wore the glasses.
        #expect(voice.wearing != first)
        if !isQuick {
            await settle()
            #expect(voice.armedState == (isArmed ? .stopped(.noGlasses) : .off))
        }
        session.routeAfterActivation = Self.glassesRoute
        voice.handle(.routeChanged(Self.phoneRoute, reason: .newDeviceAvailable))
        voice.handle(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))
        await settle()

        let second = voice.wearing
        #expect(second != first)
        // It stays until they go again.
        voice.handle(.routeChanged(Self.glassesRoute, reason: .categoryChange))
        voice.handle(.inputsChanged)
        await settle()
        #expect(voice.wearing == second)
        #expect(voice.armedState == (isArmed ? .armed : .off))
    }

    /// iOS can take the glasses from its list with no change of the route that says why.
    @Test func glassesThatAreNotListedAnyMoreAreGone() async {
        await voice.setArmed(true)
        let first = voice.wearing

        session.routeAfterActivation = Self.phoneRoute
        voice.handle(.inputsChanged)
        await settle()

        #expect(voice.armedState == .stopped(.noGlasses))
        #expect(voice.wearing != first)
    }

    /// Another headset or another app takes the route for a moment. The glasses stay on the same nose.
    @Test(arguments: [
        (airPodsRoute, AudioRouteChangeReason.newDeviceAvailable),
        (phoneRoute, .categoryChange),
        (phoneRoute, .routeConfigurationChange),
        (AudioRoute.none, .override),
    ])
    func aShortChangeOfTheRouteIsTheSameWearing(route: AudioRoute, reason: AudioRouteChangeReason) async {
        let clock = TestClock()
        let voice = makeVoiceSession(log: log, session: session, clock: clock)
        let transcriber = FakeTranscriber(log: log)
        let gateway = FakeGateway(log: log)
        let coordinator = TurnCoordinator(
            voice: voice,
            cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: FakeSpeaker(log: log),
            gateway: gateway,
            clock: clock,
            locale: { "en-US" }
        )
        let observer = Task { await coordinator.observeAudioSession() }
        defer { observer.cancel() }
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        let first = voice.wearing

        transcriber.send(.partial("What time"))
        session.send(.routeChanged(route, reason: reason))
        await settle()
        session.send(.routeChanged(Self.glassesRoute, reason: .routeConfigurationChange))
        await settle()
        transcriber.send(.final("What time is it"))
        await waitUntil { !gateway.requests.isEmpty }

        #expect(gateway.requests.first?.voice?.wearing == first)
        coordinator.trigger()
        gateway.finish()
        await waitUntil { coordinator.state == .idle }
        #expect(voice.wearing == first)
    }
}
