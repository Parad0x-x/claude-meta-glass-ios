# 0073. A night keeps the clock of the place where it was slept

- Date: 2026-12-30
- Status: Accepted
- Changes [0072](0072-read-health-while-it-is-open.md): what counts as a night, and which workouts count

## Context

ADR 0072 tells a night from a nap by the clock of the phone. A test on the Mac showed two faults. After a flight from Austin to Tokyo the nights of Austin began at 14:30 and ended at 22:30, so all of them became naps, and an evening nap became a night. And after sleep from 21:00 to 23:00 and 70 minutes awake, the first two hours were lost.

The same test found workouts of kind "other" that nobody had done. They came from our own watch app: a heart rate measurement that is broken off can leave its workout behind.

## Decision

1. **Day and time of a night follow the time zone that Health keeps with the sample** (`HKMetadataKeyTimeZone`). Without one they follow the phone.
2. **Sleep of more than 4 hours is a night at any time of the day.** It helps for apps that write no time zone.
3. **Awake for up to 90 minutes stays the same night.** It was 60.
4. **Workouts of our own app do not count.**

## Consequences

- "How did I sleep" gives the times that the owner saw on the clock that night, also after a flight.
- A nap that ends less than 90 minutes before the night counts as a part of it.
- The rules for nights are tested in `CMGCore`. The time zone of a sample and the source of a workout need Xcode.
- **VERIFY** in the simulator: the watch app's own workouts are gone from the list, and those of other apps stay.
