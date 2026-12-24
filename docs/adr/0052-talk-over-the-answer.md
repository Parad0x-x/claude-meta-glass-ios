# 0052. Words over the answer are the next question, and "sleep" ends the conversation

- Date: 2026-12-24
- Status: Accepted
- Changes [0049](0049-interrupt-the-answer-with-the-wake-phrase.md): any words of the user interrupt an answer, not only the wake phrase
- Changes [0023](0023-start-cue-for-follow-up.md): no start cue after such an interruption, and no follow-up question after a goodbye

## Context

The owner used Fix9 on the glasses and saw his words in the line "Wake heard" and not under "You said": "Anything where I speak while you're
speaking should go into the You section." While the app spoke, only the wake phrase listener had the microphone, and it drops every word that
is not the phrase. He also asked: "Sleep should make it so Aternis is not anticipating more responses until wake words are heard again."

ADR 0049 did not choose this, because the app does not cancel echo and could stop at its own voice. Two things are different now. The owner's
words came through while the app spoke. And the app knows the text of the answer, so it can tell its own words from new ones.

## Decision

1. In armed mode the transcriber of the questions, and not the wake phrase listener, runs while an answer is spoken. `followWakePhrase` turns it
   on and off, so it never uses the microphone of the phone ([ADR 0044](0044-listen-only-while-the-glasses-are-connected.md)).
2. When words of the user stay in the text, the voice stops, the request is cancelled, and the app listens. The same recognition goes on, so nothing
   is lost, and no cue plays into the words. "Um" is not a word. The recognition also goes on when the answer ends by itself or by a press, because the
   user may have started to speak just before. Only when the microphone hears the app does a new one start then.
3. `OverheardSpeech` finds the words of the user. The app learns while it speaks if the microphone hears it:
   - **No:** nothing was heard while an answer was spoken for 2.5 seconds. Every word is from the user, also a word of the
     answer ("the landing page" after "the landing page or the website?"). One word must stay for 0.7 seconds, more words for 0.3 seconds.
   - **Yes:** a part of the text is like the answer, also with some wrong letters. Only what comes after it counts, and it needs three words, one of them
     not in the answer. They must stay for a second.
   - **Not known yet:** the start of the first answer. Words that stand in the answer one after the other do not count. Others must stay for a second.
   - A longer answer in which nothing is heard sets it back to "no". The user may only have repeated a part of an answer.
   - "Stop" and the wake phrase always count. A number is only a number, because "5:30" can come back as "five thirty".
4. "Stop", "wait", "hold on" or only "Hey Aternis" is not sent. The voice stops, and the user has the 6 seconds of every follow-up question.
   A question that comes then is sent without it, so "stop" and later "what time is it" is a question about the time.
   The wake phrase before a question is cut off.
5. The gateway ends a goodbye, such as "you can sleep", with the stop reason `end_conversation`. The app then speaks the reply, plays the end cue and
   ends the turn. In armed mode only the wake phrase, a tap or the button starts the next one. An older gateway never sends it.
6. The switch "Talking stops the answer" in Settings turns rules 1 to 4 off. Then ADR 0049 holds as before.

## Consequences

- "Hey Aternis, what about Paris" over an answer keeps all its words.
- We replayed ten answers in the voice of the PC as a microphone could hear them, with Whisper as the recogniser. Heard clearly, the app never stopped
  itself. Heard faintly with noise, it stopped itself in 2 of 10 first answers and 1 of 10 later ones. Words of a user stopped it in 30 of 32 cases; both
  misses were the same "stop", which the recogniser took back. Waiting only 0.3 to 0.7 seconds in doubt was much worse: 8 of 10 for a faint first answer.
- Other people near the glasses can stop an answer. So can "okay" or "yeah".
- An answer that says the name can now be interrupted with the phrase too, but not with the name alone.
- Over an answer the trained name ([ADR 0045](0045-teach-the-recogniser-the-name.md)) is not used. It is not needed: a name that is written wrong is new too.
- Words over a spoken error sentence count too, and the app listens again.
- The Home screen shows "Heard over the answer". When the words of the app stand there, the glasses do not remove its voice.
- While the app thinks, words are still not heard.
- The tests use fakes and texts. Only the real glasses can show the rest:
  - **VERIFY** if the glasses hear the voice of the app at all, and that no answer stops by itself. If one does: the switch.
  - **VERIFY** that the first words over an answer are complete.
- We did not choose voice processing (`.voiceChat`) to cancel the echo: it failed two of three playback runs on these glasses
  ([ADR 0016](0016-default-audio-mode.md)).
