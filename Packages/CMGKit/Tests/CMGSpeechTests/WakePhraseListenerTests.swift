import AVFAudio
import CMGAudio
import CMGCore
@testable import CMGSpeech
import Foundation
import os
import Speech
import Testing

struct WakePhraseListenerTests {
    @Test func aRecognitionThatFailsAtOnceIsNotRestartedInATightLoop() {
        #expect(WakePhraseListener.pause(afterRunning: .milliseconds(50)) == .seconds(5))
    }

    @Test func aRecognitionThatRanRestartsSoon() {
        #expect(WakePhraseListener.pause(afterRunning: .seconds(20)) == .milliseconds(300))
    }

    @Test func theStatusTellsWhetherTheRecogniserKnowsTheName() {
        #expect(WakePhraseListener.listeningStatus(isOnDevice: true, hasModel: true, modelFailure: nil) == "listening (on device, name trained)")
        #expect(WakePhraseListener.listeningStatus(isOnDevice: true, hasModel: false, modelFailure: nil) == "listening (on device)")
        #expect(WakePhraseListener.listeningStatus(isOnDevice: true, hasModel: false, modelFailure: "no space")
            == "listening (on device, name training failed: no space)")
        #expect(WakePhraseListener.listeningStatus(isOnDevice: false, hasModel: false, modelFailure: nil) == "listening (Apple server)")
    }

    /// News waits for a quiet moment (ADR 0066). `QuietTimeTests` has the tests of what is quiet.
    @Test func theTapHearsThatNobodyTalks() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        silence.frameLength = 1_600
        let quiet = OSAllocatedUnfairLock(initialState: QuietTime())
        let consume = WakePhraseListener.appending(
            to: WakeRequestBox(request: SFSpeechAudioBufferRecognitionRequest()), listeningWith: quiet)
        #expect(quiet.withLock { $0.lasted(until: .now) } == nil)

        consume(silence)

        #expect(quiet.withLock { $0.lasted(until: .now) } != nil)
    }

    /// A restart in the middle of a sentence cuts "Hey Aternis" in two, and neither half is the phrase.
    @Test func aRecognitionRestartsOnlyInAPause() {
        func canRestart(ran: Int, quietFor: Double, isConfirming: Bool = false) -> Bool {
            WakePhraseListener.canRestart(
                ran: .seconds(ran), segment: .seconds(50), quietFor: .seconds(quietFor), isConfirming: isConfirming)
        }
        #expect(!canRestart(ran: 49, quietFor: 20))
        #expect(!canRestart(ran: 50, quietFor: 0.2))
        #expect(canRestart(ran: 50, quietFor: 1.5))
        // Apple's server ends a recognition after a minute, so endless speech cannot hold the restart for ever.
        #expect(canRestart(ran: 58, quietFor: 0))
        // The phrase was heard and only has to stay for a moment. A restart would forget it.
        #expect(!canRestart(ran: 58, quietFor: 0, isConfirming: true))
    }
}

/// Apple's recogniser often writes the name for a moment and then corrects it: "united for Aternis" becomes
/// "united for eternity" (ADR 0045). These tests send the listener what the recogniser would report.
@MainActor
struct WakePhraseStaysTests {
    private static let settle = Duration.milliseconds(80)

    private func listening() -> WakePhraseListener {
        let listener = WakePhraseListener(engine: AudioEngineController(), locale: { "en-US" }, settle: Self.settle)
        listener.start()
        return listener
    }

    /// The number of times the phrase started a turn, once every wait is over.
    private func starts(of listener: WakePhraseListener) async throws -> Int {
        let events = listener.events
        let counter = Task {
            var count = 0
            for await _ in events {
                count += 1
            }
            return count
        }
        await listener.confirmation?.value
        // A wait that should have been cancelled gets the time to show itself.
        try await Task.sleep(for: Self.settle * 2)
        counter.cancel()
        return await counter.value
    }

    private func report(_ text: String, isFinal: Bool = false, to listener: WakePhraseListener) {
        listener.handle(heard: WakePhrase.isHeard(in: text), ended: isFinal, text: text, failure: nil, generation: listener.generation)
    }

