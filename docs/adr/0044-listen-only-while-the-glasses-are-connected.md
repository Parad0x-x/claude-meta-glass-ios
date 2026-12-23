# 0044. Listen for the wake phrase only while the glasses are connected

- Date: 2026-12-23
- Status: Accepted
- Changes [0042](0042-the-engine-follows-the-glasses-microphone.md): armed mode does not use the phone microphone any more

## Context

With armed mode on and the glasses away, the app listened for "Hey Aternis" through the microphone of the iPhone
([ADR 0042](0042-the-engine-follows-the-glasses-microphone.md)). The owner does not want that. The app must listen only while the glasses are
there, and start again by itself when they come back.

The app needs a sign that the glasses are there. These facts matter:

- iOS has no API for the wear sensor of the glasses. A Bluetooth HFP microphone is the sign that iOS gives.
- Meta's documentation for the Wearables Device Access Toolkit says about folding: "Closing the hinges disconnects Bluetooth", and "Opening the
  hinges restores Bluetooth when the glasses are nearby". The
  [lifecycle page](https://wearables.developer.meta.com/docs/develop/dat/lifecycle-events/) does not name HFP, but HFP cannot stay without Bluetooth.
- For glasses that are taken off and not folded, the documentation is not clear. The same page says "The user removes or folds the glasses,
  disconnecting Bluetooth", and another page says that taking them off pauses a session. Nothing says what HFP does.
- Meta's toolkit gives an app the wear state (`donState`) and the hinge state. The app does not use the toolkit yet (Milestone 5).
- `availableInputs` lists the microphones that the category allows. Apple's header does not ask for an active session. Another app for the same glasses
  (`BasedHardware/omi`) reads the list before it activates the session.

## Decision

We will arm only on a Bluetooth HFP microphone.

1. The state `.armed` means that the session is active and the engine runs on an HFP microphone. The wake phrase listener runs only in this state,
   as before, so it never hears the phone.
2. When a route change shows another microphone, the state leaves `.armed` at once. The listener stops before the app asks iOS anything.
3. When iOS neither uses nor lists an HFP microphone, the app stops the engine and deactivates the session. The switch stays on, the state is
   `.stopped(.noGlasses)`, and the Home screen says "Hey Aternis: waiting for glasses".
4. While it waits, the app looks for the glasses after every route change and, on iOS 26 and later, after every change of the list of microphones.
   It looks without activating the session. When they are there, armed mode starts with no tap. Opening the app looks too.
5. When iOS lists the glasses but still uses another microphone, the app tries again as in
   [ADR 0035](0035-armed-mode-keeps-the-engine-running.md): 10 times, every 0.5 seconds. The engine does not start on the other microphone.
   After a refusal, a device that connects (`newDeviceAvailable`) starts new attempts. Other route changes do not, because the attempts of the app
   cause them too, and it would try for ever.
6. The talk button and the App Intent still work with the phone microphone. The user started that question by hand.

## Consequences

- With the glasses away, the orange dot is off, music has its normal quality, and the audio check can be used while armed mode is on.
- **With the phone locked, armed mode probably does not come back by itself.** Without a running engine iOS suspends the app in the background, and a
  suspended app hears no route change. Apple's header also says that a session that mixes may be refused when it starts to record from the
  background (`cannotStartRecording`). The user then opens the app once. Before this decision the engine ran on the phone microphone in that
  time, and that kept the app awake. **VERIFY** with step 13 of the Milestone 4 check.
- **VERIFY** on the glasses, with the app on the screen: folded glasses show "waiting for glasses", and unfolded ones "listening" with no tap.
  This needs iOS to list them, and to send a change, while our session is not active. If it does not, the first thing to try is to
  activate the session for each look.
- **VERIFY** what happens when the glasses are taken off and not folded. If HFP stays, the app goes on listening through them. The wear state
  of Meta's toolkit is then the way to stop, in Milestone 5.
- Any other HFP headset counts as the glasses, as in [ADR 0015](0015-prefer-first-hfp-input.md).
- The tests cover the rules with fakes. The simulator has no Bluetooth, so they do not prove what iOS does.
- We did not choose these alternatives:
  - Keep the session and play silence without a microphone, so that the app stays awake. It drains the battery while nobody wears the glasses, and
    iOS may still refuse the microphone from the background.
  - Keep the engine on the phone microphone and only stop the recogniser. The microphone would stay on, and the owner wants it released.
  - Activate the session for each look. Every activation can change the route, and a route change asks for the next look.
