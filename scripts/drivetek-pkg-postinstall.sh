#!/bin/sh
# postinstall of Drivetek_Connect-X.Y.pkg, the installer package the macOS
# release builds for MDMs (.github/workflows/drivetek-macos-release.yml).
#
# Opens the app once for the user signed in at the console, so it can ask for
# its packet tunnel system extension right away; the MDM's system extension
# policy approves it without a prompt. Nothing happens when no one is signed
# in (an install during Setup Assistant or at the login window: the app then
# first runs when the user opens it, or when the MDM runs it), when the
# package goes to another volume, or when the app already runs for that user.
# An installer must not fail over this, so it always exits 0.

app="/Applications/Drivetek Connect.app"

[ "${3:-/}" = "/" ] || exit 0
[ -d "$app" ] || exit 0

user=$(/usr/bin/stat -f %Su /dev/console 2>/dev/null)
case "$user" in
    "" | root | loginwindow | _mbsetupuser) exit 0 ;;
esac
uid=$(/usr/bin/id -u "$user" 2>/dev/null) || exit 0

if /usr/bin/pgrep -u "$uid" -f "$app/Contents/MacOS/" > /dev/null 2>&1; then
    exit 0
fi

/bin/launchctl asuser "$uid" /usr/bin/sudo -u "$user" /usr/bin/open -g "$app" || true
exit 0
