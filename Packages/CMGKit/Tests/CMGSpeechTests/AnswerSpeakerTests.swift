import CMGCore
@testable import CMGSpeech
import Foundation
import Testing

/// Writes what it was asked to do, and lets the test say when a sound has ended.
@MainActor
private final class FakePlayer: AnswerPlaying {
    struct NoEngine: Error {}

    var onAnswerLost: (@MainActor () -> Void)?
    var hasEngine = true
    private(set) var attempts = 0
    private(set) var playing: [(pcm: Data, onPlayed: @MainActor () -> Void)] = []
    private let log: Log

    init(log: Log) {
        self.log = log
    }

    func playAnswer(_ pcm: Data, onPlayed: @escaping @MainActor () -> Void) throws {
        attempts += 1
        guard hasEngine else {
            throw NoEngine()
        }
        log.entries.append("play \(String(decoding: pcm, as: UTF8.self))")
        playing.append((pcm, onPlayed))
    }

    func stopAnswer() {
        log.entries.append("player.stop")
        playing = []
    }

    func dropStuckEngine() {
        log.entries.append("player.drop")
        playing = []
    }

    func endFirst() {
        playing.removeFirst().onPlayed()
    }

    /// The engine goes away, as when the microphone changes.
    func lose() {
        playing = []
        onAnswerLost?()
    }
}

/// A system voice whose sentences end when the test says so.
@MainActor
private final class FakeSystemVoice: Speaker {
    var onSentenceStarted: (@MainActor () -> Void)?
    private let log: Log
    private var bookkeeping = SpeakerBookkeeping<CheckedContinuation<Void, Never>>()
    private var speaking: [SentenceID] = []

    init(log: Log) {
        self.log = log
    }

    func enqueue(_ sentence: String) {
        log.entries.append("speak \(sentence)")
        speaking.append(bookkeeping.enqueue())
        onSentenceStarted?()
    }

    func endFirst() {
        for wait in bookkeeping.end(speaking.removeFirst()) {
            wait.resume()
        }
    }

    func waitUntilFinished() async {
        await withCheckedContinuation { continuation in
            for wait in bookkeeping.wait(continuation) {
                wait.resume()
            }
        }
    }

    func stopNow() {
        log.entries.append("voice.stop")
        speaking = []
        for wait in bookkeeping.stop() {
            wait.resume()
        }
    }

    func rebuild() {
        log.entries.append("voice.rebuild")
    }
}

@MainActor
private final class Log {
    var entries: [String] = []
}

/// Counts the waits between two attempts to play, and does not wait. The wait for a stuck sound ends only when the test wants it.
@MainActor
private final class NoWaitClock: TurnClock {
    private(set) var sleeps = 0
    var isSoundStuck = false

    nonisolated func now() -> Duration {
        .zero
    }

    func sleep(for duration: Duration) async throws {
        guard duration == AnswerSpeaker.retryDelay else {
            try await Task.sleep(for: isSoundStuck ? .zero : .seconds(60))
            return
        }
        sleeps += 1
        await Task.yield()
        try Task.checkCancellation()
    }
}

