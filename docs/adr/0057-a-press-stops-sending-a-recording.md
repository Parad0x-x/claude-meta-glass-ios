# 0057. A press stops sending a recording

- Date: 2026-12-24
- Status: Accepted

## Context

A press while the app thinks does nothing ([ADR 0032](0032-turn-state-table-gaps.md)). That was fine when the wait was 20 seconds at most. A request with a recording may now take 180 seconds ([ADR 0055](0055-allow-time-for-a-recording-to-upload.md)). On a slow link the user would wait in silence, with the music paused, and nothing on the phone could end it.

## Decision

We will let a press end the turn from the moment the recording is sent until its answer is spoken. The button on the Home screen then says "Stop sending". In every other wait a press still does nothing. A wake phrase that arrives during the recording does nothing: its listener is off then, so the phrase came just before the notice ended.

## Consequences

The user can always end a turn that uses the camera. The gateway may still receive the recording and answer it, and the app drops that answer. The wake phrase cannot end the wait, because its listener does not run while the app thinks.
