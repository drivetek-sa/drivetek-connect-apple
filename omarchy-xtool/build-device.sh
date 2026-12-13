#!/usr/bin/env bash
# Build Drivetek Connect for an iPhone on Linux (omarchy-apple-dev + xtool).
# Leaves xtool/DrivetekConnectiOS.app ready for `xtool install`, which signs it with
# team 8747CCQ38T and installs it over USB. See ../DRIVETEK.md.
set -euo pipefail
cd "$(dirname "$0")"

oad=${OMARCHY_APPLE_DEV:-$HOME/.local/share/omarchy-apple-dev}
# SwiftPM keeps Swift SDKs under $XDG_CONFIG_HOME/swiftpm when that is set.
bundle=${XDG_CONFIG_HOME:+$XDG_CONFIG_HOME/swiftpm}
bundle=${bundle:-$HOME/.swiftpm}/swift-sdks/darwin.artifactbundle
sdk_bin=$bundle/Developer/Platforms/iPhoneOS.platform/Developer/usr/bin

# 1. The Go tunnel library, with xcrun answered from the Darwin SDK.
shim=$(mktemp -d)
trap 'rm -rf "$shim"' EXIT
ios_sdk=$bundle/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk
cat > "$shim/xcrun" <<EOF
#!/bin/sh
case "\$*" in
  *--show-sdk-path*) echo "$ios_sdk" ;;
  *--find\ clang*) echo "$shim/ios-clang" ;;
  *) echo "xcrun shim: unsupported: \$*" >&2; exit 1 ;;
esac
EOF
cat > "$shim/ios-clang" <<EOF
#!/bin/sh
exec clang -target arm64-apple-ios15.0 -fuse-ld=$bundle/toolset/bin/ld64.lld -Wno-unused-command-line-argument "\$@"
EOF
chmod +x "$shim/xcrun" "$shim/ios-clang"
PATH="$shim:$PATH" make -C .. build-ios

# 2. The app and its extensions, laid out for a device install.
ulimit -n 65536
bash "$oad/ship.sh" --device 8747CCQ38T

# 3. ship.sh compiles only icon-bearing catalogs into the app's root Assets.car;
# Xcode compiles all of the target's, so Image("DrivetekConnectLogo") and AccentColor
# resolve from Bundle.main. Recompile the root catalog from both.
app=xtool/DrivetekConnectiOS.app
min=$(python3 -I -c 'import plistlib,sys; print(plistlib.load(open(sys.argv[1],"rb"))["MinimumOSVersion"])' "$app/Info.plist")
"${ACTOOL:-$sdk_bin/actool}" "$(readlink -f Sources/DrivetekConnectiOS/DrivetekConnect/Assets.xcassets)" \
  "$(readlink -f Sources/DrivetekConnectiOS/DrivetekConnect/drivetek-connect-app-icon.icon)" \
  --compile "$app" --platform iphoneos --app-icon drivetek-connect-app-icon \
  --minimum-deployment-target "$min" --output-partial-info-plist "$shim/icon.plist" \
  --output-format human-readable-text >/dev/null
echo "ready: $app (install with: xtool install $PWD/$app)"
