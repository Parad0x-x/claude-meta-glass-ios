# 0071. Measure with a tap on the watch when iOS may not start the watch app

- Date: 2026-12-29
- Status: Accepted
- Changes [0064](0064-measure-the-heart-rate-when-asked.md): a question with the phone app in the background needs a tap on the watch

## Context

ADR 0064 left open if `startWatchApp` works while the phone app is in the background. It does not. HealthKit refuses at once with `com.apple.healthkit` 550, "Cannot start watch app when phone app is in background". It was measured on 2026-12-29 with a paired iPhone and watch simulator (iOS 26.5, watchOS 26.5): refused in the background with a background task, refused in the background while audio plays as in armed mode, allowed with the app on the screen. The owner asks with the phone in a pocket, so this was the usual case, and it ended with "I couldn't reach your watch".

There is no other public way to start the watch app from there. A message of WatchConnectivity does not wake it, and a push needs a paid account.

But a notification of the phone goes to the watch when the phone is locked or its screen is off and the watch is worn and unlocked. Apple [says](https://developer.apple.com/documentation/watchos-apps/adding-actions-to-notifications-on-watchos): "The system always handles foreground actions on the device where the user selected the action." So a button of that notification can open the watch app on the watch, and an app that is on the screen may start a workout session.

## Decision

1. **The watch app measures whenever it comes on the screen**, however it was opened. The rules of ADR 0064 stay: first a reading of the last 15 seconds from its own store, else a session that stops after 60 seconds.
2. **When iOS refuses the start and the phone app is in the background, the phone shows a notification** with the button "Measure", and goes on waiting for a reading. It takes the notification away when the wait ends.
3. **A tap on the phone counts too.** It brings the phone app to the screen, and then the phone starts the watch app as before.
4. **The question says that a tap will be needed**: `"tap": true` in `watch`. So the gateway can say it at once and give more time.
5. When nobody taps, or iOS shows no notification, the error is `no_tap`.

## Consequences

- With the phone in a pocket a measurement needs one tap. It is not hands-free, but it works.
- Opening the watch app by hand measures too. The phone holds that reading for a minute, so a question right after it is answered at once.
- The app needs the permission for notifications. The owner gave it for ADR 0068.
- With the watch app already on the screen watchOS shows no notification. So the watch app measures by itself when that notification arrives, without a tap, and shows every other one (added on 2026-12-29).
- The watch app tells the phone when it starts to measure (`measuring`). So a tap without a reading ends in `timeout`, and `no_tap` means that nobody tapped (added on 2026-12-29).
- Both apps must be new: an older watch app opens after the tap and does not measure.
- A look at the watch app starts a session of a minute, and it ends a workout that another app records, unless that one gave a reading in the last 15 seconds.
- **VERIFY** on the phone and the watch (steps in `README.md`): that the button opens the watch app, and how many seconds pass from the tap to the answer.
- The rules are tested in `CMGCore` with a fake watch. The notification and the watch app need Xcode and have no tests.

Not chosen:

- **Asking iOS several times.** The refusal does not pass while the app stays in the background.
- **A session that runs as long as the glasses are armed.** No tap, but it costs the battery of the watch and ends other workouts.
- **The last value from Health.** The phone cannot read it while it is locked, and it can be many minutes old.
