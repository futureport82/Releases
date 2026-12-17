#!/bin/bash
# Sets up a Mac as the "release Mac": a GitHub Actions runner for futureport82/Releases that builds, signs and
# notarizes Mac launcher releases (see .github/workflows/mac-launcher.yml). Run it once, from this folder:
#
#   sudo ./setup.sh
#
# It needs an admin account, and `gh` signed in as a Releases admin (it asks GitHub for the runner's one-time
# registration token). What it does:
#   - makes a hidden account, fp82runner, that nobody logs in to: the runner can't see your own files or keychain
#   - downloads GitHub's runner (checked against its published SHA-256) into /Users/fp82runner/actions-runner
#   - registers it on the repo with the label fp82-release, plus a guard that refuses every job except the
#     launcher release started by hand on main
#   - starts it at boot (/Library/LaunchDaemons/dev.futurecorps.fp82-runner.plist), even with nobody logged in
#
# Signing keys aren't stored on the Mac: each release run brings them from the mac-signing secrets and deletes them.
# The Mac has to be on and awake for releases to use it; when it isn't, releases use GitHub's Macs.
#
# To remove it again:  sudo ./setup.sh --remove
set -euo pipefail
cd "$(dirname "$0")"

REPO=futureport82/Releases
RUNNER_USER=fp82runner
HOME_DIR=/Users/$RUNNER_USER
DIR=$HOME_DIR/actions-runner
PLIST=/Library/LaunchDaemons/dev.futurecorps.fp82-runner.plist
LABEL=fp82-release
VERSION=2.339.1
SHA256=7858ee3f0b31047857e4d2a5ab1858ac57dc585152033cc3c806434376826962

[ "$(id -u)" = 0 ] || { echo "Run it with sudo: sudo ./setup.sh" >&2; exit 1; }
ME="${SUDO_USER:?Run it with sudo from your own account}"
as_me() { sudo -u "$ME" -H "$@"; }
GH="$(as_me bash -lc 'command -v gh' || true)"
[ -n "$GH" ] || { echo "Needs the GitHub CLI (gh), signed in: brew install gh && gh auth login" >&2; exit 1; }

if [ "${1:-}" = "--remove" ]; then
    launchctl bootout system "$PLIST" 2>/dev/null || true
    rm -f "$PLIST"
    if [ -x "$DIR/config.sh" ]; then
        TOKEN="$(as_me "$GH" api -X POST "repos/$REPO/actions/runners/remove-token" -q .token)"
        sudo -u "$RUNNER_USER" -H bash -c "cd '$DIR' && ./config.sh remove --token '$TOKEN'" || true
    fi
    sysadminctl -deleteUser "$RUNNER_USER" 2>/dev/null || true
    rm -rf "$HOME_DIR"
    echo "Removed the release Mac runner and the $RUNNER_USER account."
    exit 0
fi

if ! id "$RUNNER_USER" >/dev/null 2>&1; then
    echo "Making the hidden $RUNNER_USER account..."
    # A random password nobody keeps: the account is only for the runner and is never logged in to.
    sysadminctl -addUser "$RUNNER_USER" -fullName "FP82 Release Runner" -home "$HOME_DIR" \
        -password "$(openssl rand -base64 24)" 2>&1 | grep -v -i "secure token" || true
    dscl . create "/Users/$RUNNER_USER" IsHidden 1
    createhomedir -c -u "$RUNNER_USER" >/dev/null
fi

echo "Downloading GitHub's runner $VERSION..."
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL -o "$TMP/runner.tar.gz" "https://github.com/actions/runner/releases/download/v$VERSION/actions-runner-osx-arm64-$VERSION.tar.gz"
echo "$SHA256  $TMP/runner.tar.gz" | shasum -a 256 -c - >/dev/null || { echo "The runner download doesn't match its SHA-256." >&2; exit 1; }

launchctl bootout system "$PLIST" 2>/dev/null || true
mkdir -p "$DIR"
tar -xzf "$TMP/runner.tar.gz" -C "$DIR"
cp job-guard.sh "$DIR/job-guard.sh"
chmod 755 "$DIR/job-guard.sh"
chown "$RUNNER_USER:staff" "$HOME_DIR"
chown -R "$RUNNER_USER:staff" "$DIR"   # only the runner folder: macOS protects parts of ~/Library

if [ -f "$DIR/.runner" ]; then
    echo "Removing the earlier registration..."
    TOKEN="$(as_me "$GH" api -X POST "repos/$REPO/actions/runners/remove-token" -q .token)"
    sudo -u "$RUNNER_USER" -H bash -c "cd '$DIR' && ./config.sh remove --token '$TOKEN'" >/dev/null
fi
echo "Registering it on $REPO..."
TOKEN="$(as_me "$GH" api -X POST "repos/$REPO/actions/runners/registration-token" -q .token)"
sudo -u "$RUNNER_USER" -H bash -c "cd '$DIR' && ./config.sh --unattended --replace --url 'https://github.com/$REPO' \
    --token '$TOKEN' --name '$(scutil --get LocalHostName)-release' --labels '$LABEL' --work _work" >/dev/null
# The runner reads these on start: the job guard, and a PATH with Homebrew's gh (also set in the plist below).
sudo -u "$RUNNER_USER" bash -c "cat > '$DIR/.env'" <<ENV
ACTIONS_RUNNER_HOOK_JOB_STARTED=$DIR/job-guard.sh
LANG=en_US.UTF-8
ENV
sudo -u "$RUNNER_USER" bash -c "echo '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin' > '$DIR/.path'"

cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>dev.futurecorps.fp82-runner</string>
    <key>UserName</key><string>$RUNNER_USER</string>
    <key>GroupName</key><string>staff</string>
    <key>WorkingDirectory</key><string>$DIR</string>
    <key>ProgramArguments</key><array><string>$DIR/run.sh</string></array>
    <key>EnvironmentVariables</key><dict>
        <key>HOME</key><string>$HOME_DIR</string>
        <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
    <!-- Its own security session: without one, a runner nobody is logged in to can't add the signing keychain
         to its keychain list, and codesign doesn't find the certificate. -->
    <key>SessionCreate</key><true/>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardOutPath</key><string>$DIR/runner.log</string>
    <key>StandardErrorPath</key><string>$DIR/runner.log</string>
</dict>
</plist>
PL
chown root:wheel "$PLIST"
chmod 644 "$PLIST"
launchctl bootstrap system "$PLIST"

for _ in $(seq 30); do
    STATUS="$(as_me "$GH" api "repos/$REPO/actions/runners" -q ".runners[] | select(.labels[].name == \"$LABEL\") | .status" 2>/dev/null | head -1)"
    [ "$STATUS" = online ] && break
    sleep 2
done
echo "Release Mac runner: ${STATUS:-not seen yet} (log: $DIR/runner.log)"
