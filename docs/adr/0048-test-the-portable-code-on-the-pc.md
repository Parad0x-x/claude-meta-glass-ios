# 0048. Test the portable code on the PC, and use the Mac only for a final version

- Date: 2026-12-23
- Status: Accepted

## Context

Every change was built and tested on the owner's MacBook Air (16 GB). A test run took about 3 minutes, and the first start of a new simulator overloaded the Mac. The owner's PC is much faster, but Xcode and the frameworks for audio, speech and media buttons exist only on a Mac.

`CMGCore` and the SSE parser import no Apple framework. They hold 330 of the 489 tests.

## Decision

We will write code and run these 330 tests on the PC with `scripts/test-on-linux.sh`, in Ubuntu under WSL, with the same Swift version as the Xcode of the Mac (6.3.2). The Mac gets a change only when a version is ready for the iPhone. It then runs all 489 tests once, on one simulator that is removed afterwards, and builds the IPA.

The script copies the sources to the Linux disk and writes its own `Package.swift` there, so the package of the app does not change. A small `os` module replaces the lock that the tests use.

## Consequences

- A test run after a change takes about 2 seconds, and 10 seconds the first time.
- A mistake in `CMGAudio`, `CMGSpeech`, `CMGTriggers`, the HTTP client, the Keychain store or the app target shows only on the Mac. Keep logic in `CMGCore`, as before, so that this part stays small. A change to those modules is not tested until the Mac ran it: say so.
- When the Mac gets a new Xcode, install the same Swift version on the PC.
- Not chosen: the macOS runners of GitHub Actions. They are free for this public repository, but no job of ours has ever received a runner. If that changes, they can do the part of the Mac. A virtual Mac on the PC: the licence of macOS does not allow it.
