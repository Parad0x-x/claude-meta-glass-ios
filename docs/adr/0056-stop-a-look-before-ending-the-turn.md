# 0056. Stop a look before ending the turn

- Date: 2026-12-24
- Status: Accepted

## Context

The notice, the recording and the answer in [ADR 0053](0053-the-gateway-decides-when-to-look.md) belong to one question. The glasses cannot play the answer until their camera is off. A press, a phone call or folding the glasses must stop recording.

## Decision

We will keep one answer task and pause other audio once. The gateway must have been offered the camera and finish with one `look` and a matching stop reason. Words or a press over the notice start another question. After the speaker finishes, both listeners stop and the audio session stays active. The camera must still be ready.

A press during capture ends the turn and discards the result. A recording gets its requested time plus 15 seconds on the turn clock. On timeout the app cancels the recording and reports `timeout`. The coordinator waits for the camera to stop in every case. Only then can the next request start or the turn end.

## Consequences

The Home screen offers Stop recording. Its times measure the first text and sound the user got, including the notice. The second answer replaces the notice so echo detection uses only the words now playing. A separate turn would reset the times and interrupt the audio session. A detached timeout could leave the camera running. The real camera must cooperate with cancellation.