    @Test func aPhraseThatStaysStartsOneTurn() async throws {
        let listener = listening()
        report("Hey Aternis", to: listener)
        report("Hey Aternis what", to: listener)
        #expect(try await starts(of: listener) == 1)
    }

    @Test func aPhraseThatAppleCorrectsStartsNothing() async throws {
        let listener = listening()
        report("united for Aternis", to: listener)
        report("united for eternity", to: listener)
        #expect(try await starts(of: listener) == 0)
    }

    @Test func aPhraseInTheFinalTextStartsAtOnce() {
        let listener = listening()
        report("Hey Aternis", isFinal: true, to: listener)
        #expect(listener.status == "off")
    }

    @Test func aPhraseThatComesBackCountsFromThen() async throws {
        let listener = listening()
        report("Hey Aternis", to: listener)
        report("Hey a turn", to: listener)
        report("Hey Aternis", to: listener)
        #expect(try await starts(of: listener) == 1)
    }

    /// The recogniser ended with an error before it wrote anything else, so nothing took the phrase back.
    @Test func aRecognitionThatEndsDuringTheWaitStillStartsATurn() async throws {
        let listener = listening()
        report("Hey Aternis", to: listener)
        listener.handle(heard: false, ended: true, text: nil, failure: "interrupted", generation: listener.generation)
        #expect(try await starts(of: listener) == 1)
    }

    @Test func anEmptyTextTakesNothingBack() async throws {
        let listener = listening()
        report("Hey Aternis", to: listener)
        report("", to: listener)
        #expect(try await starts(of: listener) == 1)
    }

    private func fail(_ times: Int, _ listener: WakePhraseListener) {
        for _ in 0..<times {
            listener.handle(heard: false, ended: true, text: nil, failure: "broken", generation: listener.generation)
        }
    }

    /// A broken model, for example after iOS cleared the temporary folder, must not keep the phrase from being heard at all.
    @Test func aModelThatFailsThreeTimesInARowIsDropped() {
        let listener = listening()
        listener.model = SFSpeechLanguageModel.Configuration(languageModel: URL.temporaryDirectory)
        fail(2, listener)
        #expect(listener.model != nil)
        fail(1, listener)
        #expect(listener.model == nil)
    }

    /// Dictation was off for example. That says nothing about the model that is ready later.
    @Test func failuresBeforeTheModelIsReadyDoNotCount() {
        let listener = listening()
        fail(5, listener)
        listener.model = SFSpeechLanguageModel.Configuration(languageModel: URL.temporaryDirectory)
        fail(1, listener)
        #expect(listener.model != nil)
    }

    /// The model heard the phrase, so it works.
    @Test func failuresOnBothSidesOfATurnAreNotInARow() {
        let listener = listening()
        listener.model = SFSpeechLanguageModel.Configuration(languageModel: URL.temporaryDirectory)
        fail(2, listener)
        report("Hey Aternis", isFinal: true, to: listener)
        listener.start()
        fail(1, listener)
        #expect(listener.model != nil)
    }

    /// Somebody presses Talk in the meantime: the turn runs already.
    @Test func stoppingDuringTheWaitStartsNothing() async throws {
        let listener = listening()
        report("Hey Aternis", to: listener)
        listener.stop()
        #expect(try await starts(of: listener) == 0)
    }

    /// The recogniser can report a moment after it was cancelled. Until then a turn has begun or ended, and the text can be from
    /// the answer, so it must not start another turn.
    @Test func aLateResultFromBeforeTheTurnStartsNothing() async throws {
        let listener = listening()
        let before = listener.generation
        listener.stop()
        listener.handle(heard: true, ended: true, text: "I am Aternis", failure: nil, generation: before)
        listener.start()
        listener.handle(heard: true, ended: true, text: "I am Aternis", failure: nil, generation: before)
        #expect(try await starts(of: listener) == 0)
        #expect(listener.lastHeard.isEmpty)
    }
}