/// Becomes true when a wait of the speaker has returned.
@MainActor
private final class Flag {
    var isSet = false
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AnswerSpeakerTests {
    private let log = Log()
    private let player: FakePlayer
    private let voice: FakeSystemVoice
    private let speaker: AnswerSpeaker
    private let clock = NoWaitClock()

    init() {
        player = FakePlayer(log: log)
        voice = FakeSystemVoice(log: log)
        speaker = AnswerSpeaker(player: player, systemVoice: voice, clock: clock)
    }

    private func sound(_ name: String) -> AnswerAudio {
        AnswerAudio(text: "text of \(name)", pcm: Data(name.utf8))
    }

    private func silent(_ text: String) -> AnswerAudio {
        AnswerAudio(text: text, pcm: Data())
    }

    /// Lets the tasks of the speaker run. The main actor runs its jobs in order.
    private func settle() async {
        for _ in 0..<100 {
            await Task.yield()
        }
    }

    private func startWait() async -> Flag {
        let flag = Flag()
        Task {
            await speaker.waitUntilFinished()
            flag.isSet = true
        }
        await settle()
        return flag
    }

    @Test func theFirstSoundPlaysInsideTheCallAndTheNextOnesFollowWithoutAGap() {
        speaker.enqueue(sound("a"))
        #expect(log.entries == ["play a"])

        // The player has them all, so it can join them.
        speaker.enqueue(sound("b"))
        speaker.enqueue(sound("c"))
        #expect(log.entries == ["play a", "play b", "play c"])
    }

    @Test func eachSoundReportsItsStartOnce() {
        var starts = 0
        speaker.onSentenceStarted = { starts += 1 }

        speaker.enqueue(sound("a"))
        speaker.enqueue(sound("b"))
        #expect(starts == 1)

        player.endFirst()
        #expect(starts == 2)
        player.endFirst()
        #expect(starts == 2)
    }

    @Test func aSentenceWithoutSoundIsSpokenAtItsPlace() async {
        speaker.enqueue(sound("a"))
        speaker.enqueue(silent("no sound"))
        speaker.enqueue(sound("c"))
        #expect(log.entries == ["play a"])

        player.endFirst()
        #expect(log.entries == ["play a", "speak no sound"])

        await settle()
        #expect(log.entries.count == 2)
        voice.endFirst()
        await settle()
        #expect(log.entries == ["play a", "speak no sound", "play c"])
    }

    @Test func textAloneGoesToTheSystemVoiceAtOnce() {
        speaker.enqueue("One.")
        speaker.enqueue("Two.")

        #expect(log.entries == ["speak One.", "speak Two."])
    }

    @Test func theWaitReturnsWhenTheLastSoundHasPlayed() async {
        speaker.enqueue(sound("a"))
        speaker.enqueue(sound("b"))
        let done = await startWait()

        player.endFirst()
        await settle()
        #expect(!done.isSet)

        player.endFirst()
        await settle()
        #expect(done.isSet)
    }

    @Test func theWaitCoversASpokenSentenceAtTheEnd() async {
        speaker.enqueue(sound("a"))
        speaker.enqueue(silent("last"))
        let done = await startWait()

        player.endFirst()
        await settle()
        #expect(!done.isSet)

        voice.endFirst()
        await settle()
        #expect(done.isSet)
    }

    @Test func stopNowStopsBothVoicesEndsTheWaitAndDropsTheRest() async {
        speaker.enqueue(sound("a"))
        speaker.enqueue(silent("no sound"))
        let done = await startWait()
        let lateEnd = player.playing[0].onPlayed

        speaker.stopNow()
        #expect(log.entries == ["play a", "player.stop", "voice.stop"])
        await settle()
        #expect(done.isSet)

        // A late report of the stopped sound does not touch the next answer.
        speaker.enqueue(sound("next"))
        let nextDone = await startWait()
        lateEnd()
        await settle()
        #expect(!nextDone.isSet)
        #expect(log.entries.suffix(1) == ["play next"])
    }

    @Test func aLostEnginePlaysTheRestAgainInOrder() async {
        speaker.enqueue(sound("a"))
        speaker.enqueue(sound("b"))
        player.endFirst()
        let done = await startWait()

        player.lose()
        // It comes while the engine is away, and it must not overtake "b".
        speaker.enqueue(sound("c"))
        await settle()

        #expect(log.entries == ["play a", "play b", "play b", "play c"])
        #expect(!done.isSet)
        // The route settles first, so the start of "b" is not heard twice more.
        #expect(clock.sleeps == 1)
    }

    @Test func aLateEngineIsAwaited() async {
        player.hasEngine = false
        speaker.enqueue(sound("a"))
        await waitForAttempts(3)
        player.hasEngine = true
        await settle()

        #expect(log.entries == ["play a"])
    }

    @Test func withoutAnEngineTheSystemVoiceSpeaks() async {
        player.hasEngine = false
        speaker.enqueue(sound("a"))
        speaker.enqueue(sound("b"))
        await settle()

        #expect(log.entries == ["player.stop", "speak text of a", "speak text of b"])
        #expect(player.attempts == AnswerSpeaker.attempts + 1)
    }

    @Test func aSoundThatNeverEndsIsSpokenInstead() async {
        clock.isSoundStuck = true
        speaker.enqueue(sound("a"))
        speaker.enqueue(sound("b"))
        while !log.entries.contains("speak text of b") {
            await Task.yield()
        }

        // The recogniser uses the same engine for the next question and for "Hey Aternis".
        #expect(log.entries == ["play a", "play b", "player.drop", "player.stop", "speak text of a", "speak text of b"])
        let done = await startWait()
        #expect(!done.isSet)
        voice.endFirst()
        voice.endFirst()
        await settle()
        #expect(done.isSet)
    }

    @Test func stopNowEndsTheAttempts() async {
        player.hasEngine = false
        speaker.enqueue(sound("a"))

        speaker.stopNow()
        await settle()

        #expect(player.attempts == 1)
        #expect(log.entries == ["player.stop", "voice.stop"])
    }

    @Test func rebuildingStopsAndRebuildsTheSystemVoice() {
        speaker.enqueue(sound("a"))

        speaker.rebuild()

        #expect(log.entries == ["play a", "player.stop", "voice.stop", "voice.rebuild"])
    }

    private func waitForAttempts(_ count: Int) async {
        while player.attempts < count {
            await Task.yield()
        }
    }
}
