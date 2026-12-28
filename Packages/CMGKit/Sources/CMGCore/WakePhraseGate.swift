import Observation

/// Lets the wake phrase listener run while armed mode has the audio and either no turn runs or the answer is spoken, for as
/// long as the app runs, and sends what it hears to the coordinator. `.armed` means the glasses microphone, never the one of
/// the phone (ADR 0044).
///
/// During the answer the coordinator listens itself, because any words of the user interrupt it (ADR 0052). When
/// `interruptsByTalking` is false, only the phrase does. The listener can hear the answer too, so the coordinator may ignore the
/// phrase (ADR 0049).
@MainActor
public func followWakePhrase(
    _ listener: any TriggerSource,
    voice: VoiceSession,
    coordinator: TurnCoordinator,
    interruptsByTalking: @escaping @MainActor () -> Bool
) {
    // Any trigger can start a question; the listener gives the microphone tap back before the transcriber takes it.
    coordinator.willStartQuestion = {
        listener.stop()
    }
    coordinator.willStartCapture = { listener.stop() }
    func followState() {
        let isArmed = voice.armedState == .armed
        let needsPhrase = coordinator.state == .idle || (coordinator.state == .speaking && !interruptsByTalking())
        // Both use the one microphone tap, so the one that stops goes first.
        if isArmed, needsPhrase {
            coordinator.listenOverAnswer(false)
            listener.start()
        } else {
            listener.stop()
            coordinator.listenOverAnswer(isArmed && coordinator.state == .speaking)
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
            await waitForChange {
                _ = voice.armedState
                _ = coordinator.state
            }
        }
    }
}

/// Returns when one of the values that `read` reads has changed.
@MainActor
func waitForChange(of read: () -> Void) async {
    await withCheckedContinuation { (changed: CheckedContinuation<Void, Never>) in
        withObservationTracking {
            read()
        } onChange: {
            changed.resume()
        }
    }
    // onChange runs before the new value is stored; read it after the setter has finished.
    await Task.yield()
}
