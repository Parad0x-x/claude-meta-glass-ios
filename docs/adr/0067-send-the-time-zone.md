# 0067. Send the phone's time zone with each request

- Date: 2026-12-28
- Status: Accepted

## Context

The gateway keeps reminders and tells the time. It went by the clock of the PC it runs on. That PC stays on Central time, and the owner is often in another time zone, so "wake me at seven" was an hour off.

The position (ADR 0062) does not help: it is optional, and it can be missing while the phone is locked.

## Decision

Each request to `/v1/turns` has `time_zone`, the identifier of the phone's time zone, for example `America/New_York`. The app reads it for each request, so a journey needs no setting. It needs no permission and is always sent.

## Consequences

- The gateway goes by the last time zone it was sent. After a journey the first question or the first news brings the new one.
- A gateway that does not know the field ignores it.
- The time zone tells roughly where the phone is, also when the owner has not allowed the position. It goes only to the gateway of the owner.
- **VERIFY** on the phone: the time is right after a change of the time zone while the app stays open.
