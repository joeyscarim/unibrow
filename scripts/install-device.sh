#!/usr/bin/env bash
#
# Build Unibrow, install it on your iPhone, and launch it — no Xcode window needed.
#
# Works with a free Personal Team: signing uses the Apple ID signed into Xcode
# (Settings > Accounts). Free-team profiles expire after 7 days; just rerun this.
#
# Usage:
#   scripts/install-device.sh             # build (Debug), install, launch
#   scripts/install-device.sh --release   # Release build (faster, no debug checks)
#   scripts/install-device.sh --no-launch # install only
#
# Env:
#   DEVICE   Device name or UDID (default: first paired physical iPhone/iPad)
#   TEAM_ID  Signing team for this run only (default: the team set in the project)
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="unibrow.xcodeproj"
SCHEME="unibrow"
CONFIGURATION="Debug"
LAUNCH=1

for arg in "$@"; do
    case "$arg" in
        --release) CONFIGURATION="Release" ;;
        --no-launch) LAUNCH=0 ;;
        -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

BUILD_ROOT="$REPO_ROOT/build/device"
mkdir -p "$BUILD_ROOT"

# --- Pick a device -------------------------------------------------------------

step "Finding device"
DEVICES_JSON="$BUILD_ROOT/devices.json"
xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null 2>&1 \
    || die "couldn't list devices (is Xcode installed and the phone paired?)"

# Prints "<udid>\t<name>" for the chosen device.
DEVICE_LINE="$(DEVICE="${DEVICE:-}" python3 - "$DEVICES_JSON" <<'PY'
import json, os, sys

wanted = os.environ.get("DEVICE", "").strip().lower()
devices = json.load(open(sys.argv[1]))["result"]["devices"]

def info(d):
    hw = d.get("hardwareProperties", {})
    return {
        "udid": hw.get("udid") or d.get("identifier"),
        "name": d.get("deviceProperties", {}).get("name", "?"),
        "platform": hw.get("platform"),
        "physical": hw.get("reality") == "physical",
        "paired": d.get("connectionProperties", {}).get("pairingState") == "paired",
    }

candidates = [info(d) for d in devices]
if wanted:
    matches = [c for c in candidates if wanted in (c["udid"].lower(), c["name"].lower())]
else:
    matches = [c for c in candidates
               if c["physical"] and c["paired"] and c["platform"] in ("iOS", "iPadOS")]

if not matches:
    sys.exit(1)
print(f'{matches[0]["udid"]}\t{matches[0]["name"]}')
PY
)" || die "no matching device found. Plug in / unlock your iPhone, or set DEVICE=<name or UDID>."

DEVICE_UDID="${DEVICE_LINE%%$'\t'*}"
DEVICE_NAME="${DEVICE_LINE#*$'\t'}"
echo "Using ${DEVICE_NAME} (${DEVICE_UDID})"

# --- Team --------------------------------------------------------------------

PROJECT_TEAM="$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
    -showBuildSettings 2>/dev/null | awk -F' = ' '$1 ~ /^ +DEVELOPMENT_TEAM$/ { print $2; exit }')"
TEAM_ID="${TEAM_ID:-$PROJECT_TEAM}"
[[ -n "$TEAM_ID" ]] || die "no signing team set. Pick one in Xcode (Signing & Capabilities) or pass TEAM_ID=..."

# Look up the team's display name from Xcode's account list (best effort).
TEAM_NAME="$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null \
    | grep -A1 "teamID = ${TEAM_ID};" | sed -n 's/.*teamName = "\{0,1\}\([^";]*\)"\{0,1\};.*/\1/p' | head -1)"
echo "Signing team: ${TEAM_NAME:-unknown} (${TEAM_ID})$([[ "$TEAM_ID" != "$PROJECT_TEAM" ]] && echo " — overriding project's ${PROJECT_TEAM}")"

# --- Build -------------------------------------------------------------------

step "Building ${CONFIGURATION}"
# -allowProvisioningUpdates lets Xcode create/refresh the (free) signing profile and register the device.
# -skipPackagePluginValidation: SwiftTerm's build plugin only generates build-info/terminfo sources.
xcodebuild build \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination "id=${DEVICE_UDID}" \
    -derivedDataPath "$BUILD_ROOT/DerivedData" \
    -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration \
    -skipPackagePluginValidation \
    DEVELOPMENT_TEAM="$TEAM_ID" \
    > "$BUILD_ROOT/build.log" 2>&1 \
    || { grep -E "error:" "$BUILD_ROOT/build.log" | sort -u | head -20 >&2; die "build failed — see $BUILD_ROOT/build.log"; }

APP_PATH="$BUILD_ROOT/DerivedData/Build/Products/${CONFIGURATION}-iphoneos/unibrow.app"
[[ -d "$APP_PATH" ]] || die "built app not found at $APP_PATH"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Info.plist")"

# --- Install & launch --------------------------------------------------------

step "Installing on ${DEVICE_NAME}"
xcrun devicectl device install app --device "$DEVICE_UDID" "$APP_PATH" --quiet \
    || die "install failed. Make sure the phone is unlocked and on the same network (or plugged in)."

if [[ "$LAUNCH" == "1" ]]; then
    step "Launching ${BUNDLE_ID}"
    xcrun devicectl device process launch --device "$DEVICE_UDID" --terminate-existing "$BUNDLE_ID" --quiet \
        || echo "warning: installed, but couldn't launch (is the phone locked?). Open it from the home screen." >&2
fi

step "Done"
