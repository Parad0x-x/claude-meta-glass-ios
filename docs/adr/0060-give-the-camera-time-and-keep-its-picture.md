# 0060. Give the camera time, and keep its picture

- Date: 2026-12-25
- Status: Accepted

## Context

A look had its length plus 15 seconds ([ADR 0056](0056-stop-a-look-before-ending-the-turn.md)), and switching the camera off counted too. A picture was thrown away when the time ended, or when the glasses had not confirmed the stop after 5 seconds ([ADR 0058](0058-keep-stopping-a-camera-that-does-not-confirm.md)). The user then heard that the camera took too long, although the picture was there.

Developers report a first picture after 2 to 4 seconds, but also after 12 and 16 ([issue 354](https://github.com/meta/meta-wearables-dat-ios/issues/354), [issue 356](https://github.com/meta/meta-wearables-dat-ios/issues/356)). A link that does not come up ends after about 30 seconds with `deviceNotConnected`. The glasses play no sound of the app while the camera runs ([issue 358](https://github.com/meta/meta-wearables-dat-ios/issues/358)).

## Decision

We will give a look its length plus 30 seconds, also the test picture in Settings. The limit ends only the recording: a recording that is complete counts, however long the stop takes.

`record` still waits up to 5 seconds for the stop. After that it returns the recording, and the app sends it at once. The answer waits in its stream until the camera is off, 10 seconds at most, because before that the user would not hear it. The app keeps asking the camera to stop, and no other look starts before it confirms (ADR 0058).

## Consequences

- This replaces the 15 seconds in ADR 0056, and in ADR 0058 the `timeout` for a good recording without a confirmation.
- A camera that never sends a picture can keep the user waiting for half a minute. A press ends it.
- When the glasses never confirm the stop, the answer is spoken after the 10 seconds anyway. The user may not hear it, but the phone shows it, and Settings asks to look at the camera light.
- The gateway must accept a recording that took as long as this limit: 31 seconds for a photo, 40 for a clip.
- Not chosen: sending the picture without any wait for the stop. It would save a moment in every look, but the usual stop is short.
