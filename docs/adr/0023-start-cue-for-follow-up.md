# 0023. Play the start cue before a follow-up question

- Date: 2026-12-04
- Status: Accepted
- Changed by [0051](0051-wait-for-the-rest-of-the-question.md): the silence wait is 2.2 s, or longer, and the longest question is 120 s

## Context

The "Turn state machine" table in `docs/PLAN.md` has two rows that go from speaking back to listening:

- "Last sentence spoken and stream finished": listen for a follow-up question, with the 6 s limit.
- "Trigger" (barge-in): stop the voice at once and cancel the stream.

The table names the start sound only for the first question ("idle + trigger"). It does not say if a sound tells the
user that the app listens again. The user wears the glasses and may not look at the phone, so a silent change to
listening is easy to miss. Milestone 3 is done when "a follow-up question works without pressing again".

## Decision

We will play the start cue every time listening starts: for the first question, after an answer has been spoken and its
stream has finished, and after barge-in. Then the app listens with the usual limits: 1.2 s of silence makes the text
final, 30 s is the longest question, and no speech for 6 s plays the end cue and ends the turn (ADR 0020).
The audio session stays active between the questions of one turn.

A follow-up question starts like the first one: the transcript and the answer on the screen are cleared, and the times
start again. Every time is measured from the start of the follow-up listening, not from the button press.

## Consequences

- The user hears when to speak again, after an answer and after barge-in. The cue is the same sound as for the first
  question, so there is nothing new to learn.
- The cue adds about 0.16 s (the length of the start tone) before the follow-up listening starts.
- The transcriber starts after the cue has played, so the microphone does not hear the cue.
- The text of an answer and its times leave the screen when the follow-up listening starts. If the user says nothing,
  the screen then shows an empty turn.
- The session stays active for up to 6 s after each answer, so music stays in the lower Bluetooth HFP quality for that time.
- We did not choose these alternatives:
  - No cue before a follow-up question. The user cannot tell if the app still listens.
  - A different cue for a follow-up question. One more sound to learn. Milestone 7 can change it after use on the glasses.
