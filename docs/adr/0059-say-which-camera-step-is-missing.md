# 0059. Say which camera step is missing

- Date: 2026-12-25
- Status: Accepted

## Context

The owner said "the camera functionality is still not working". The app had left the camera out of its question, and nothing on the phone or the PC said why. Four things must be right first: the switch, the start of Meta's toolkit, the registration with Meta AI, and the camera permission.

Facts about toolkit 1.2.0:

- When all glasses disconnect, [a permission check says that it is not available](https://wearables.developer.meta.com/docs/develop/dat/permissions-requests/), not that the camera is forbidden. Nothing announces that the next check would work.
- When Developer Mode is off, a registration goes from `registering` back to `available` and the toolkit reports no error, [as Meta confirms](https://github.com/meta/meta-wearables-dat-ios/discussions/128). Since 9 December 2026 Developer Mode needs a [verified account](https://wearables.developer.meta.com/docs/develop/verification/).
- Its errors have a text and a case. Some texts are only "Configuration error", and Swift cannot print the case of an `@objc` enum.

A stand-in for the toolkit on the PC showed faults that kept a correctly set up camera from being ready: one failed check took the permission away until the app came to the front, a failed start of the toolkit was never tried again, the answer of a check was dropped when a later check failed, and "already registered" was shown as an error.

## Decision

We will name the first missing step: `off`, `setup`, `registration` or `permission`. `CameraSetup` in `CMGCore` works it out, so its tests run on the PC. Settings shows the step with the case name and the text of Meta's toolkit, and says what Meta needs before the registration. When the camera is not ready, the question carries the step in `camera_problem` and the reason in `camera_detail` (at most 200 characters), so the gateway can say what to do.

A check that fails says nothing about the permission, so the last answer stays. This extends ADR 0058 from a running recording to every check. While there is no answer yet, the app asks again every 10 seconds. A start of the toolkit that failed is tried again when the app comes to the front or the user presses the button. A registration that ends without a reason is reported in our own words.

## Consequences

- With the glasses away, an allowed camera stays ready. A look then fails with `not_connected`, which is the real reason.
- When the user takes the permission away in Meta AI while the glasses are away, the app notices it at the next check that gets an answer, or at the next look.
- An older gateway ignores the two fields.
- The case names are written by hand in `ToolkitErrors.swift`. Compare them with the toolkit at every update. A new case shows its number.
- Not chosen: a page with the state of all four steps. Only the first missing step can be acted on.
