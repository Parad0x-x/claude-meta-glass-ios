# 0066. Let Aternis speak first, over one quiet connection and in a good moment

- Date: 2026-12-27
- Status: Accepted

## Context

Until now the app spoke only after a question. The gateway often knows something that nobody has asked for yet: a long task has finished, it needs an answer to go on, a meeting starts in 15 minutes. The user should hear that by himself, also with the phone locked.

- The gateway cannot call the phone. A push needs a paid Apple account.
- In armed mode the app runs all the time, also with the phone locked ([ADR 0035](0035-armed-mode-keeps-the-engine-running.md)). So it can hold a connection.
- A voice that nobody expects can startle, talk into a conversation, or come in the same moment as "Hey Aternis".
- URLSession starts the time limit of a request again with every byte that arrives ([Apple](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest)).

## Decision

We will hold one connection to the gateway while the app is armed, hear there only that there is news, wait for a good moment, and then fetch the words and speak them as a normal answer.

**The connection** (`NewsListener`). `GET /v1/events?session_id=...&wearing=...` with the bearer token, a stream of server-sent events. The app holds it while the armed state is `.armed` and the switch "Let Aternis speak first" in Settings is on. The switch is on by default.

| Event | Data | Meaning |
| --- | --- | --- |
| `news` | `{"id":"n12","kind":"result","expires_seconds":1800}` | There is something to say. It holds no words. |
| `gone` | `{"id":"n12"}` | It is not needed any more. |

1. The gateway sends a comment about every 50 seconds. After 120 seconds with nothing the connection is dead.
2. A new connection comes after 2, 5, 15, 30 and then every 60 seconds. The pauses start again after a connection that held for a minute, and when armed mode starts again. When the phone has a network again, the app connects at once.
3. A new `wearing` ([ADR 0063](0063-send-the-voice-of-a-question.md)) gets a new connection, because news is for one person.
4. Status 404 means that the gateway is too old. The app asks again only when armed mode starts again.

**The good moment.** No turn runs, armed mode has the audio, and the glasses microphone has heard no voice for 4 seconds. `QuietTime` counts that from what the wake listener hears already, with the same `VoiceActivity` as a question ([ADR 0051](0051-wait-for-the-rest-of-the-question.md)), and from the words of the recogniser. It keeps two times and no sound. The oldest news goes first, and the next one at least 10 seconds after the last one has ended. News that is too old is dropped.

**The turn.** `POST /v1/turns` with `"news":"n12"`, no `text`, and an empty voice with the current `wearing`.

1. The request goes out while the app is still idle. The turn begins only with the first words of the answer. Until then the wake phrase, the button and the screen work as if nothing happened, and a question cancels the request.
2. When the first words are there, the app looks once more if the moment is good. If not, it hangs up and asks again later.
3. The state goes from idle to speaking, not to thinking. So a press or words can stop the news before its first sound too.
4. The music pauses, then a soft cue plays, then the voice. The cue is the same low note twice, at half the level of the others, and it swells instead of starting hard.
5. After that everything is as after any answer: talking stops it ([ADR 0052](0052-talk-over-the-answer.md)), and the app listens for a reply without the wake phrase, unless the gateway sends `end_conversation`.
6. A stream with no words before `done` means that there is nothing to say any more. Nothing is heard.

**Failures are silent.** Nobody asked, so no error is spoken or shown. News that could not be fetched goes to the end of the list, and the app tries again after 60 seconds. When the stream breaks in the middle, the sentences that are there are spoken to their end, and the turn ends.

**What counts as told.** News is told when its first sound has started. News that was stopped before that waits for the next good moment. The app remembers the ID of what it told until that news would have expired, so the gateway can send everything that is still open on every new connection.

## Consequences

- No polling and no second audio engine: the cost is one open connection, with a few bytes every 50 seconds.
- The connection carries no private words. They come only when they are about to be spoken.
- The gateway must be ready for this:
  - The same ID can be asked for twice, because the app hangs up when somebody begins to talk. So an answer should stay ready until the news expires, also after `done`.
  - An ID must not come back for something else, also not after a restart of the gateway.
  - A `look` ([ADR 0053](0053-the-gateway-decides-when-to-look.md)) or a `measure` ([ADR 0064](0064-measure-the-heart-rate-when-asked.md)) in the stream of news counts as a failure. Nobody has asked for a picture.
- A television or a loud room can hold the news until it is too old. A person who speaks softly at the other end of the room is not heard, and the news comes anyway.
- While the user asks, the wake listener is off, so the 4 seconds start again after that. While it cannot listen at all, for example without the permission for speech recognition, the news waits.
- **VERIFY** on the glasses (steps in `README.md`):
  - The connection stays open with the phone locked, for an hour, and comes back after a change from Wi-Fi to mobile data.
  - The cue is audible over the hands-free profile and does not startle.
  - 4 seconds is right in a real room, with music, and in the street.
  - "Hey Aternis" in the moment of the cue starts a question, and the news comes after it.
  - Battery of the phone after one hour of armed mode, with the switch on and off.
- We did not choose these alternatives:
  - The words in the event itself. That is one request less, but private text would arrive on a phone that perhaps nobody wears, and it could be old when it is spoken.
  - Asking the gateway every minute. It costs more battery and comes later.
  - A local notification with sound. It says nothing in the glasses, and nobody can answer it.
  - The state "thinking" during the request. The wake phrase does not work in it, and the news would block a question for seconds.
