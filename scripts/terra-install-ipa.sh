#!/bin/bash
# Install a development-signed IPA from drivetek-ios-release.yml on the iPhone
# "Venus" with Xcode's devicectl, on terra.
#
#   bash scripts/terra-install-ipa.sh dtc-ios-1.0           # the release's IPA
#   bash scripts/terra-install-ipa.sh ~/Downloads/x.ipa      # a local one (a dry run's artifact)
#   ssh terra-pg 'bash -s dtc-ios-1.0' < scripts/terra-install-ipa.sh   # from luna
#
# Unlike terra-deploy.sh it builds nothing, so it needs no desktop session:
# plain ssh is enough. Venus must be paired with terra and reachable (USB or
# the same Wi-Fi).
#
# The last line is always `RESULT status=… key=value…`.
set -uo pipefail
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin

REPO=drivetek-sa/drivetek-connect-apple
BUNDLE_ID=sa.drivetek.connect.ios
VENUS=${DTC_DEVICE:-00008140-001A50162E52801C}
LOCK=/tmp/rae-ios-lane.lock

result() { echo "RESULT status=$1${2:+ $2}"; exit "${3:-0}"; }

what=${1:-}
work=$(mktemp -d /tmp/dtc-ipa.XXXXXX)
trap 'rm -rf "$work"' EXIT

if [[ $what =~ ^dtc-ios-([0-9]+\.[0-9]+)$ ]]; then
  ipa=$work/app.ipa
  url=https://github.com/$REPO/releases/download/$what/Drivetek_Connect-${BASH_REMATCH[1]}.ipa
  curl -fsSL --retry 3 -o "$ipa" "$url" || result download-failed "url=$url" 5
elif [[ $what == *.ipa && -f $what ]]; then
  ipa=$what
else
  result refused "reason=usage: terra-install-ipa.sh <dtc-ios-X.Y | file.ipa>" 8
fi

unzip -q "$ipa" -d "$work/x" || result bad-ipa "" 5
apps=("$work"/x/Payload/*.app)
app=${apps[0]}
[ -d "$app" ] || result bad-ipa "reason=no-app" 5
id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
[ "$id" = "$BUNDLE_ID" ] || result refused "reason=bundle-id-$id" 8
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Info.plist")
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")

# The lane lock serializes every job that uses the phone; never take it from someone else.
if ! (set -o noclobber; echo "dtc-install $$" >"$LOCK") 2>/dev/null; then
  result lane-busy "holder=$(head -c 80 "$LOCK" 2>/dev/null)" 4
fi
trap 'rm -f "$LOCK"; rm -rf "$work"' EXIT

devices=$(xcrun devicectl list devices 2>/dev/null)
grep -qE "$VENUS.*(available|connected)" <<<"$devices" || result venus-not-connected "build=$build" 3
xcrun devicectl device install app --device "$VENUS" "$app" >"$work/install.log" 2>&1 ||
  { tail -5 "$work/install.log"; result install-failed "build=$build" 6; }
installed=$(xcrun devicectl device info apps --device "$VENUS" \
  --bundle-id "$BUNDLE_ID" 2>/dev/null | awk 'END{print $(NF-1)" ("$NF")"}')
result installed "version=$version build=$build venus=\"$installed\""
