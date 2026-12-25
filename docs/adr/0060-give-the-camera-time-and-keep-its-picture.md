# 0060. Give the camera time, and keep its picture

- Date: 2026-12-25
- Status: Accepted

## Context

A look had its length plus 15 seconds ([ADR 0056](0056-stop-a-look-before-ending-the-turn.md)), and switching the camera off counted too. A picture was thrown away when the time ended, or when the glasses had not confirmed the stop after 5 seconds ([ADR 0058](0058-keep-stopping-a-camera-that-does-not-confirm.md)). The user then heard that the camera took too long, although the picture was there.

Developers report a first picture after 2 to 4 seconds, but also after 12 and 16 ([issue 354](https://github.com/meta/meta-wearables-dat-ios/issues/354), [issue 356](https://github.com/meta/meta-wearables-dat-ios/issues/356)). A link that does not come up ends after about 30 seconds with `deviceNotConnected`. The glasses play no sound of the app while the camera runs ([issue 358](https://github.com/meta/meta-wearables-dat-ios/issues/358)).

Some events ended a look although Meta's toolkit goes on, or before it said why:

- `dwaOutOfStuRange` is a warning. The app "should otherwise continue normally". `StreamError.internalError` says that "the stream can continue regardless", and [Meta says](https://github.com/meta/meta-wearables-dat-ios/issues/214) that the state is the truth.
- A pause, such as after a tap on the glasses: Meta says to wait.
- The device selector can name no device for a moment. Meta's sample only shows that.
- `stopping`, and `unexpectedError` with "Session ended by device". [Meta explains](https://github.com/meta/meta-wearables-dat-ios/issues/180) that the error with the cause can come after them, and even after `stopped`.

The gateway heard only `failed` when the glasses needed an update, and never the words of the toolkit. An old app on the glasses gives `datAppOnTheGlassesUpdateRequired` once, at a recording. Old firmware gives no error: the toolkit only finds no device, and `compatibility()` of the device says why.

While nobody could check the permission yet, the app asked again every 10 seconds ([ADR 0059](0059-say-which-camera-step-is-missing.md)). Glasses in their case answer nothing, so that could go on all day.

## Decision

We will give a look its length plus 30 seconds, also the test picture in Settings. The limit ends only the recording: a recording that is complete counts, however long the stop takes.

`record` still waits up to 5 seconds for the stop. After that it returns the recording, and the app sends it at once. The answer waits in its stream until the camera is off, 10 seconds at most, because before that the user would not hear it. The app keeps asking the camera to stop, and no other look starts before it confirms (ADR 0058).

Only the end of the session or the stream, or an error with a cause, ends a look early. After an end without a cause the app waits half a second for one. Everything else waits until the time limit.

Both updates fail a look with the new `update_needed`, and Settings shows a button that opens the page of the missing update in Meta AI. A failed look carries the words of the toolkit in `detail` of `media`, at most 200 characters.

The app repeats a permission check that got no answer after 10 seconds, and doubles the pause each time up to 5 minutes. A change of the device or the registration, and opening the app, start at once and with 10 seconds again. It stops with an answer, with the switch off and without a registration, and it waits while a look runs.

## Consequences

- This replaces the 15 seconds in ADR 0056, and in ADR 0058 the `timeout` for a good recording without a confirmation. It also replaces the 10 seconds between two checks in ADR 0059.
- A camera that never sends a picture can keep the user waiting for half a minute. A press ends it.
- When the glasses never confirm the stop, the answer is spoken after the 10 seconds anyway. The user may not hear it, but the phone shows it, and Settings asks to look at the camera light.
- The wait belongs to the answer of the look. When the user ends the turn while the camera still stops and asks something else at once, the glasses can stay silent for that answer. The phone shows it.
- Glasses that go away without a word from the session end a look only at the time limit. A route that goes away with them still ends the turn at once ([ADR 0043](0043-music-pauses-only-for-the-answer.md)).
- The gateway must accept a recording that took as long as this limit: 31 seconds for a photo, 40 for a clip.
- The gateway must know `detail` before this version of the app is installed: it refuses fields that it does not know.
- `insufficientSDKVersion` stays `failed`. It means that this app is too old, not the glasses.
- Meta AI can open a page without an update button ([issue 415](https://github.com/meta/meta-wearables-dat-ios/issues/415)). The app cannot see that.
- Not chosen: sending the picture without any wait for the stop. It would save a moment in every look, but the usual stop is short.
