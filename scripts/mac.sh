#!/usr/bin/env bash
#
# Build Unibrow for the Mac and open it — no Xcode window needed.
#
# Signing uses the Apple ID signed into Xcode (Settings > Accounts), the same
# as the iPhone build.
#
# Usage:
#   scripts/mac.sh               # build (Debug) and open it from the build folder
#   scripts/mac.sh --release     # Release build (faster, no debug checks)
#   scripts/mac.sh --install     # Release build, copied to /Applications and opened from there
#   scripts/mac.sh --no-launch   # build only
#   scripts/mac.sh --check       # Debug build, then the app works its own windows against
#                                # made-up machines and says what happened. No servers are
#                                # touched and the windows stay invisible.
#
# Env:
#   TEAM_ID       Signing team for this run only (default: the team set in the project)
#   CHECK_SYSTEM  Set to 1 with --check to also try your Downloads folder and the Keychain,
#                 with a file and an item made for the purpose and removed again
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="unibrow.xcodeproj"
SCHEME="unibrowMac"
CONFIGURATION="Debug"
LAUNCH=1
INSTALL=0
CHECK=0

for arg in "$@"; do
    case "$arg" in
        --release) CONFIGURATION="Release" ;;
        --install) CONFIGURATION="Release"; INSTALL=1 ;;
        --no-launch) LAUNCH=0 ;;
        --check) CHECK=1 ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done
[[ "$CHECK" == "1" && "$CONFIGURATION" != "Debug" ]] && { echo "error: --check needs a Debug build" >&2; exit 2; }

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

BUILD_ROOT="$REPO_ROOT/build/mac"
mkdir -p "$BUILD_ROOT"

# --- Build -------------------------------------------------------------------

step "Building ${CONFIGURATION}"
ARGS=(
    -project "$PROJECT"
    -scheme "$SCHEME"
    -configuration "$CONFIGURATION"
    -destination "platform=macOS,arch=$(uname -m)"
    -derivedDataPath "$BUILD_ROOT/DerivedData"
    -skipPackagePluginValidation
)
# The iPhone build has already fetched the same packages: use its copy.
if [[ -d "$REPO_ROOT/build/device/DerivedData/SourcePackages" ]]; then
    ARGS+=(-clonedSourcePackagesDirPath "$REPO_ROOT/build/device/DerivedData/SourcePackages")
fi
[[ -n "${TEAM_ID:-}" ]] && ARGS+=("DEVELOPMENT_TEAM=$TEAM_ID")

xcodebuild build "${ARGS[@]}" > "$BUILD_ROOT/build.log" 2>&1 \
    || { grep -E "error:" "$BUILD_ROOT/build.log" | sort -u | head -20 >&2; die "build failed — see $BUILD_ROOT/build.log"; }

APP_PATH="$BUILD_ROOT/DerivedData/Build/Products/${CONFIGURATION}/Unibrow.app"
[[ -d "$APP_PATH" ]] || die "built app not found at $APP_PATH"
echo "Built $APP_PATH"

# --- Check -------------------------------------------------------------------

if [[ "$CHECK" == "1" ]]; then
    step "Working the windows (they stay invisible)"
    REPORT="$BUILD_ROOT/check.txt"
    : > "$REPORT"

    # A file and a folder for the app to upload from outside its own space.
    # The sandbox only lets it read them because they're handed to it as it
    # launches, which is also how it gets files picked in a panel or dropped
    # from Finder.
    HANDED="$BUILD_ROOT/handed"
    rm -rf "$HANDED"
    mkdir -p "$HANDED/Handed folder/deeper"
    echo "handed to the app from outside its own space" > "$HANDED/handed note.txt"
    echo "one" > "$HANDED/Handed folder/one.txt"
    head -c 300000 /dev/urandom > "$HANDED/Handed folder/deeper/two.bin"

    # The folder is for pictures of each step, which only a build that isn't
    # sandboxed can save there; the report is what matters.
    CHECK_ARGS=(-UnibrowCheck "$BUILD_ROOT/check" -ApplePersistenceIgnoreState YES)
    [[ "${CHECK_SYSTEM:-}" == "1" ]] && CHECK_ARGS+=(-UnibrowCheckSystem YES)

    # The app quits by itself when it's done. This is for when it doesn't.
    # (Quietly: the shell would otherwise remark on the sleep being stopped.)
    ( sleep 400; pkill -f "$APP_PATH/Contents/MacOS/Unibrow" ) 2>/dev/null &
    WATCHDOG=$!
    disown "$WATCHDOG"
    open -g -n -W --stdout "$REPORT" --stderr "$BUILD_ROOT/check-errors.txt" -a "$APP_PATH" \
        "$HANDED/handed note.txt" "$HANDED/Handed folder" --args "${CHECK_ARGS[@]}" || true
    pkill -P "$WATCHDOG" 2>/dev/null || true
    kill "$WATCHDOG" 2>/dev/null || true
    rm -rf "$HANDED"
    cat "$REPORT"
    grep -q "^RESULT: every check passed" "$REPORT" || die "the window check didn't pass — see $REPORT"
    exit 0
fi

# --- Install & launch --------------------------------------------------------

if [[ "$INSTALL" == "1" ]]; then
    DESTINATION="/Applications/Unibrow.app"
    step "Installing to ${DESTINATION}"
    # Replacing it while it runs would pull the app out from under its transfers.
    if pgrep -f "^${DESTINATION}/Contents/MacOS/Unibrow" >/dev/null; then
        die "Unibrow is running from /Applications. Quit it, then run this again."
    fi
    rm -rf "$DESTINATION"
    ditto "$APP_PATH" "$DESTINATION" || die "couldn't copy the app to /Applications"
    APP_PATH="$DESTINATION"
fi

if [[ "$LAUNCH" == "1" ]]; then
    step "Opening Unibrow"
    open "$APP_PATH"
fi

step "Done"
