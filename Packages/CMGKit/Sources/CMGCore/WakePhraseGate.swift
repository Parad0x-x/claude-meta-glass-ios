import Observation

/// Lets the wake phrase listener run while armed mode has the audio and either no turn runs or the answer is spoken, for as
/// long as the app runs, and sends what it hears to the coordinator. `.armed` means the glasses microphone, never the one of
/// the phone (ADR 0044).
///
/// During the answer the phrase interrupts it. The listener can hear the answer too, so the coordinator may ignore the phrase
/// (ADR 0049).
@MainActor
public func followWakePhrase(_ listener: any TriggerSource, voice: VoiceSession, coordinator: TurnCoordinator) {
    // Any trigger can start a question; the listener gives the microphone tap back before the transcriber takes it.
    coordinator.willStartQuestion = {
        listener.stop()
    }
    func followState() {
        if voice.armedState == .armed, coordinator.state == .idle || coordinator.state == .speaking {
            listener.start()
        } else {
            listener.stop()
        }
    }
    Task {
        for await kind in listener.events {
            // The listener stops when it reports the phrase. After an ignored one no state changes, so it starts again here.
            if coordinator.trigger(from: kind) != .accepted {
                followState()
            }
        }
    }
    Task {
        while true {
            followState()
            await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = voice.armedState
                    _ = coordinator.state
                } onChange: {
                    changed.resume()
                }
            }
            // onChange runs before the new value is stored; read it after the setter has finished.
            await Task.yield()
        }
    }
}
