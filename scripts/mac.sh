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
#                                # touched and the windows stay invisible. For the menu bar's
#                                # scripts it puts two small ones of its own in the app's
#                                # scripts folder (~/Library/Application Scripts/…), and
#                                # removes them after.
#   scripts/mac.sh --check --servers
#                                # The same, and the terminal is tried against a real shell.
#                                # For that the script starts its own copy of this Mac's SSH
#                                # server: it listens only on this Mac (127.0.0.1) at a spare
#                                # port, takes one key made for the run, and is stopped at the
#                                # end. The shell is yours, with a home folder of its own, and
#                                # only harmless lines are typed into it. Your own SSH settings
#                                # and keys aren't read or changed.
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
SERVERS=0

for arg in "$@"; do
    case "$arg" in
        --release) CONFIGURATION="Release" ;;
        --install) CONFIGURATION="Release"; INSTALL=1 ;;
        --no-launch) LAUNCH=0 ;;
        --check) CHECK=1 ;;
        --servers) SERVERS=1 ;;
        -h|--help) sed -n '2,31p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done
[[ "$CHECK" == "1" && "$CONFIGURATION" != "Debug" ]] && { echo "error: --check needs a Debug build" >&2; exit 2; }
[[ "$SERVERS" == "1" && "$CHECK" != "1" ]] && { echo "error: --servers goes with --check" >&2; exit 2; }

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

    HAND=("$HANDED/handed note.txt" "$HANDED/Handed folder")

    # The folder is for pictures of each step, which only a build that isn't
    # sandboxed can save there; the report is what matters.
    CHECK_ARGS=(-UnibrowCheck "$BUILD_ROOT/check" -ApplePersistenceIgnoreState YES)
    [[ "${CHECK_SYSTEM:-}" == "1" ]] && CHECK_ARGS+=(-UnibrowCheckSystem YES)

    if [[ "$SERVERS" == "1" ]]; then
        # An SSH server for the terminal: the same recipe as the tests'
        # (CoreTests/Support/LoopbackSSHServer.swift). Where it is and the key
        # to sign in with go to the app in a folder, handed over like the
        # files above, so the key is never on a command line.
        SSHD="$BUILD_ROOT/check-sshd"
        DETAILS="$SSHD/Unibrow check server"
        rm -rf "$SSHD"
        mkdir -p "$SSHD/home" "$DETAILS"
        chmod 700 "$SSHD"
        ssh-keygen -q -t ed25519 -N "" -C unibrow-check-host -f "$SSHD/host_key"
        ssh-keygen -q -t ed25519 -N "" -C unibrow-check-client -f "$DETAILS/client_key"
        mv "$DETAILS/client_key.pub" "$SSHD/authorized_keys"
        PORT="$(/usr/bin/perl -MIO::Socket::INET -e \
            'my $s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => 0, Listen => 1) or die; print $s->sockport')"
        echo "$PORT" > "$DETAILS/port"
        ssh-keygen -lf "$SSHD/host_key.pub" | awk '{ print $2 }' > "$DETAILS/fingerprint"
        {
            echo "Port $PORT"
            echo "ListenAddress 127.0.0.1"
            echo "HostKey \"$SSHD/host_key\""
            echo "PidFile \"$SSHD/sshd.pid\""
            echo "AuthorizedKeysFile \"$SSHD/authorized_keys\""
            echo "AuthenticationMethods publickey"
            echo "PasswordAuthentication no"
            echo "KbdInteractiveAuthentication no"
            echo "UsePAM no"
            echo "StrictModes no"
            echo "PermitUserRC no"
            echo "SetEnv \"HOME=$SSHD/home\""
            echo "LogLevel ERROR"
        } > "$SSHD/sshd_config"
        # -D keeps it in the foreground, so it stops when this script does.
        /usr/sbin/sshd -D -e -f "$SSHD/sshd_config" 2> "$SSHD/sshd.log" &
        SSHD_PID=$!
        trap 'kill "$SSHD_PID" 2>/dev/null || true; pkill -f "$SSHD/sshd_config" 2>/dev/null || true; rm -rf "$SSHD"' EXIT
        for _ in $(seq 1 100); do
            /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null && break
            sleep 0.05
        done
        if ! /usr/bin/nc -z 127.0.0.1 "$PORT" 2>/dev/null; then
            cat "$SSHD/sshd.log" >&2
            die "the SSH server for the check didn't start"
        fi
        HAND+=("$DETAILS")
        CHECK_ARGS+=(-UnibrowCheckServer YES)
    fi

    # Scripts for the menu bar's items to run. The app can't put them in its
    # scripts folder itself (it may only read it), so they go there from
    # here, and the folder is made if it isn't there yet (and removed again
    # after, if it's left empty).
    SCRIPTS="$HOME/Library/Application Scripts/com.joeyscarim.unibrow"
    SWITCH="$BUILD_ROOT/check-script-switch"
    MADE_SCRIPTS=0
    if [[ ! -d "$SCRIPTS" ]]; then
        mkdir -p "$SCRIPTS" && MADE_SCRIPTS=1
    fi
    if [[ -n "$SCRIPTS" && -d "$SCRIPTS" ]]; then
        cat > "$SCRIPTS/unibrow-check.sh" <<SCRIPT
#!/bin/sh
# Put here by scripts/mac.sh for Unibrow's window check, and removed after it.
case "\$1" in
    on) touch "$SWITCH"; echo "turned on" ;;
    off) rm -f "$SWITCH" ;;
    status) [ -f "$SWITCH" ] ;;
    echo) shift; printf '%s|' "\$@"; echo ;;
    fail) echo "broke on purpose" >&2; exit 4 ;;
    sudo) said=\$(sudo -n /usr/bin/true 2>&1); echo "sudo ran (\$?): \$said" ;;
esac
SCRIPT
        chmod +x "$SCRIPTS/unibrow-check.sh"
        printf '#!/bin/sh\necho "not executable on purpose"\n' > "$SCRIPTS/unibrow-check-plain.sh"
    fi

    # The app quits by itself when it's done. This is for when it doesn't.
    # (Quietly: the shell would otherwise remark on the sleep being stopped.)
    ( sleep 520; pkill -f "$APP_PATH/Contents/MacOS/Unibrow" ) 2>/dev/null &
    WATCHDOG=$!
    disown "$WATCHDOG"
    open -g -n -W --stdout "$REPORT" --stderr "$BUILD_ROOT/check-errors.txt" -a "$APP_PATH" \
        "${HAND[@]}" --args "${CHECK_ARGS[@]}" || true
    pkill -P "$WATCHDOG" 2>/dev/null || true
    kill "$WATCHDOG" 2>/dev/null || true
    rm -rf "$HANDED"
    rm -f "$SCRIPTS/unibrow-check.sh" "$SCRIPTS/unibrow-check-plain.sh"
    [[ "$MADE_SCRIPTS" == "1" ]] && rmdir "$SCRIPTS" 2>/dev/null || true
    rm -f "$SWITCH"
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
