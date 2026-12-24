# 0030. The times on the Home screen

- Date: 2026-12-05
- Status: Accepted
- Changed by [0051](0051-wait-for-the-rest-of-the-question.md): the silence wait is 2.2 s, or longer. The row and its target of 1.8 s stay: they never counted the wait

## Context

The "Turn state machine" section in `docs/PLAN.md` says that the coordinator records four times for every turn: trigger,
end of speech, first text from the gateway, and first sound, and that the Home screen shows them. The plan's "Delay targets"
table has four steps: detecting the end of speech (1.2 s, the silence timer), request to first text (under 1.0 s), first text
to first sound (under 0.8 s), and a total from end of speech to first sound of under 3 s. Milestone 3 is done when that total
has been measured.

Three questions were open:

- A turn can hold several questions, because a follow-up question needs no press ([ADR 0023](0023-start-cue-for-follow-up.md)).
  Which times does the screen show?
- What does the screen show after an answer that failed?
- Where is the end of speech stamped, and so which target fits the row "End of speech → first sound"?

The first version of the screen said "target under 3 s" under that row, and [ADR 0020](0020-timers-in-the-coordinator.md)
said that the row counts the time the user really waits. Both were wrong: the stamp comes after the silence wait.

## Decision

We will show these times:

1. The coordinator records `TurnTimings` for each question. Every value counts from the start of that question's listening:
   the press of Talk for the first question, and the end of the last answer for a follow-up question. So the "Speech" row
   includes the start cue, and for the first question also the start of the audio session.
2. The Home screen shows `lastAnswerTimings`: the times of the last spoken answer. They are set when an answer that was being
   spoken ends: spoken to the end, stopped by barge-in (the user interrupts the answer), or stopped by an interruption or a
   lost route while speaking. An answer that failed, or that ended before its first sentence, leaves them unchanged. They stay
   while a follow-up question records new times.
3. The end of speech is stamped when the question becomes final. After silence, that is when the 1.2 s silence wait ends.
   The longest-sentence limit and a final text from the recogniser stamp it at once.
4. So the row "End of speech → first sound" leaves the 1.2 s silence wait out. The plan's total of 3 s counts it, because
   detecting the end of speech is one of its steps. The screen says "target under 1.8 s" under the row: the plan's 3 s
   total minus the 1.2 s silence wait.
5. The row "End of speech → first text" includes the confirm cue, because the cue plays before the question is sent.
   The cue is 60 ms of sound. The plan's step "from request to first text" does not include it.

## Consequences

- The last row can be checked against the plan with no sums: under 1.8 s on the screen means under 3 s in total.
- The wait that the user feels is about 1.2 s longer than the last row. The README hardware check says so.
- The numbers of the last good answer stay on the screen after a failure, so the tester can still write them down.
  The times of a failed answer are not shown. The red failure sentence shows instead.
- The first question's "Speech" row also counts the permission checks and the start of the audio session. It is not
  the length of the question alone.
- We did not choose these alternatives:
  - Stamp the end of speech at the last change of the text, 1.2 s earlier, and keep the 3 s target. The recogniser reports
    the last words some time after they were said, so that stamp is not the real end of speech either. Keeping the stamp
    and naming the right target changes less.
  - Show the times of the current question. A follow-up question starts right after the answer and clears them, so the
    user would never see the times of the answer they just heard.
  - Show the times of a failed answer too. Its first sound is the error sentence, not the answer, so the numbers would mix
    two different things.
