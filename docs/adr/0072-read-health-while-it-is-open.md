# 0072. Read Health while it is open, and keep the last values for a locked phone

- Date: 2026-12-30
- Status: Accepted
- Changes [0064](0064-measure-the-heart-rate-when-asked.md): the phone now reads from Health too, and the app saves what it read

## Context

The owner asks "how many steps today", "how did I sleep" or "did I close my rings" through the glasses, mostly with the phone locked in a pocket. The gateway has none of these values. Health on the phone has them.

What Apple's documents say, read on 2026-12-30:

- Health is encrypted while the phone is locked ([Protecting user privacy](https://developer.apple.com/documentation/healthkit/protecting-user-privacy)). The security guide [says](https://support.apple.com/guide/security/sec88be9900f/web) that access ends 10 minutes after the device locks and comes back when it is unlocked. A query in between ends with `errorDatabaseInaccessible`.
- An app cannot find out that reading was refused. A refusal looks like "no data". The owner can also allow only the newest part of the data, and that looks the same.
- [Background delivery](https://developer.apple.com/documentation/healthkit/hkhealthstore/enablebackgrounddelivery(for:frequency:withcompletion:)) needs an entitlement of its own since iOS 15. Apple's [table for free accounts](https://developer.apple.com/help/account/reference/supported-capabilities-ios) ticks HealthKit and has no line for this one.
- The resting heart rate of a day comes some hours after waking and can change until the evening.

## Decision

We will copy the measurement of ADR 0064. A question carries `health`: `ready`, or the `problem` `permission`. The gateway may answer with the event `measure` with the `kind` `health` and the stop reason `measure`. The app then sends the same text once more with the values. That second request offers nothing to read again, so there is never a third.

1. **The app reads whenever Health is open and the app runs**: at its start, when it comes to the screen, when armed mode starts without the screen, when the phone is unlocked, and just before iOS closes its files. In armed mode the app runs in the background too, so an unlock for any reason brings new values.
2. **It keeps the last values in one file**, with the time of the reading. The file is in Caches, so no backup has it. Its protection is "until first user authentication", because the app must read it while the phone is locked.
3. **A question always tries Health first.** When it is closed or slow, the kept values go out with their age in seconds, and the gateway says how old they are. Without any values the `error` is `locked`, `permission`, `timeout` or `failed`.
4. **One reading brings everything**: 14 days of steps, distance, active calories, exercise minutes, sleep, rings, heart rate and resting heart rate, the last weight and the 20 newest workouts. The gateway picks what was asked for. 14 days are enough for "last week" on a Sunday.
5. **The night belongs to the day on which it ended.** Sleep that began after noon and ended on the same day is a nap and does not count. Two sources for the same minute count once.
6. **The battery goes along with every question**, because it needs no permission and works while the phone is locked.
7. The owner allows Health in Settings, "Health", "Read Health now". The same button then lists what was found and what was not. Only the owner can tell a missing permission from a missing value.

The app asks only to read. The entitlement `com.apple.developer.healthkit` is there since ADR 0064, and there is no new one.

## Consequences

- A question from a locked phone gets an answer, and an old value is never told as a new one.
- When iOS has stopped the app, or armed mode is off, nobody notices the unlock. Then the values are as old as the last time that the app ran.
- **Two weeks of Health values lie in a file of the app.** While the phone is locked after its first unlock, the file is protected less than Health itself. Removing the app removes it.
- The values go to the gateway only after a question that needs them. A gateway that does not know `health` never asks for them, and gets only `ready` and the battery with each question. An app from before this change never sends `health`, so the gateway can say that the app is too old.
- A value that Health could not read for another reason leaves the others alone. `trouble` then says why, so that the gateway does not tell a failure as "nothing".
- Distance is walking and running together, as Health counts it.
- The cache includes the phone's time zone. A change of zone, a date in the future or a reading two weeks old requires a fresh read. A timed-out read cannot replace a newer one.
- Noon follows the local clock even on a day when the clocks change. If sources disagree about deep and REM sleep, the disputed minutes count only toward total sleep.
- The second request carries the original battery fields for a question about both Health and the battery. It still omits `ready`.
- **VERIFY** on the phone (steps in `README.md`, "Check the questions about Health"):
  - Xcode signs the app as before, and the sheet of Health shows ten kinds of data.
  - The first question after an unlock with the app in the background gets values of that moment.
  - How long after locking a question still gets new values.
  - Steps and sleep are the same as in the Health app.
- The rules (days, nights, keeping, age, the second request) are tested in `CMGCore` with a fake Health. `PhoneHealthSource` and the section in Settings need Xcode and have no tests. On the PC they were only compared with Apple's documents and compiled against stand-ins for HealthKit.

Not chosen:

- **Background delivery.** If the free account may not have the entitlement, Xcode cannot sign the whole app. And a wake-up while the phone is locked could read nothing.
- **Sending the values to the gateway all the time.** The gateway would then answer without the second request, but Health would leave the phone without a question.
- **Protection "complete" for the file.** The file would be closed exactly when it is needed.
- **Only one kind of value for each question.** It saves some kilobytes, and needs a list of questions in the app and a longer contract.
