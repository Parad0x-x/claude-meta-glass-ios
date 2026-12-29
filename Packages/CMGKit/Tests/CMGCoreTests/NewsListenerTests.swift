@testable import CMGCore
import Foundation
import Testing

/// Tests of the connection for news and of the moment when the news is spoken (ADR 0066).
// The time limit turns a test that waits forever into a failure.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct NewsListenerTests {
    private static let glasses = AudioPort(id: "glasses", name: "Ray-Ban Meta", kind: .bluetoothHFP)
    private static let glassesRoute = AudioRoute(inputs: [glasses], outputs: [glasses])
    private static let broken = GatewayError(code: .unreachable, message: "no connection")

    private let log = CallLog()
    private let session: FakeAudioSession
    private let transcriber: FakeTranscriber
    private let speaker: FakeSpeaker
    private let gateway: FakeGateway
    private let clock = TestClock()
    private let voice: VoiceSession
    private let coordinator: TurnCoordinator
    private let microphone = FakeQuiet()
    private let news: NewsListener
    private let learned = Learned()

    /// The words that the recogniser got.
    @MainActor
    private final class Learned {
        var lists: [[UncommonWord]] = []
    }

    /// How long the glasses microphone has heard no voice.
    @MainActor
    private final class FakeQuiet {
        var time: Duration? = .seconds(60)
    }

    init() {
        session = FakeAudioSession(log: log, routeAfterActivation: Self.glassesRoute)
        transcriber = FakeTranscriber(log: log)
        speaker = FakeSpeaker(log: log)
        gateway = FakeGateway(log: log)
        voice = makeVoiceSession(log: log, session: session, clock: clock)
        coordinator = TurnCoordinator(
            voice: voice,
            cues: FakeCues(log: log),
            microphone: FakeMicrophonePermission(log: log),
            speech: FakeSpeechPermission(log: log),
            transcriber: transcriber,
            speaker: speaker,
            gateway: gateway,
            clock: clock,
            locale: { "en-US" },
            sessionID: "session-1"
        )
        news = NewsListener(
            gateway: gateway, coordinator: coordinator, voice: voice, clock: clock, isOn: true, quietTime: { [microphone] in microphone.time },
            onWords: { [learned] in learned.lists.append($0) })
    }

    /// Arms, and returns when the connection is there.
    private func connect() async {
        await voice.setArmed(true)
        await waitUntil { gateway.newsConnections.count == 1 }
        gateway.sendNews(.opened)
        await settle()
    }

    private func send(_ id: String, lifetime: Duration = .seconds(1_800)) async {
        gateway.sendNews(.news(News(id: id, lifetime: lifetime)))
        await settle()
    }

    private func pass(_ duration: Duration) async {
        clock.advance(by: duration)
        await settle()
    }

    /// The news that the app asked for, in order.
    private var asked: [String] {
        gateway.requests.compactMap(\.news)
    }

    /// The gateway answers the last request, and the user has no question after it.
    private func answer(_ text: String = "It is done, sir.") async {
        gateway.send(.delta(text))
        gateway.send(.done(TurnSummary(stopReason: "end_conversation", firstTokenMilliseconds: 20, totalMilliseconds: 100)))
        gateway.finish()
        await settle()
        #expect(coordinator.state == .idle)
    }

    // MARK: The connection

    @Test func theConnectionIsThereWhileTheAppIsArmed() async {
        await settle()
        #expect(gateway.newsConnections.isEmpty)
        await connect()
        #expect(gateway.newsConnections == [.init(sessionID: "session-1", wearing: voice.wearing)])

        await voice.setArmed(false)
        await waitUntil { gateway.lastNewsConnectionWasClosed }
        await pass(.seconds(600))
        #expect(gateway.newsConnections.count == 1)

        await voice.setArmed(true)
        await waitUntil { gateway.newsConnections.count == 2 }
    }

    /// ADR 0069. They are no news, so nothing is told.
    @Test func theWordsOfTheGatewayGoToTheRecogniser() async {
        await connect()
        let words = [UncommonWord(text: "hamartia", sounds: ["h @ m \"A r t i @"])]
        gateway.sendNews(.words(words))
        await pass(.seconds(60))
        #expect(learned.lists == [words])
        #expect(asked.isEmpty)
    }

    @Test func theSwitchTurnsItOffAndOn() async {
        await connect()
        news.isOn = false
        await waitUntil { gateway.lastNewsConnectionWasClosed }
        news.isOn = true
        await waitUntil { gateway.newsConnections.count == 2 }
    }

    @Test func aQuestionKeepsTheConnection() async {
        await connect()
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        coordinator.trigger()
        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(gateway.newsConnections.count == 1)
        #expect(!gateway.lastNewsConnectionWasClosed)
    }

    @Test func itConnectsAgainMoreAndMoreSlowly() async {
        await voice.setArmed(true)
        await waitUntil { gateway.newsConnections.count == 1 }
        for (index, pause) in [2, 5, 15, 30, 60, 60].enumerated() {
            gateway.finishNews(throwing: index.isMultiple(of: 2) ? Self.broken : nil)
            await waitUntil { clock.sleeperCount == 1 }
            await pass(.seconds(pause) - .milliseconds(1))
            #expect(gateway.newsConnections.count == index + 1)
            await pass(.milliseconds(1))
            #expect(gateway.newsConnections.count == index + 2)
        }
        // Nobody hears or sees that it failed.
        #expect(coordinator.failure == nil)
        #expect(!log.entries.contains { $0.hasPrefix("speak") || $0.hasPrefix("cue") })
    }

    /// A gateway that accepts and hangs up at once must not get a request every 2 seconds for ever.
    @Test(arguments: [(59, 5), (60, 2)])
    func onlyAConnectionThatHeldStartsThePausesAgain(held: Int, pause: Int) async {
        await connect()
        gateway.finishNews(throwing: Self.broken)
        await waitUntil { clock.sleeperCount == 1 }
        await pass(.seconds(2))
        gateway.sendNews(.opened)
        await settle()
        await pass(.seconds(held))
        gateway.finishNews()
        await waitUntil { clock.sleeperCount == 1 }

        await pass(.seconds(pause) - .milliseconds(1))
        #expect(gateway.newsConnections.count == 2)
        await pass(.milliseconds(1))
        #expect(gateway.newsConnections.count == 3)
    }

    @Test func aNetworkThatComesBackConnectsAtOnce() async {
        news.networkChanged(isThere: true)
        await connect()
        news.networkChanged(isThere: true)
        await settle()
        #expect(gateway.newsConnections.count == 1)

        news.networkChanged(isThere: false)
        gateway.finishNews(throwing: Self.broken)
        await waitUntil { clock.sleeperCount == 1 }
        news.networkChanged(isThere: true)
        await waitUntil { gateway.newsConnections.count == 2 }
        // The pause that ran is over.
        #expect(clock.sleeperCount == 0)
    }

    @Test func withoutArmedModeTheNetworkChangesNothing() async {
        news.networkChanged(isThere: false)
        news.networkChanged(isThere: true)
        await settle()
        #expect(gateway.newsConnections.isEmpty)
    }

    /// An older gateway does not know the path.
    @Test func afterA404OnlyArmedModeTriesAgain() async {
        await connect()
        gateway.finishNews(throwing: GatewayError(code: .notFound, message: "404"))
        await settle()
        #expect(clock.sleeperCount == 0)
        news.networkChanged(isThere: false)
        news.networkChanged(isThere: true)
        voice.glassesReported(isWorn: false)
        await pass(.seconds(600))
        #expect(gateway.newsConnections.count == 1)

        await voice.setArmed(false)
        await settle()
        await voice.setArmed(true)
        await waitUntil { gateway.newsConnections.count == 2 }
    }

    @Test func anotherWearingIsAnotherConnection() async {
        await connect()
        let first = voice.wearing
        voice.glassesReported(isWorn: false)
        await waitUntil { gateway.newsConnections.count == 2 }
        #expect(gateway.newsConnections.last?.wearing == voice.wearing)
        #expect(voice.wearing != first)
        #expect(gateway.openNewsConnections == 1)
    }

    // MARK: A good moment

    @Test func newsIsToldWhenNobodyTalks() async {
        microphone.time = .seconds(1)
        await connect()
        await send("n1")
        #expect(asked.isEmpty)

        // Somebody said something again.
        microphone.time = .milliseconds(3_500)
        await pass(.seconds(3))
        #expect(asked.isEmpty)
        microphone.time = .seconds(4)
        await pass(.milliseconds(500))
        #expect(asked == ["n1"])
        await answer()
        #expect(speaker.sentences == ["It is done, sir."])
        #expect(clock.sleeperCount == 0)
    }

    /// The listener has just started, or the recogniser is not there. Then nobody knows if somebody talks.
    @Test func aMicrophoneThatHearsNothingIsNoGoodMoment() async {
        microphone.time = nil
        await connect()
        await send("n1")
        await pass(.seconds(4))
        #expect(asked.isEmpty)
        microphone.time = .seconds(4)
        await pass(.seconds(4))
        #expect(asked == ["n1"])
    }

    @Test func newsWaitsForTheEndOfATurn() async {
        await connect()
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        await send("n1")
        #expect(asked.isEmpty)
        coordinator.trigger()
        await waitUntil { asked == ["n1"] }
    }

    @Test func theOldestGoesFirstAndTheNextTenSecondsLater() async {
        await connect()
        gateway.sendNews(.news(News(id: "n1", lifetime: .seconds(1_800))))
        gateway.sendNews(.news(News(id: "n2", lifetime: .seconds(60))))
        await settle()
        #expect(asked == ["n1"])
        await answer()
        await pass(.milliseconds(9_999))
        #expect(asked == ["n1"])
        await pass(.milliseconds(1))
        #expect(asked == ["n1", "n2"])
    }

    @Test func oldNewsIsDropped() async {
        microphone.time = .zero
        await connect()
        await send("n1", lifetime: .seconds(10))
        await send("n2", lifetime: .seconds(100))
        for _ in 0..<3 {
            await pass(.seconds(4))
        }
        microphone.time = .seconds(4)
        await pass(.seconds(4))
        #expect(asked == ["n2"])
    }

    @Test func theSameNewsIsToldOnce() async {
        await connect()
        await send("n1")
        await send("n1")
        await answer()
        gateway.finishNews(throwing: Self.broken)
        await waitUntil { clock.sleeperCount == 1 }
        await pass(.seconds(2))
        #expect(gateway.newsConnections.count == 2)
        await send("n1")
        await pass(.seconds(60))
        #expect(asked == ["n1"])
    }

    @Test func newsThatIsGoneIsNotTold() async {
        microphone.time = .zero
        await connect()
        await send("n1")
        await send("n2")
        gateway.sendNews(.gone(id: "n1"))
        await settle()
        microphone.time = .seconds(4)
        await pass(.seconds(4))
        #expect(asked == ["n2"])
    }

    @Test func newsThatGoesWhileItIsFetchedIsNotSpoken() async {
        await connect()
        await send("n1")
        #expect(asked == ["n1"])
        gateway.sendNews(.gone(id: "n1"))
        await settle()
        await answer()
        await pass(.seconds(600))
        #expect(speaker.sentences.isEmpty)
        #expect(asked == ["n1"])
    }

    @Test func whenThereIsNothingToSayTheAppDoesNotAskAgain() async {
        await connect()
        await send("n1")
        gateway.send(.done(TurnSummary(stopReason: "end_turn", firstTokenMilliseconds: nil, totalMilliseconds: 5)))
        await settle()
        await pass(.seconds(600))
        #expect(asked == ["n1"])
    }

    /// News that the gateway cannot tell must not hold the rest.
    @Test func afterAFailureTheAppWaitsAMinuteAndTakesTheNextOne() async {
        await connect()
        await send("n1")
        await send("n2")
        gateway.finish(throwing: Self.broken)
        await settle()
        await pass(.milliseconds(59_999))
        #expect(asked == ["n1"])
        await pass(.milliseconds(1))
        #expect(asked == ["n1", "n2"])
        await answer()
        await pass(.seconds(10))
        #expect(asked == ["n1", "n2", "n1"])
    }

    @Test func aQuestionInTheMomentOfTheNewsGoesFirst() async {
        await connect()
        await send("n1")
        coordinator.trigger()
        await waitUntil { transcriber.isTranscribing }
        #expect(gateway.lastStreamWasCancelled)
        coordinator.trigger()
        await waitUntil { coordinator.state == .idle }
        await settle()
        #expect(asked == ["n1"])
        await pass(.seconds(10))
        #expect(asked == ["n1", "n1"])
        await answer()
        #expect(speaker.sentences == ["It is done, sir."])
    }

    /// The glasses are folded while the gateway still writes the news. It is told when they are back.
    @Test func newsThatWasOnItsWayWhenArmedModeEndedComesLater() async {
        await connect()
        await send("n1")
        await voice.setArmed(false)
        await waitUntil { gateway.lastStreamWasCancelled }
        await settle()
        await pass(.seconds(60))
        #expect(asked == ["n1"])

        await voice.setArmed(true)
        await waitUntil { asked == ["n1", "n1"] }
    }

    /// With the switch off nothing is told any more, also not what was heard of before.
    @Test func theSwitchHoldsTheNews() async {
        microphone.time = .zero
        await connect()
        await send("n1")
        news.isOn = false
        microphone.time = .seconds(60)
        await pass(.seconds(60))
        #expect(asked.isEmpty)
    }
}
