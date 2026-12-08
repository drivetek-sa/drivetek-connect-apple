# Drivetek Connect (Apple)

A rebranded build of the [Pangolin Apple client](https://github.com/fosrl/apple)
(AGPL-3.0, © Fossorial, Inc.) for Drivetek's self-hosted Pangolin at
`pangolin.aloqaili.xyz`. The `drivetek` branch carries the rebrand on top of
upstream; `main` follows upstream. Only the iOS targets are meant to be built;
the macOS targets carry the new IDs but are untested.

## What differs from upstream

- Team `8747CCQ38T`. Bundle IDs moved from `net.pangolin.Pangolin…` to
  `sa.drivetek.connect…`, App Group `group.sa.drivetek.connect`:
  - app `sa.drivetek.connect.PangoliniOS`
  - tunnel `sa.drivetek.connect.PangoliniOS.PacketTunneliOS`
    (`packet-tunnel-provider`)
  - Live Activity `sa.drivetek.connect.PangoliniOS.PangolinLiveActivity`
- Name "Drivetek Connect" on the home screen, in the VPN settings, Shortcuts,
  widgets and Live Activity. The Drivetek "D" is the app icon (Icon Composer
  `pangolin-app-icon.icon`), the Live Activity mark and the control symbol. The
  "DRIVETEK." wordmark replaces the logo, and teal `#00B8A9` is the accent
  colour.

The device-auth application name ("Pangolin iOS Client"), the tunnel agent
string, the `pangolin://` URL scheme, keychain service names and storage paths
are unchanged, so the server treats it as the stock client.

## Build on terra

Needs Xcode with the iOS SDK, Go, and the team signed in under Xcode →
Settings → Accounts. Xcode's automatic signing creates the three explicit App
IDs, the App Group and their development profiles; the iPhone must be
registered on the team.

```sh
make build              # Go tunnel library: iOS arm64 archive, and the macOS one that writes libpangolin.h
xcodebuild -project Pangolin.xcodeproj -scheme PangoliniOS \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates build
```

`scripts/terra-device-build.sh` does both and prints each bundle's signer, App
Group and Network Extension entitlement. Run it in terra's desktop session (a
Terminal window, or a launchd job in `gui/501`): over plain ssh the login
keychain is out of reach and codesign fails. When syncing a checkout from luna,
leave out `.tmp/`: it holds the Makefile's prepared GOROOT, and a Linux one
copied over stops the Go build with `no such tool "compile"`.

Install over USB with `xcrun devicectl device install app …`, or archive and
export an ad-hoc IPA and serve that from the Feather store as a direct
install. Don't re-sign it on the phone: a single re-signing profile can't
carry the tunnel extension's Network Extension entitlement.

## Build on Linux (luna)

`omarchy-xtool/` is an [xtool](https://github.com/xtool-org/xtool) package
for the three iOS targets, made with omarchy-apple-dev's
`tools/xcodeproj2xtool.py` and then edited by hand:

- a `PangolinGo` C target links `PangolinGo/libpangolin_ios_arm64.a` and
  stands in for `module.modulemap` and the tunnel's bridging header
  (`GoLoggerBridge.m` is compiled as C);
- `xtool.yml` names each target's entitlements;
- the package targets iOS 18, as the Live Activity does, because xtool
  applies one deployment target to the app and its extensions;
- it defines `NO_ARRANGEMENT_VIEW`, because luna's iOS 27.0 SDK has no
  `ArrangementView` (27.1). Only the foldable iPhone's split layout is lost.

Regenerating the package with the generator drops these edits.

Needs omarchy-apple-dev's toolchain: xtool, the Darwin SDK and a Swift 6.4
toolchain (on luna, `mise install swift@6.4.0` with the curses aliases from
`install-toolchain.sh --curses-compat`). Sign in once with `xtool auth`
(an Apple ID on team `8747CCQ38T`), plug the iPhone in, then:

```sh
omarchy-xtool/build-device.sh     # Go library, app, device layout
xtool install omarchy-xtool/xtool/PangoliniOS.app
```

`build-device.sh` answers the Makefile's `xcrun` from the Darwin SDK, runs
`ship.sh --device 8747CCQ38T`, and recompiles the app's root `Assets.car` from
the asset catalog and the icon together, as Xcode does. `xtool install`
registers the App IDs with their App Group and Network Extension capabilities,
makes development profiles, signs and installs.

## Taking a new upstream release

```sh
git fetch upstream
git checkout main && git merge --ff-only upstream/main && git push origin main
git checkout drivetek && git rebase main
```
