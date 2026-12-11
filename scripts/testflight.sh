#!/usr/bin/env bash
#
# Archive Unibrow and upload it to App Store Connect / TestFlight.
#
# Uses only Xcode's own tooling (xcodebuild) plus an App Store Connect API key,
# so there's nothing to install and no Apple ID password / 2FA prompts.
#
# Usage:
#   scripts/testflight.sh              # archive + upload
#   scripts/testflight.sh --no-upload  # archive + export an .ipa locally (no upload)
#
# Configuration (env vars, or put them in .env.testflight at the repo root — it's gitignored):
#   ASC_KEY_ID        App Store Connect API key ID           (required)
#   ASC_ISSUER_ID     App Store Connect issuer ID            (required)
#   ASC_KEY_PATH      Path to AuthKey_<ID>.p8                (default: ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8)
#   TEAM_ID           Signing team override                  (default: the target's DEVELOPMENT_TEAM)
#   BUILD_NUMBER      CFBundleVersion override               (default: UTC timestamp, e.g. 202612101845)
#   ALLOW_DIRTY=1     Allow uploading with uncommitted changes
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

PROJECT="unibrow.xcodeproj"
SCHEME="unibrow"
CONFIGURATION="Release"

UPLOAD=1
for arg in "$@"; do
    case "$arg" in
        --no-upload) UPLOAD=0 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

if [[ -f .env.testflight ]]; then
    set -a
    # shellcheck disable=SC1091
    source .env.testflight
    set +a
fi

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# --- Preflight ---------------------------------------------------------------

: "${ASC_KEY_ID:?Set ASC_KEY_ID (App Store Connect API key ID). See scripts/testflight.sh header.}"
: "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID (App Store Connect issuer ID). See scripts/testflight.sh header.}"
ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
[[ -f "$ASC_KEY_PATH" ]] || die "API key not found at $ASC_KEY_PATH"

if [[ -n "$(git status --porcelain)" ]]; then
    if [[ "${ALLOW_DIRTY:-0}" == "1" ]]; then
        echo "warning: working tree has uncommitted changes (ALLOW_DIRTY=1)." >&2
    else
        die "working tree has uncommitted changes. Commit first, or rerun with ALLOW_DIRTY=1."
    fi
fi

# Every upload needs a CFBundleVersion higher than the last one for this version.
# A UTC timestamp is always increasing and needs no state or project-file edits.
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
[[ "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || die "BUILD_NUMBER must be 1–3 dot-separated integers (got '$BUILD_NUMBER')"

BUILD_SETTINGS="$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
    -showBuildSettings 2>/dev/null)"
setting() { awk -F' = ' -v key="$1" '$1 ~ "^ +" key "$" { print $2; exit }' <<<"$BUILD_SETTINGS"; }

MARKETING_VERSION="$(setting MARKETING_VERSION)"
TEAM_ID="${TEAM_ID:-$(setting DEVELOPMENT_TEAM)}"
[[ -n "$TEAM_ID" ]] || die "no DEVELOPMENT_TEAM set on the target; set one in Xcode or pass TEAM_ID."

# Heads-up only: this reads Xcode's cached account info, which can be stale (e.g. right after enrolling).
if defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null \
    | grep -B1 "teamID = ${TEAM_ID};" | grep -q "isFreeProvisioningTeam = 1"; then
    echo "warning: Xcode lists team ${TEAM_ID} as a free provisioning team. If the upload is rejected, check the team's" >&2
    echo "         Developer Program membership (or refresh it in Xcode > Settings > Accounts)." >&2
fi
COMMIT="$(git rev-parse --short HEAD)"

BUILD_DIR="$REPO_ROOT/build/testflight/${MARKETING_VERSION}-${BUILD_NUMBER}"
ARCHIVE_PATH="$BUILD_DIR/Unibrow.xcarchive"
EXPORT_PATH="$BUILD_DIR/export"
EXPORT_OPTIONS="$BUILD_DIR/ExportOptions.plist"
mkdir -p "$BUILD_DIR"

AUTH_ARGS=(
    -allowProvisioningUpdates
    -authenticationKeyPath "$ASC_KEY_PATH"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
)

echo "Unibrow ${MARKETING_VERSION} (${BUILD_NUMBER}) from ${COMMIT}, team ${TEAM_ID}"
echo "Output: $BUILD_DIR"

# --- Archive -----------------------------------------------------------------

step "Archiving"
# -skipPackagePluginValidation: SwiftTerm's build plugin only generates build-info/terminfo
# sources. Xcode's GUI asks you to trust it once; on the command line we have to opt in.
xcodebuild archive \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -destination "generic/platform=iOS" \
    -archivePath "$ARCHIVE_PATH" \
    -skipPackagePluginValidation \
    "${AUTH_ARGS[@]}" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    | tee "$BUILD_DIR/archive.log" \
    | grep -E "^(error|warning: .*unibrow/)|\*\* ARCHIVE" || true

[[ -d "$ARCHIVE_PATH" ]] || die "archive failed — see $BUILD_DIR/archive.log"

# --- Export / upload -----------------------------------------------------------

if [[ "$UPLOAD" == "1" ]]; then
    DESTINATION="upload"
    step "Uploading to App Store Connect"
else
    DESTINATION="export"
    step "Exporting .ipa (no upload)"
fi

cat > "$EXPORT_OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>${DESTINATION}</string>
    <key>teamID</key>
    <string>${TEAM_ID}</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>uploadSymbols</key>
    <true/>
    <key>manageAppVersionAndBuildNumber</key>
    <false/>
</dict>
</plist>
PLIST

xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -exportPath "$EXPORT_PATH" \
    "${AUTH_ARGS[@]}" \
    | tee "$BUILD_DIR/export.log" \
    | grep -E "^error|\*\* EXPORT|Upload succeeded|Uploaded" || true

grep -q "EXPORT SUCCEEDED" "$BUILD_DIR/export.log" || die "export/upload failed — see $BUILD_DIR/export.log"

if [[ "$UPLOAD" == "1" ]]; then
    TAG="testflight/${MARKETING_VERSION}-${BUILD_NUMBER}"
    git tag "$TAG" "$COMMIT"
    step "Done"
    echo "Uploaded Unibrow ${MARKETING_VERSION} (${BUILD_NUMBER}). Tagged ${TAG} locally (git push origin ${TAG} to share)."
    echo "It appears in TestFlight after App Store Connect finishes processing (usually 5–15 min)."
else
    step "Done"
    echo "Exported to $EXPORT_PATH"
fi
