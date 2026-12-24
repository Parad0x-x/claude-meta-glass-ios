#!/usr/bin/env bash
# Runs the CMGKit tests that need no Apple framework, on Linux: all of CMGCore and the SSE parser (ADR 0048).
# On the Windows PC: wsl -d Ubuntu-24.04 -- bash scripts/test-on-linux.sh [swift test arguments, such as --filter WakePhrase]
# The rest (CMGAudio, CMGSpeech, CMGTriggers, the HTTP client, the app) needs Xcode: see .github/workflows/ipa.yml.
set -euo pipefail
kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/../Packages/CMGKit" && pwd)"
work="${CMG_LINUX_BUILD:-$HOME/.cache/cmgkit-linux}" # outside the repository, on the fast Linux disk; kept, so only changes are compiled
swift="$(command -v swift || echo /opt/swift/usr/bin/swift)"
mkdir -p "$work/Sources/os" "$work/Sources/CMGGateway" "$work/Tests/CMGGatewayTests"
rsync -a --delete "$kit/Sources/CMGCore" "$work/Sources/"
rsync -a --delete "$kit/Tests/CMGCoreTests" "$work/Tests/"
rsync -a "$kit/Sources/CMGGateway/SSEParser.swift" "$work/Sources/CMGGateway/"
rsync -a "$kit/Tests/CMGGatewayTests/SSEParserTests.swift" "$work/Tests/CMGGatewayTests/"
cat > "$work/Package.swift.new" <<'S'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CMGKit",
    targets: [
        .target(name: "os"),
        .target(name: "CMGCore"),
        .target(name: "CMGGateway", dependencies: ["CMGCore"]),
        .testTarget(name: "CMGCoreTests", dependencies: ["CMGCore", "os"]),
        .testTarget(name: "CMGGatewayTests", dependencies: ["CMGGateway"]),
    ],
    swiftLanguageModes: [.v6]
)
S
# The tests lock with Apple's `os` module, which Linux does not have.
cat > "$work/lock.new" <<'S'
import Foundation

public final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State
    public init(initialState: State) { state = initialState }
    public func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}
S
# Replace a file only when it differs, or everything would be compiled again.
for pair in "Package.swift.new Package.swift" "lock.new Sources/os/Lock.swift"; do
    read -r new old <<< "$pair"
    cmp -s "$work/$new" "$work/$old" && rm "$work/$new" || mv "$work/$new" "$work/$old"
done
cd "$work"
"$swift" build -c release # the optimiser finds data races that a test build does not, and the IPA needs it
exec "$swift" test "$@"
