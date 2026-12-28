# 0063. Send the voice of a question, and a name for each wearing of the glasses

- Date: 2026-12-27
- Status: Accepted

## Context

The gateway must know who speaks: the owner, or a guest who wears the glasses or stands near them. It decides that on the PC, from the sound of the voice. Until now the app sent only text.

`SystemTranscriber` already looks for a voice in the sound of the microphone ([ADR 0051](0051-wait-for-the-rest-of-the-question.md)). It says yes only after 0.2 seconds of it. The sound comes with 8, 16, 24, 44.1 or 48 kHz, and the microphone can change during a question ([ADR 0042](0042-the-engine-follows-the-glasses-microphone.md)). Over an answer the microphone can hear the app too ([ADR 0052](0052-talk-over-the-answer.md)).

## Decision

We will send up to 4 seconds of the voice with each spoken question, as `voice` in `/v1/turns`:

```json
{"format": "pcm_s16le_16000", "data": "<base64>", "wearing": "<string>", "over_answer": true}
```

1. `data` has only the parts of this question in which a voice is heard, from its beginning, each with the 0.3 seconds before it. It is empty when there was no voice. Mono, 16 bits, 16 kHz.
2. `VoiceRecording` keeps the samples as they come. All its memory is there before the first one, so the audio thread asks for none. The change to 16 kHz comes after the question has ended, with a windowed sinc filter in `CMGCore`. It removes what is above 8 kHz: that would come back as another sound and change the voice.
3. `over_answer` is there only when the first words came while the app spoke. Until then only the last 2 seconds with a voice are kept, because the ones before are more likely the app than the user. A question that begins after the answer, or after "stop", starts with an empty recording and has no `over_answer`.
4. `wearing` is a random value. It is new for each launch, and each time the glasses go or come:
   - They are gone when iOS says that the device in use went away and the new route is not the glasses, or when it does not list them any more. A question to the phone in between has its own value.
   - After any other change of the route, for example when AirPods connect or another app takes the audio, the glasses are only not in use. The value stays.
   - The first kind of change also stops the running question ([ADR 0043](0043-music-pauses-only-for-the-answer.md)). So the value never changes in the middle of a question on the glasses.
5. The second request of a look has no `voice`: the gateway has it from the first one.
6. The voice is only in memory. It leaves the phone only in this request, and it goes with it. It is never in a file or a log. An older gateway ignores the field.

## Consequences

- The gateway can tell the owner from a guest, and knows when somebody else may have put on the glasses.
- A request is up to 175 KB larger. On a slow connection it takes longer to arrive: about 1.4 seconds at 1 Mbit/s, 0.14 seconds at 10 Mbit/s. Nobody has measured it with the phone.
- The change to 16 kHz takes at most 3 ms on the PC, and 0.1 ms for the 16 kHz of the glasses. A buffer costs the audio thread less than 0.01 ms.
- Words that begin in the last half second of an answer, before the recogniser has written any, lose their beginning in `data`. The text keeps them.
- Without armed mode iOS can suspend the app between two questions. Glasses that were folded and unfolded in that time keep their value. The same can happen during a phone call.
- When the connection to the glasses breaks for a moment, the value is new too. The gateway then only has to listen again.
- Glasses that are taken off and not folded keep their value for as long as they stay connected. [ADR 0065](0065-notice-glasses-that-are-taken-off.md) changes this.
- **VERIFY** on the glasses:
  - that `data` has the voice of the user and little else, also after a short "yes",
  - that `data` over an answer has the user and not only the app,
  - that folding and unfolding gives a new `wearing`, and a call or AirPods do not.
- We did not choose these alternatives:
  - `AVAudioConverter` for 16 kHz. It cannot run in the tests on the PC ([ADR 0048](0048-test-the-portable-code-on-the-pc.md)).
  - The whole question instead of 4 seconds. It makes the request larger, and the gateway needs only a few seconds.
  - The wear state of Meta's toolkit (`Device.donState`) for `wearing`. It would also see glasses that are taken off and not folded. It needs the app to be registered with Meta, and Meta does not say if it comes while the phone is locked.
