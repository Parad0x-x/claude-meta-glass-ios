# 0042. Look for the glasses microphone after every route change, and build the engine again for it

- Date: 2026-12-23
- Status: Accepted
- Changed by [0051](0051-wait-for-the-rest-of-the-question.md): words from before a change of the microphone are kept

## Context

The owner reported that "Hey Aternis" is unreliable with armed mode on, because the app listens through the phone and not through the
glasses. The code explains it. [ADR 0015](0015-prefer-first-hfp-input.md) prefers the Bluetooth HFP microphone, but the app asked for it
only when it activated the session. Armed mode ([ADR 0035](0035-armed-mode-keeps-the-engine-running.md)) activates the session once and
then keeps it for hours. So when the glasses connected after armed mode had started, or went away and came back, the app never asked again
and stayed on the phone when iOS did.

Three more facts matter:

- iOS can list the glasses as a microphone a moment after the activation. A single request at that time finds nothing.
- `setPreferredInput` is a request. iOS moves to the other microphone later, and developers report that a running `AVAudioEngine` can
  keep the old one until it is started again.
- When iOS stopped the engine during a question, nobody told the speech recogniser of the turn. It waited for sound that never came. The wake
  phrase listener already started again after a lost tap.

## Decision

The rule of ADR 0015 stays: the first Bluetooth HFP input, and only when the current input is not HFP already. These rules are new:

1. While armed mode or a turn holds the session, the app asks for the glasses after every route change. On iOS 26 and later it also asks when
   the list of microphones changes (`availableInputsChangeNotification`).
2. A request that iOS still remembers is not made again. Each request can cause a route change, so the app would ask without end.
3. The engine is built again when the ID of the microphone changes. The session stays active.
4. The owner of the input tap hears at once that its tap is gone, also when iOS stopped the engine. The wake phrase listener and the
   recogniser of a turn both start again on the new microphone.
5. The Home screen shows the microphone in use, with its name and type, below the state of "Hey Aternis".

The phone microphone is used only when no Bluetooth HFP microphone exists.

## Consequences

- **VERIFY** on the glasses: "Mic:" on the Home screen names them within a few seconds after they connect, with armed mode on already.
- Words that were said before the microphone changed in the middle of a question are lost. The recogniser starts again, because one request
  cannot be trusted with two audio formats.
- **VERIFY** with the phone locked: the engine starts again after the glasses come back. iOS may refuse a new recording from the background.
  Then armed mode stops after its attempts, and the user opens the app.
- With two HFP devices the choice may still be wrong, as ADR 0015 says. The line on the Home screen shows it.
- The tests cover the rules with fakes. The simulator has no Bluetooth, so they do not prove what iOS does.
- We did not choose these alternatives:
  - Activate the session again after every route change. An activation can itself change the route, and it is refused more often.
  - Compare the format of the microphone and not its ID. Two devices can have the same format.
  - Leave it to iOS. That is what the app did.
