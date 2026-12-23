@testable import CMGSpeech
import Testing

struct WakePhraseListenerTests {
    @Test func aRecognitionThatFailsAtOnceIsNotRestartedInATightLoop() {
        #expect(WakePhraseListener.pause(afterRunning: .milliseconds(50)) == .seconds(5))
    }

    @Test func aRecognitionThatRanRestartsSoon() {
        #expect(WakePhraseListener.pause(afterRunning: .seconds(20)) == .milliseconds(300))
    }
}
