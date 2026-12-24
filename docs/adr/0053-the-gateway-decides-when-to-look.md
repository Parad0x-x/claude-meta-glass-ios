# 0053. The gateway decides when to look

- Date: 2026-12-24
- Status: Accepted

## Context

The owner wants to ask "what's that?" about something in front of the glasses, and to record a short clip by voice. Milestones 5 and 6 of `docs/PLAN.md` planned a phrase rule in the app, then a tool call with its own endpoint, a photo from `capturePhoto`, and a new state for a paused turn.

Facts found on 2026-12-24 (toolkit 1.2.0):

- The photo call of a stream can fail while the glasses microphone is in use; the video frames keep coming (toolkit issue 260).
- With the codec `.hvc1` the stream goes on while the phone is locked, with `.raw` it pauses (issue 55). `.hvc1` gives compressed pictures.
- The glasses play no sound of an app while its camera runs (issue 358).

## Decision

We will let the gateway decide. The app says `"camera": true` in `POST /v1/turns` when it could look. When the question needs it, the gateway sends the event `look` with `kind` (`photo` or `clip`) and `milliseconds`, and then `done` with the stop reason `look`. The app speaks what came before, records H.265 for that time, switches the camera off, and sends the same question again with `media`: the recording in base64, or the reason why there is none. It looks at most once for each question.

A photo is a short recording too. The gateway decodes it and picks the sharpest picture. So there is one path in the app for a photo, a clip and a locked phone, and `capturePhoto` is not used.

This supersedes decision D8 of the plan (first a phrase rule in the app, then a tool), the `tool-results` endpoint and the paused turn.

## Consequences

- Which words need a look can change on the PC, with no new version of the app.
- Without the new fields nothing changes. An older app never gets a `look` event, and it ignores events it does not know.
- The question travels twice. It is short.
- The user hears nothing while the camera runs, also no cue at the end of a clip. The answer tells that it is done.
- The gateway needs an H.265 decoder. `HEVCStream` replaces the lengths with Annex B start codes and puts the VPS, SPS and PPS before each key frame. The recording starts at the first such frame.
- Not chosen: a phrase rule in the app (every new phrase needs a new install), JPEG made in the app (a second path, and the app would need a video decoder), Wi-Fi for the camera (it takes the phone off its network and needs a paid Apple account).
