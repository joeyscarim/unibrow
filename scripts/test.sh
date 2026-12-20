#!/usr/bin/env bash
#
# Run the tests of the code the iPhone and Mac apps share (everything in Core).
#
# Usage:
#   scripts/test.sh             # the tests that need nothing but this Mac's disk
#   scripts/test.sh --servers   # also the ones that talk to a real SSH server
#
# With --servers the tests start their own copies of this Mac's SSH server. Each
# listens only on this Mac (127.0.0.1) at a spare port, with keys made for the
# run, serves a temporary folder, and is stopped at the end. Your own SSH
# settings and keys aren't read or changed.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

SERVERS=0
for arg in "$@"; do
    case "$arg" in
        --servers) SERVERS=1 ;;
        -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

BUILD_ROOT="$REPO_ROOT/build/mac"
mkdir -p "$BUILD_ROOT"

ARGS=(
    -project unibrow.xcodeproj
    -scheme CoreTests
    -destination "platform=macOS,arch=$(uname -m)"
    -derivedDataPath "$BUILD_ROOT/DerivedData"
    -skipPackagePluginValidation
    -test-timeouts-enabled YES
    -default-test-execution-time-allowance 120
)
# The iPhone build has already fetched the same packages: use its copy.
if [[ -d "$REPO_ROOT/build/device/DerivedData/SourcePackages" ]]; then
    ARGS+=(-clonedSourcePackagesDirPath "$REPO_ROOT/build/device/DerivedData/SourcePackages")
fi

if [[ "$SERVERS" == "1" ]]; then
    step "Testing, with a real SSH server on this Mac"
    # xcodebuild hands variables that start TEST_RUNNER_ to the tests, without the prefix.
    export TEST_RUNNER_UNIBROW_SFTP_SERVER_TESTS=1
else
    step "Testing"
fi

STATUS=0
xcodebuild test "${ARGS[@]}" > "$BUILD_ROOT/test.log" 2>&1 || STATUS=$?

# A test that was stopped half-way could leave its SSH server behind.
pkill -f "unibrow-tests/sshd-" 2>/dev/null || true

grep -E "error:" "$BUILD_ROOT/test.log" | sed "s|$REPO_ROOT/||" | sort -u | head -20 || true
RESULT="$(ls -dt "$BUILD_ROOT"/DerivedData/Logs/Test/*.xcresult 2>/dev/null | head -1 || true)"
if [[ -n "$RESULT" ]]; then
    xcrun xcresulttool get test-results summary --path "$RESULT" 2>/dev/null | python3 -c '
import json, sys
summary = json.load(sys.stdin)
for failure in summary.get("testFailures", []):
    text = (failure.get("failureText") or "").replace("\n", " | ")
    print("FAILED", failure.get("testName"), "—", text[:500])
print("{} passed, {} failed, {} skipped".format(
    summary.get("passedTests", 0), summary.get("failedTests", 0), summary.get("skippedTests", 0)))
' || true
fi

[[ "$STATUS" == "0" ]] || die "tests failed — see $BUILD_ROOT/test.log"
step "Done"
