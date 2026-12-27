# 0062. Send the phone's position with a question, and never wait for it in the background

- Date: 2026-12-26
- Status: Accepted

## Context

"What's the weather" was answered for the owner's home, wherever they were. The phone knows its position.

The glasses are mostly used with the phone locked. Apple's documents do not say if [`requestLocation()`](https://developer.apple.com/documentation/corelocation/cllocationmanager/requestlocation()) answers an app that runs in the background with "when in use" and without the background mode `location`. If it does not, a question that waits for a position is late each time.

## Decision

1. The app asks for "when in use" and sends the position with each question as `location` in `/v1/turns`: latitude, longitude, accuracy and age. The gateway uses it for the weather and keeps it in memory only.
2. A position from the last 30 minutes is sent at once. When it is older than a minute, the app also asks for a new one, for the next question.
3. Without such a position, a question waits at most 2 seconds, and only while the app is on the screen. In the background it goes without a position.

## Consequences

- A question from a locked phone is never held up. Its position can be up to 30 minutes old, or missing; the gateway then answers for home.
- Opening the app once and asking something gives a position for the next half hour.
- **VERIFY** on the phone: does a new position arrive while the phone is locked?
- The tests cover what is sent. The provider has no tests, because Linux cannot build Core Location.
- We did not choose the background mode `location` with "always": it costs battery and shows the blue location sign, for a weather answer.
