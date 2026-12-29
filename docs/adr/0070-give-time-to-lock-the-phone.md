# 0070. Give the owner time to lock the phone before "Try it" asks

- Date: 2026-12-28
- Status: Accepted

## Context

"Try it" in Settings, "Is that you?", shows the question "Was that you?" to try it out ([ADR 0068](0068-ask-on-the-watch-if-it-is-the-owner.md)). iOS shows a notification on the watch only while the phone is locked or its screen is off. The question came at the moment of the tap, when the phone is always unlocked. So it came on the phone every time, and the owner could not try the watch.

## Decision

1. "Try it" asks five seconds after the tap. The screen says so, and says to lock the phone now.
2. iOS keeps the time, with a `UNTimeIntervalNotificationTrigger`. A wait inside the app would not end when armed mode is off, because iOS stops the app when the phone is locked.
3. The 20 seconds to answer count from the question, not from the tap. The same holds for the seconds that the screen shows.
4. A question of the gateway comes at once, as before.

## Consequences

- The watch can be tried without the gateway and without armed mode.
- Who wants to try the question on the phone waits five seconds as well.
- **VERIFY** on the phone and the watch (step 2 in `README.md`): the question comes on the wrist when the phone is locked within five seconds.

Not chosen: a switch for the wait. Five seconds hurt nobody.
