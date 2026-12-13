#!/bin/bash
# Build Drivetek Connect for a physical iPhone with Xcode on terra (the Mac),
# signed by team 8747CCQ38T through Xcode's automatic signing. Runs on terra,
# from its copy of the repository (~/drivetek-build/drivetek-connect-apple,
# synced from luna).
#
#   bash scripts/terra-device-build.sh      # builds into $DTC_DD, prints the signatures
#
# It must run in the desktop session, not a bare ssh session: the login
# keychain (signing key, Xcode's account token) is per session, and over ssh
# codesign fails with errSecInternalComponent. Run it from a Terminal window on
# terra, or as a one-off launchd job in the gui/<uid> domain. The first stage
# checks.
#
# Writes: DrivetekConnectGo/libdrivetekconnect*.{a,h}, .tmp/goroot, $DTC_DD (default
# /tmp/dtc-dd). Installs nothing; `xcrun devicectl device install app` does
# that afterwards, over ssh.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin

TEAM=${DTC_TEAM_ID:-8747CCQ38T}
DD=${DTC_DD:-/tmp/dtc-dd}

echo "== preflight: $(xcodebuild -version | tr '\n' ' ')team $TEAM, $(go version)"
if ! security show-keychain-info "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1; then
  echo "this session can't reach the login keychain; run it in the desktop session (see the header)" >&2
  exit 3
fi

# build-ios makes the archive; build-macos also writes DrivetekConnectGo/libdrivetekconnect.h,
# which module.modulemap names.
echo "== Go tunnel library"
make build

echo "== xcodebuild (Release, generic iOS device)"
rm -rf "$DD"
xcodebuild -project DrivetekConnect.xcodeproj -scheme DrivetekConnectiOS -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
  DEVELOPMENT_TEAM="$TEAM" -allowProvisioningUpdates build

APP=$DD/Build/Products/Release-iphoneos/DrivetekConnectiOS.app
for appex in PacketTunneliOS DrivetekConnectLiveActivity DrivetekConnectShareiOS; do
  [ -d "$APP/PlugIns/$appex.appex" ] || { echo "no $appex in $APP" >&2; exit 1; }
done
echo "== signature"
for bundle in "$APP" "$APP"/PlugIns/*.appex; do
  echo "-- ${bundle##*/}"
  codesign -dv --verbose=2 "$bundle" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier)=' | head -3
  ents=$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null)
  # plutil reads a dot as a step into a nested key; the backslashes keep the
  # entitlement's name whole.
  for key in 'com\.apple\.security\.application-groups' 'com\.apple\.developer\.networking\.networkextension'; do
    printf '   %s: %s\n' "${key//\\/}" "$(plutil -extract "$key" json -o - - <<<"$ents" 2>/dev/null || echo '(none)')"
  done
  echo
done
echo "== built $APP"
