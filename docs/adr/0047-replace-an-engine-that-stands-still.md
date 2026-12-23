# 0047. Replace an engine that stands still, so that "Hey Aternis" works after the answer

- Date: 2026-12-23
- Status: Accepted
- Adds to [0046](0046-play-the-voice-of-the-gateway.md), rule 8, and to [0044](0044-listen-only-while-the-glasses-are-connected.md)

## Context

The trained name ([0045](0045-teach-the-recogniser-the-name.md)) and the voice of the gateway ([0046](0046-play-the-voice-of-the-gateway.md)) were
built apart, and both use the one audio engine. Two things were open where they meet:

- An engine can stand still and say that it runs. The answer notices it, because the end of a sound never comes, and the system voice speaks the
  rest. But the engine stayed. Without music it is kept from turn to turn, so the next question and the wake phrase listener would put
  their tap on an engine that delivers no sound, until the next route change.
- The rule that the listener is off during a turn is the only thing that keeps it from hearing the answer. It was in the app target,
  which has no tests.

## Decision

1. When a sound of the answer is stuck, the app throws the engine away before the system voice speaks. `VoiceSession` starts the next one, as after
   a route change.
2. The rule for the listener does not change. It moves from the app to `followWakePhrase` in `CMGCore`, so that tests can run it.

## Consequences

- A sound that only ends more than 3 seconds late costs a new engine too. Nothing else uses the engine at that moment.
- An engine that stands still while no answer plays is still not noticed. Only the answer knows when a sound should have ended.
- "Hey Aternis" does not stop an answer, because the listener is off until the turn has ended. The talk button, the App Intent and the media button
  do. This was so before.
- We did not choose these alternatives:
  - Build a new engine after every turn. iOS may refuse a new recording while the phone is locked
    ([0043](0043-music-pauses-only-for-the-answer.md)).
  - Watch for missing buffers in the listener. It would notice every engine that stands still, but it needs a timer and a limit that nobody has
    measured on the glasses.
