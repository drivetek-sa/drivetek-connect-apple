#!/bin/bash
# Deploy one commit of the drivetek branch to the iPhone "Venus" from terra:
# check it out, build it signed in the desktop session, install it over Wi-Fi.
#
#   bash scripts/terra-deploy.sh <commit>
#
# The watcher on docker-1 runs this through a forced command in terra's
# authorized_keys, passing only the commit:
#   command="bash ~/drivetek-build/drivetek-connect-apple/scripts/terra-deploy.sh \"$SSH_ORIGINAL_COMMAND\"",restrict ssh-ed25519 …
# The script it runs is the one already checked out, so a commit can't change
# how it is deployed until the next deploy.
#
# The last line is always `RESULT status=… key=value…`.
set -uo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
# bash reads a script as it runs, and the checkout below rewrites this file:
# run from a copy.
if [ -z "${DTC_DEPLOY_REPO:-}" ]; then
  export DTC_DEPLOY_REPO=$(cd "$(dirname "$0")/.." && pwd)
  copy=$(mktemp /tmp/dtc-deploy.XXXXXX)
  cp "$0" "$copy" && exec bash "$copy" "$@"
fi
cd "$DTC_DEPLOY_REPO"
trap 'rm -f "$0"' EXIT   # $0 is the copy

VENUS=${DTC_DEVICE:-00008140-001A50162E52801C}
DD=${DTC_DD:-/tmp/dtc-dd}
LOCK=/tmp/rae-ios-lane.lock
LABEL=xyz.aloqaili.dtc-build

result() { echo "RESULT status=$1 commit=${sha:-?}${2:+ $2}"; exit "${3:-0}"; }

sha=${1:-}
[[ $sha =~ ^[0-9a-f]{7,40}$ ]] || result refused "reason=not-a-commit" 8

# The lane lock serializes every job that uses the phone; never take it from someone else.
if ! (set -o noclobber; echo "dtc-deploy $$" >"$LOCK") 2>/dev/null; then
  result lane-busy "holder=$(head -c 80 "$LOCK" 2>/dev/null)" 4
fi
trap 'rm -f "$LOCK" "$0"' EXIT

git fetch -q origin drivetek || result fetch-failed "" 5
[ "$(git merge-base --is-ancestor "$sha" origin/drivetek && echo yes)" = yes ] ||
  result refused "reason=not-on-drivetek" 8
# A build copy: discard edits synced from luna. Ignored build output stays.
git checkout -q -f --detach "$sha" || result checkout-failed "" 5

# Build in the gui/<uid> domain: over ssh the login keychain is out of reach.
log=/tmp/dtc-build.log rc=/tmp/dtc-build.rc plist=/tmp/$LABEL.plist
rm -f "$log" "$rc"
cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array><string>/bin/bash</string><string>-c</string>
<string>DTC_DD=$DD bash $PWD/scripts/terra-device-build.sh &gt;$log 2&gt;&amp;1; echo \$? &gt;$rc</string></array>
<key>RunAtLoad</key><true/>
</dict></plist>
EOF
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
launchctl bootstrap "gui/$(id -u)" "$plist" || result build-failed "reason=no-desktop-session" 5
for _ in $(seq 360); do [ -s "$rc" ] && break; sleep 5; done
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null
[ "$(cat "$rc" 2>/dev/null)" = 0 ] || { tail -20 "$log"; result build-failed "log=$log" 5; }

app=$DD/Build/Products/Release-iphoneos/DrivetekConnectiOS.app
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")
xcrun devicectl list devices 2>/dev/null | grep -qE "$VENUS.*(available|connected)" ||
  result venus-not-connected "build=$build" 3
xcrun devicectl device install app --device "$VENUS" "$app" >/tmp/dtc-install.log 2>&1 ||
  { tail -5 /tmp/dtc-install.log; result install-failed "build=$build" 6; }
installed=$(xcrun devicectl device info apps --device "$VENUS" \
  --bundle-id sa.drivetek.connect.ios 2>/dev/null | awk 'END{print $(NF-1)" ("$NF")"}')
result installed "build=$build venus=\"$installed\""
