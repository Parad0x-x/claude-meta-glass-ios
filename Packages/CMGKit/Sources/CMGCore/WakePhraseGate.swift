import Observation

/// Lets the wake phrase listener run while armed mode has the audio and no turn runs, for as long as the app runs, and
/// sends what it hears to the coordinator. `.armed` means the glasses microphone, never the one of the phone (ADR 0044).
///
/// A turn lasts from the trigger until the last follow-up question, so the listener never hears the answer, whichever voice
/// speaks it, and it listens again after every turn.
@MainActor
public func followWakePhrase(_ listener: any TriggerSource, voice: VoiceSession, coordinator: TurnCoordinator) {
    // Any trigger can start a turn; the listener gives the microphone tap back before the turn's transcriber takes it.
    coordinator.willStartTurn = {
        listener.stop()
    }
    Task {
        for await kind in listener.events {
            coordinator.trigger(from: kind)
        }
    }
    Task {
        while true {
            if voice.armedState == .armed, coordinator.state == .idle {
                listener.start()
            } else {
                listener.stop()
            }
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
