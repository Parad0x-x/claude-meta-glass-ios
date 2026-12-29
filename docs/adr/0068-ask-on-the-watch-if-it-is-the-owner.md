# 0068. Ask on the watch or the phone if it is the owner who speaks

- Date: 2026-12-28
- Status: Accepted

## Context

The gateway compares the voice of a question with the owner's (ADR 0063). The microphone of the glasses changes a voice, so for a short question it is often not sure. Then it asks for the code word, which everybody near can hear.

A silent check, "is the watch worn and near", was tried in a simulation with 40 recorded speakers first. It knew the owner sooner, but let more strangers in, because the watch says only that the owner is near the glasses, not that the owner wears them.

What Apple's documents say, read on 2026-12-28:

- A [local notification](https://developer.apple.com/documentation/watchos-apps/taking-advantage-of-notification-forwarding) of the phone app appears on the phone when that is unlocked and its screen is on, else on the watch when it is worn and unlocked, else on the phone.
- An action with [`authenticationRequired`](https://developer.apple.com/documentation/usernotifications/unnotificationactionoptions/authenticationrequired) works only on an unlocked device.

## Decision

We will copy the measurement (ADR 0064). A question carries `"confirm": true` when the owner has allowed notifications. The gateway may answer with the event `confirm` (`id`, `seconds` from 1 to 60) and the stop reason `confirm`. The app shows "Was that you?" with Yes and No as soon as the event arrives, and sends the same text once more with `{"id", "answer": "yes"|"no"|"timeout"}`.

1. **Yes needs an unlocked device.** No does not.
2. **That second request offers the camera and the watch again**, but no second tap. So one question makes three requests at most: tap, then a look or a measurement, then the answer.
3. **It sends the wearing without the sound.** The gateway has judged the sound, and must know that the same glasses are still on.
4. A press, a call or folded glasses end the wait and take the notification away.
5. The gateway decides when to ask: once for each wearing, only for something personal, and never for a voice that is clearly another one.

## Consequences

- Nobody near hears a secret, and the yes also teaches the gateway how the owner sounds in the glasses.
- The owner must look at the wrist. A thoughtless yes lets a stranger in until the glasses come off.
- Focus modes and the iOS setting "Mirror iPhone alerts" can hide the notification. Then the wait ends after its time, and the gateway asks for the code word.

**VERIFY** on the phone and the watch (steps in `README.md`): how long the notification takes, whether the tap reaches the app while the phone is locked, and whether its sound disturbs the glasses. `OwnerNotification` and `OwnerSection` need Xcode and have no tests. The rules above are tested in `CMGCore`.

Not chosen:

- **A question of the watch app.** The phone cannot bring the watch app to the front with a question, only with a workout.
- **A time-sensitive notification**, which passes Focus modes. It needs one more capability, and nobody knows yet if the plain one is not enough.
