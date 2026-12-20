# Drivetek Connect (Apple)

A fork of [fosrl/apple](https://github.com/fosrl/apple) (AGPL-3.0,
© Fossorial, Inc.) for Drivetek's server at `connect.aloqaili.xyz`. The `drivetek`
branch carries the changes on top of upstream; `main` follows upstream. The iOS app is built and installed on an
iPhone. The macOS app is rebranded and has a release workflow, but has never
been built or run (see [macOS](#macos)).

## What differs from upstream

- Team `8747CCQ38T`, App Group `group.sa.drivetek.connect`, bundle IDs under
  `sa.drivetek.connect` (Mac: the app `sa.drivetek.connect`, its system
  extension `.PacketTunnel` and its share extension `.Share`; see
  [macOS](#macos)). iOS:
  - app `sa.drivetek.connect.ios`
  - tunnel `sa.drivetek.connect.ios.PacketTunnel` (`packet-tunnel-provider`)
  - Live Activity `sa.drivetek.connect.ios.LiveActivity`
  - share extension `sa.drivetek.connect.ios.Share` (Drop in the share
    sheet)

  Through 1.4 the iOS IDs were `sa.drivetek.connect.PangoliniOS` and its
  children; the new ones arrive in 1.5. iOS builds are development builds
  for Venus only, so the renamed app installs beside the old one: delete the
  old "Connect" app (its VPN profile goes with it) and sign in again in the
  new one.
- Name "Drivetek" on the iOS home screen (`CFBundleDisplayName`, short
  enough not to be cut off; the Mac app keeps "Drivetek Connect"). Through
  1.7 build 1070000 it was "Connect", which App Store Connect rejects
  (error 90129, a name another app already has), so a TestFlight build can't
  use it. "Drivetek Connect" is the App Store Connect record's name and
  appears in the VPN settings, Shortcuts, widgets and Live Activity. The Drivetek "D" is the app icon (Icon Composer
  `drivetek-connect-app-icon.icon`), the Live Activity mark and the control symbol. The
  "DRIVETEK." wordmark replaces the logo, and teal `#00B8A9` is the accent
  colour.
- The built-in server is Drivetek's, `https://connect.aloqaili.xyz`
  (`ConfigManager.defaultHostname`), in place of upstream's cloud service, on
  iOS and macOS. Sign-in offers "Drivetek" or "Self-hosted" with a URL. Accounts
  saved under the server's earlier host names, `p.aloqaili.xyz` and
  `pangolin.aloqaili.xyz`, count as Drivetek (`ConfigManager.isDefaultServer`).
  The server stopped answering on those names on 19 Dec 2026; sign in again
  on `connect.aloqaili.xyz`.
- Signing in stops as soon as the server says the code is gone. When the code
  disappears after the app saw it waiting, the app says another device used it,
  and that changing the password signs out every other
  session (`AuthError.deviceCodeClaimed`, `DevicePollOutcome` in
  `Shared/AuthManager.swift`). Upstream reads the code's state from the wrong
  field (`APIClient.pollDeviceAuth`), so it never notices and keeps polling
  until its own 5 minutes run out.

## Names

No upstream product name is left (the umbrella repository's `NAMING.md` is the
contract between the forks): the project is `DrivetekConnect.xcodeproj` with
the targets and schemes `DrivetekConnect` (Mac), `DrivetekConnectiOS`,
`DrivetekConnectLiveActivity`, `DrivetekConnectShareiOS`,
`DrivetekConnectShareMac`, `PacketTunnel` and `PacketTunneliOS`; the Go library is `DrivetekConnectGo/libdrivetekconnect`
(module `DrivetekConnectGo` through `module.modulemap`).

What the server sees:

- tunnel agent "Drivetek Connect macOS", "Drivetek Connect iOS" or "Drivetek
  Connect iPadOS"; device-login application name the same with " Client";
- user agent `drivetek-connect-<macos|ios>-<version>`, with the Drivetek
  version; olm reports the upstream release (`DrivetekUpstreamVersion`).

The server stores and shows these. Its dashboard's Agent filter only knows
upstream's agent names, so it can't filter these clients.

What keeps an upstream name, and why:

- the `pangolin://` URL scheme stays registered beside the apps' own
  `drivetek-connect://`, and stays the device-login web session's callback
  scheme, only because the stock server's device-login success page opens it.
  The widget and Live Activity links use `drivetek-connect://`;
- the block page certificate keeps olm's subject ("Pangolin Block Page CA",
  organization "Pangolin"): olm finds its CAs by those names;
- copyright lines and the About screens' AGPL notices ("© Fossorial, Inc. and
  Drivetek. AGPL-3.0, no warranty.", linking `LICENSE`); no "Based on Pangolin"
  line (owner, 18 Dec 2026);
- the old names the Mac's migration reads once (below).

### Migration from the Pangolin names (macOS)

On the first start of 1.5 (1.4 is the last version with the old names), once
and idempotently, logged to the app's log (`NameMigration`, before the config
or accounts are read):

| What | Before | After |
|---|---|---|
| Application Support folder | `~/Library/Application Support/Pangolin` | `~/Library/Application Support/DrivetekConnect` |
| Settings file in it | `pangolin.json` | `drivetek-connect.json` |
| Accounts file, CLI socket | `accounts.json`, `cli.sock` | unchanged, in the new folder |
| Keychain service (session tokens, olm credentials) | `Pangolin: pangolin-macOS` | `drivetek-connect-macOS` |
| Block page settings (user defaults) | `net.pangolin.Pangolin.BlockPage.userRemoved`, `.declinedCAs` | `sa.drivetek.connect.BlockPage.userRemoved`, `.declinedCAs` |
| App log | `~/Library/Logs/Pangolin/app.log` | `~/Library/Logs/DrivetekConnect/app.log` |
| Tunnel log (moved by the extension, as root) | `/Library/Logs/Pangolin/tunnel.log` | `/Library/Logs/DrivetekConnect/tunnel.log` |

The bundle ID, signing team, App Group, Sparkle feed and key stay, so the
update installs over the old app and its Keychain items stay readable. The VPN
configuration is found by the tunnel's bundle ID, which stays, and was always
named "Drivetek Connect", so no second profile appears. On iOS the new bundle
ID means a fresh container and Keychain; the App Group holds nothing under
the old names.

### CLI companion mode (macOS)

The Drivetek Connect CLI (`drivetek-connect`, drivetek-sa/drivetek-connect-cli)
signs in with the Mac app's session: it reads
`~/Library/Application Support/DrivetekConnect/accounts.json` and asks the
running app for the user's secrets over `cli.sock` in the same folder
(`CLISecretsServer`; the app reads them from its Keychain items of the
service `drivetek-connect-macOS`). The tunnel's olm agent is "Drivetek Connect
macOS". The app's "Install Drivetek Connect CLI…" menu item installs the
latest release of that repository to `/usr/local/bin/drivetek-connect`,
checked against the release's `SHA256SUMS`.

## Drop

A Taildrop stand-in, on iOS and macOS, matching the desktop app (Linux and
Windows). The server connects clients to sites, never to each other, so files
wait on a small inbox server until the receiving device collects them: dufs
with one folder per device, published as an org's **private resource named
`drop`**. Nothing is hard-coded: the app looks for that resource in the
current org (the launcher API the Resources list uses) and uses its address;
orgs without one have no Drop. The protocol is pgdrop's (in the homelab
repository), in `DrivetekConnect/Shared/Drop/`, so this app, the desktop app,
the `pgdrop` command and the phone shortcuts interoperate.

- **Send:** a send never overwrites (a clash becomes `name (2).ext`), and the
  upload goes to a hidden `.name.part` that is renamed into place when
  complete.
- **Receive:** while connected and Drop is on, the app checks this device's
  inbox every 3 s. A file is collected once the server's upload list
  (`/.status/busy`) shows it complete (without a fresh list: after 30 s
  unchanged), downloaded to a temporary file, checked against the server's
  SHA-256, saved under a free name and deleted from the server. One
  notification per batch; the last 20 arrivals are kept (user defaults key
  `dropReceived`).
- **Inbox name:** defaults to the device: the Mac's local host name (System
  Settings → General → Sharing), and on iOS the model name (`iphone`). The
  app creates its inbox (`MKCOL`) if it is missing. Settings `dropEnabled` and
  `dropInbox` in the user defaults.
- **iOS:** a Drop tab (About moved into Settings, so five tabs still fit):
  each device opens a menu for Photos and Videos or Files. Received files are
  in Files › On My iPhone › Drivetek Connect (`UIFileSharingEnabled`), and
  the tab previews them. The app collects only while it is open.
- **iOS share sheet:** "Drivetek Connect" in any app's share sheet sends
  files, photos and videos (up to 50) to a device's inbox
  (`DrivetekConnectShareiOS/`). The extension can't sign in or look up resources,
  so the app keeps what it needs in the App Group (`DropShareStore`: the
  org's server, this device's inbox, the other inboxes) whenever it learns
  them, and the extension uploads with the same `DropClient`. The tunnel
  must be up; the sheet says so when the server can't be reached. Open the
  app and connect once after installing, so it can record the server. The
  inbox sent to last is listed first.
- **macOS:** a Drop section in the menu: "Send File To" → a device → the open
  panel (titled with the device) → a notification; the last three arrivals
  (click to show in Finder). Files go to Downloads (`~/Drop` when Downloads
  can't be written; macOS asks once for Downloads access). Settings →
  General → Drop has the switch and the inbox name.
- **macOS Share menu:** "Drivetek Connect" in the Share menu of Finder,
  Photos, Safari and other apps sends files, photos and videos (up to 50) to a
  device's inbox (`DrivetekConnectShareMac/`, a sandboxed app extension
  embedded in the app). It is the iOS share sheet's model
  (`Shared/Drop/DropShareModel.swift`) in a Mac sheet: Finder's files are sent
  from where they are, folders are skipped. The app isn't sandboxed and the
  extension is, so on the Mac `DropShareStore` keeps its snapshot as files in
  an App Group container (`Drop/` in
  `~/Library/Group Containers/8747CCQ38T.sa.drivetek.connect`) rather than in
  a suite's user defaults. That group is the team-prefixed one, which every
  Developer ID profile allows (`8747CCQ38T.*`); the share extension's App ID
  has no `group.sa.drivetek.connect`, and only the developer portal can add it. As on iOS, the tunnel must be up and the app must
  have found the org's Drop server once. If it is missing from the menu,
  turn it on in System Settings → General → Login Items & Extensions →
  Sharing (macOS 14: Privacy & Security → Extensions → Sharing).

On a device that already runs pgdrop's receiver with the same inbox, two
receivers are safe (whoever deletes first wins; the hash check guards each
download) but wasteful: stop the other one once the app receives.

## Managed devices (MDM)

An organization's device management can set the server, the organization and
a few restrictions, so a managed iPhone, iPad or Mac signs in to the right
place without the user choosing it (`Shared/ManagedSettings.swift`). With
nothing set, the app behaves as before.

The key names are the set every Drivetek Connect app shares (section 5.2 of
the server's directory and MDM design). This app reads these of them; the
others (`identityProviderId`, `killSwitch`, `expectedUser`, …) are ignored
until it supports them.

| Key | Type | Effect |
|---|---|---|
| `serverUrl` | string, `https://` | The server to sign in to. Sign-in shows it instead of the "Drivetek" / "Self-hosted" choice. `https://` is added when no scheme is given; an `http://` URL is ignored. |
| `lockServer` | boolean, default `true` when `serverUrl` is set | `false` still offers another server. |
| `organizationId` | string | The organization selected when a user signs in. |
| `lockOrganization` | boolean, default `false` | Only `organizationId` is listed and used. The app switches to it when the setting arrives. A user who isn't a member sees no organization. |
| `loginHint` | string | Prefilled on the server's login page, usually the MDM's variable for the user's email. |
| `alwaysOn` | boolean, default `false` | Connects on demand on every network once the user is signed in. Settings shows a locked "Every Network" row under "Connect Automatically On" instead of the choices. Turning it off goes back to the user's own choice. |
| `autoUpdate` | `app` or `off`, default `app` | macOS: `off` doesn't start Sparkle and hides "Check for Updates…", so the MDM decides the version. Read at launch. |
| `allowSignOut` | boolean, default `true` | `false` hides Log Out and removing accounts. |
| `enrollmentKey` | string | A client enrollment key from the organization's server (below). After signing in, the app enrolls this device with it. |

**Enrollment key.** Drivetek's server gives each organization client
enrollment keys (`<keyId>.<secret>`, made by an org admin with
`POST /org/:orgId/client-enrollment-keys`; the server's `DRIVETEK.md`,
"Client enrollment keys"). With `enrollmentKey` set, the app presents it once
per device and organization, after signing in, when the organization changes
and when the managed settings change: `POST /drivetek/device/enroll` with the
device's olm ID, the organization and the key
(`AuthManager.enrollDeviceIfManaged`). The server records the device as
enrolled and, if the key has automatic approval, approves a device that waits
for an admin, before the tunnel connects. A device that's already enrolled
doesn't use the key again. The app remembers successful enrollments (user
defaults `sa.drivetek.connect.enrolledDevices`). A refused key is tried again
at the next launch; a network error, rate limit or server error at the next of
those moments. A failure never signs the user out or stops connecting. A stock
server has no such route and answers 404, which the app logs.

The app reports the outcome to the MDM as managed app feedback
(`com.apple.feedback.managed`): `enrolled`, `organizationId`,
`approvalState`, `lastError` and `reportedAt`. The key is a secret: the log
says only whether it is set.

Booleans may also arrive as `1`/`0` or the strings `"true"`/`"false"`, since
MDMs differ. The app reads changes while it runs, apart from `autoUpdate`.
The app's log names the managed settings it found (category
`ManagedSettings`).

**iOS and iPadOS:** the MDM sends the keys as the app's managed configuration
(the "App Configuration" of the app's assignment; the system stores it under
`com.apple.configuration.managed`). Only an MDM that installed or took over
the app can send it. For example:

```xml
<dict>
  <key>serverUrl</key><string>https://connect.aloqaili.xyz</string>
  <key>organizationId</key><string>acme</string>
  <key>lockOrganization</key><true/>
  <key>loginHint</key><string>$EMAIL</string>
  <key>allowSignOut</key><false/>
  <key>alwaysOn</key><true/>
</dict>
```

**macOS:** a profile with a custom settings payload
(`com.apple.ManagedClient.preferences`; "Application & Custom Settings" or
"Preference file" in most MDMs) for the domain **`sa.drivetek.connect`**
with the same keys. The app reads them where the payload forces them; a forced
key wins over the same key in a `com.apple.configuration.managed` dictionary.

**Without an MDM**, to try it: in the iOS simulator,
`xcrun simctl spawn booted defaults write sa.drivetek.connect.ios com.apple.configuration.managed -dict serverUrl https://connect.aloqaili.xyz alwaysOn -bool true`;
on a Mac, install a `.mobileconfig` with the custom settings payload (System
Settings → General → Device Management). A plain `defaults write` on the Mac
isn't forced, so the app ignores it.

### VPN profile from the MDM

The MDM can also install the VPN configuration itself, with a VPN payload
(`com.apple.vpn.managed`) for the app's tunnel. Its on-demand rules then
decide when the tunnel runs, and with `OnDemandUserOverrideDisabled` the user
can't turn it off in Settings. The app finds it among its configurations and
uses it in place of its own (`TunnelManager.isMDMConfiguration`), but only
when the payload's `VendorConfig` has **`managed`** set to true or carries the
key set (a `serverUrl`). Without either the app takes it for one it created
and tries to change it. The app reads its settings from the managed
configuration, not from `VendorConfig`.

iOS and iPadOS:

```xml
<dict>
  <key>PayloadType</key><string>com.apple.vpn.managed</string>
  <key>PayloadIdentifier</key><string>com.example.vpn.drivetek-connect</string>
  <key>PayloadUUID</key><string><!-- a new UUID --></string>
  <key>PayloadVersion</key><integer>1</integer>
  <key>UserDefinedName</key><string>Drivetek Connect</string>
  <key>VPNType</key><string>VPN</string>
  <key>VPNSubType</key><string>sa.drivetek.connect.ios</string>
  <key>VPN</key>
  <dict>
    <key>RemoteAddress</key><string>connect.aloqaili.xyz</string>
    <key>AuthenticationMethod</key><string>Password</string>
    <key>ProviderBundleIdentifier</key><string>sa.drivetek.connect.ios.PacketTunnel</string>
    <key>ProviderType</key><string>packet-tunnel</string>
    <key>OnDemandEnabled</key><integer>1</integer>
    <key>OnDemandRules</key>
    <array><dict><key>Action</key><string>Connect</string></dict></array>
    <key>OnDemandUserOverrideDisabled</key><true/>
  </dict>
  <key>VendorConfig</key>
  <dict><key>managed</key><true/></dict>
</dict>
```

macOS: the same, with `VPNSubType` `sa.drivetek.connect`,
`ProviderBundleIdentifier` `sa.drivetek.connect.PacketTunnel` and
`ProviderDesignatedRequirement`
`anchor apple generic and identifier "sa.drivetek.connect.PacketTunnel" and certificate leaf[subject.OU] = "8747CCQ38T"`.
Add a system extension policy (`com.apple.system-extension-policy`) that
allows team `8747CCQ38T`'s `sa.drivetek.connect.PacketTunnel` as a network
extension, so the user isn't asked to approve it.

How it works:

- The app never saves to that configuration: it can't, and the profile owns
  its on-demand rules. Settings shows "Connect Automatically On" as set by the
  organization, and Disconnect only stops the tunnel, which the rules may
  start again.
- A start the profile makes (its on-demand rules, or the VPN switch in
  Settings) carries no credentials, so the tunnel keeps the start config the
  app last connected with (`StoredStartConfig` in `PacketTunnelProvider.swift`:
  a file only the extension can read, protected until the first unlock on
  iOS). The app's own configurations keep theirs in the configuration, as
  before.
- So after the user signs in, the app starts the tunnel once when the profile
  turns on-demand on (or `alwaysOn` is set), and again when the app opens if
  it isn't running. Until then the profile's starts fail.
- While the tunnel runs, the app sends it the current start config whenever
  it would have saved one (org switch, exit node, launch), and has it forget
  the config before logging out or switching accounts.

What it doesn't do yet:

- Without the MDM's VPN profile, a user can still press Disconnect with
  `alwaysOn`; opening the app, a launch or a sign-in connects again.
- Before onboarding (or the MDM) has added the VPN configuration, `alwaysOn`
  waits rather than asking for it, so the first connection follows onboarding.
- A tunnel that isn't running can't be told to forget its start config, so
  after logging out while disconnected, the profile's next start tries the old
  session, which the server has revoked, and fails.
- Accounts signed in before the device was managed stay, even on another
  server; only new sign-ins are held to a locked `serverUrl`.
- The device still signs in as a user with device login: an enrollment key
  marks a device as installed through the organization's channel and can
  approve it, but it doesn't sign anyone in.
- Not yet tried with a real MDM. It assumes the system lists the
  profile-installed configuration among the app's own and doesn't let the app
  change it; check both on a device.

## Build on terra

Needs Xcode with the iOS SDK, Go, and the team signed in under Xcode →
Settings → Accounts. Xcode's automatic signing creates the four explicit App
IDs, the App Group and their development profiles; the iPhone must be
registered on the team.

```sh
make build              # Go tunnel library: iOS arm64 archive, and the macOS one that writes libdrivetekconnect.h
xcodebuild -project DrivetekConnect.xcodeproj -scheme DrivetekConnectiOS \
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

## Build on GitHub, install from terra

`.github/workflows/drivetek-ios-release.yml` runs on a `dtc-ios-X.Y` tag (or by
hand with an existing tag) on GitHub's `xcode-27` runner with its newest Xcode:
`make build-ios`, an archive of `DrivetekConnectiOS` with `MARKETING_VERSION=X.Y` and build number
`X·1000000 + Y·10000` (plus the manual run's "extra build"), and a
development-signed `Drivetek_Connect-X.Y.ipa` on the GitHub release for the tag.
A manual dry run builds the branch it runs from (the tag only sets the version
and needn't exist), keeps the IPA as an artifact of the run and publishes
nothing.

### TestFlight

With the repository variable `IOS_TESTFLIGHT` set to `true`, a release also
exports the archive for App Store Connect and uploads it. The team's internal
testers (up to 100 App Store Connect users) install it with the TestFlight
app on any iPhone, without registering the device; internal testing has no
review. An external group (testers by email or a public link) gets a build
only after Beta App Review, where guideline 5.4 (VPN apps only from
developers enrolled as an organization) applies.

- Through 1.7 build 1070001 the upload was marked internal-only
  (`testFlightInternalTestingOnly`), which App Store Connect records as the
  build's `INTERNAL_ONLY` audience: such a build can never join an external
  group. From 1070002 builds go up without it, for an external group.

- Xcode's automatic signing makes the cloud-managed Apple Distribution
  certificate and the App Store profiles for the app and its three extensions.
  That needs `APPSTORE_API_KEY_P8_B64` to be a key with the Admin role (or App
  Manager with access to cloud-managed distribution certificates).
- The App Store Connect app record for `sa.drivetek.connect.ios` must exist;
  only the web UI can create it.
- An internal testing group with "access to all builds" gets each build once
  it is processed.
- `ITSAppUsesNonExemptEncryption` is `false` in the app's and the tunnel's
  Info.plist (as upstream ships it), so builds don't wait on the export
  compliance question.
- The upload runs before the GitHub release: a failed upload publishes nothing
  and revokes the run's development certificate like any failed run.
- xcodebuild says "Upload succeeded" as soon as Apple has the file, and
  processing can still reject it (1.7's build 1070000 failed with error
  90129 while its run passed). So the step then waits, up to 45 minutes, for
  App Store Connect to process the build (`scripts/drivetek-asc.py
  wait-upload`): Apple's errors fail the run, and if processing is still
  going at 45 minutes the run warns and the step summary says so.
- "What to Test" for each build comes from `release-notes/ios-X.Y.md`
  (Markdown list items become bullets; at most 4000 characters), set by
  `scripts/drivetek-asc.py whats-new` once the build is processed. Commit it
  before tagging: the run reads the tag's copy. Without it the run warns and
  the field stays empty; the app's description and the feedback email
  (t1nk33r@outlook.com since 17 Dec 2026) are set once in App Store Connect.
- Turn it on: `gh variable set IOS_TESTFLIGHT -R drivetek-sa/drivetek-connect-apple --body true`.

```sh
git tag dtc-ios-1.0 && git push origin dtc-ios-1.0
gh workflow run drivetek-ios-release.yml -R drivetek-sa/drivetek-connect-apple \
  --ref drivetek -f tag=dtc-ios-1.0 -f dry_run=true
```

It signs as Xcode on a Mac signed in to team `8747CCQ38T` does, with automatic
signing, but authenticated by the App Store Connect API key in
`APPSTORE_API_KEY_P8_B64` (the macOS release's): Xcode creates a development
certificate ("Created via API") and the development profiles through the API.
The IPA installs only on the iPhones registered on the team when it was built.
The run checks that the app and its extensions carry the App Group and the
tunnel its Network Extension entitlement, and reports how many devices the
profile lists. `scripts/drivetek-asc.py check-key` stops it first when the key
cannot manage certificates.

A revoked development certificate stops the apps it signed from launching. So
the newest three published builds' certificates stay: publishing a build
revokes earlier builds' certificates beyond those three (`--keep`, default 3),
and a dry run or a failed run revokes the one it created
(`drivetek-asc.py revoke-dev-certs`, which only ever touches development
certificates named "Created via API"). A release's certificate is therefore
revoked when the third release after it is published: 1.8's stays through 1.9
and 1.10 and goes when 1.11 is published.

Install it on Venus with Xcode's `devicectl`, on terra (plain ssh is enough, as
nothing is signed there; Venus must be paired with terra and on USB or the same
Wi-Fi):

```sh
ssh terra-pg 'bash -s dtc-ios-1.0' < scripts/terra-install-ipa.sh
```

`scripts/terra-install-ipa.sh` also takes a local `.ipa` (a dry run's
artifact) and ends with a `RESULT status=…` line, as `terra-deploy.sh` does.

From April 2027 App Store Connect takes only builds made with the iOS 27 SDK
or later (the warning on the first TestFlight upload, 16 Dec 2026), so the
release runs on `xcode-27` (Apple silicon, macOS 27, Xcode 27.x). The run
picks the newest Xcode by its version, not its folder name: that image
installs 27.0 as `Xcode_27.app`. `macos-latest` and `macos-15-intel` stay as
manual choices for when no `xcode-27` runner is free, but they have only
Xcode 26: their builds install from the IPA, TestFlight rejects them from
April 2027, and the run warns. With an SDK older than iOS 27.1 the run also
defines `NO_ARRANGEMENT_VIEW`, as test.yml and the xtool build do. The app
built cleanly against the iOS 27.3 SDK on terra (Xcode 27.3, 17 Dec 2026).

## Build on Linux (luna)

`omarchy-xtool/` is an [xtool](https://github.com/xtool-org/xtool) package
for the app, the tunnel and the Live Activity, made with omarchy-apple-dev's
`tools/xcodeproj2xtool.py` and then edited by hand. It has no share
extension, so an xtool build has no Drop in the share sheet:

- a `DrivetekConnectGo` C target links `DrivetekConnectGo/libdrivetekconnect_ios_arm64.a` and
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
xtool install omarchy-xtool/xtool/DrivetekConnectiOS.app
```

`build-device.sh` answers the Makefile's `xcrun` from the Darwin SDK, runs
`ship.sh --device 8747CCQ38T`, and recompiles the app's root `Assets.car` from
the asset catalog and the icon together, as Xcode does. `xtool install`
registers the App IDs with their App Group and Network Extension capabilities,
makes development profiles, signs and installs.

## macOS

**Released, not yet run.** `dtc-mac-0.15.0` (12 Dec 2026) is the first build:
release run 49007770820 on a `macos-15-intel` runner (no Apple silicon runner
was free), Developer ID signed, app and DMG notarized ("Accepted") and stapled,
`Drivetek_Connect-0.15.0.dmg` on the GitHub release and in the appcast. Not yet
installed on a Mac, so the system extension, the tunnel and Sparkle updates are
untested.

The `DrivetekConnect` scheme builds a menu-bar app `sa.drivetek.connect` that
embeds the system extension `sa.drivetek.connect.PacketTunnel`
(`packet-tunnel-provider-systemextension`) and the share extension
`sa.drivetek.connect.Share` (sandboxed, Drop in the Share menu), App Groups
`group.sa.drivetek.connect` (app and tunnel) and
`8747CCQ38T.sa.drivetek.connect` (app and share extension), team `8747CCQ38T`, signed Developer ID with
manual profiles named `Drivetek Connect Developer ID`,
`Drivetek Connect Tunnel Developer ID` and
`Drivetek Connect Share Developer ID`.

What changed for macOS:

- `CFBundleName` and `CFBundleDisplayName` are "Drivetek Connect" (menu bar,
  Login Items, the system-extension and VPN prompts, Sparkle's dialogs). The
  extension's usage description names Drivetek Connect.
- Window, menu, onboarding and settings text that means the app now says
  Drivetek Connect: "Drivetek Connect Setup", "Quit Drivetek Connect",
  "Welcome to Drivetek Connect", the login-item and VPN/extension prompts, and
  the CLI installer's administrator prompt ("Drivetek Connect wants to install
  the Drivetek Connect CLI.").
- The menu-bar icon (normal, dimmed, three loading frames) and the onboarding
  "look for this icon" picture are the monochrome Drivetek D from the iOS
  control symbol; the onboarding screenshots of the extension and VPN prompts
  show Drivetek Connect, its icon and `sa.drivetek.connect.PacketTunnel`.
- About (Settings) and the menu's More section link the source:
  "Source (AGPL-3.0)" → this fork; About carries the AGPL notices and
  Documentation opens this file.
- `DrivetekConnect_Installer.dmgcanvas` (DMG Canvas, not used by CI) has the D
  volume icon, volume name "Drivetek Connect", team `8747CCQ38T`, and no
  longer carries Fossorial's Apple ID or signing identity.
- Xcode names the product `DrivetekConnect.app` (the target's name); the
  release workflow renames the exported bundle to `Drivetek Connect.app`,
  which leaves its signature intact.

### Updates (Sparkle)

The app checks `https://drivetek-sa.github.io/drivetek-connect-apple/mac-client/appcast.xml`
(GitHub Pages from the `gh-pages` branch, root) and accepts only archives
signed with the Drivetek EdDSA key, never upstream's:

- `SUPublicEDKey` = `/9UPiULUgQjCoRH8yR2qdTrZTHLS0p1vSldfEu60xKQ=`
- private key: `~/.config/drivetek-connect/sparkle_ed25519.key` on luna
  (base64 of the 32-byte Ed25519 seed, the format `sign_update --ed-key-file`
  reads), and repository secret `SPARKLE_ED_PRIVATE_KEY`. Losing it means
  shipping a release with a new public key that existing installs reject, so
  keep the file with the Android keystore backups.

`gh-pages` holds an empty feed until the first release, so "Check for
Updates" reports up to date rather than an error.

### Versions (macOS and iOS)

`MARKETING_VERSION` is the Drivetek Connect version all the Drivetek apps
share and release together (`1.0`, `1.1`…). `DRIVETEK_UPSTREAM_VERSION` is the
upstream release each platform is rebased on (macOS `0.16.2`, iOS `0.15.1`;
upstream tags `mac-X.Y.Z`, `ios-X.Y.Z`); Info.plist carries it as
`DrivetekUpstreamVersion`, the About screens show "1.0 - 0.16.2", and olm
reports it to the server (the user agent carries the Drivetek version). Build number
`X·1000000 + Y·10000` (`1000000` for 1.0); an extra iOS test build of the same
version adds 1, 2… Set both upstream versions when taking an upstream release,
and in `omarchy-xtool/*.plist`, which have no build settings. Until 13 Dec
2026 the Mac was released as `dtc-mac-X.Y.Z` (last `0.15.1`, build 150199)
and iOS builds were numbered 30–33.

### Releases

`.github/workflows/drivetek-macos-release.yml` runs on a `dtc-mac-X.Y` tag
(or by hand with an existing tag) on `macos-latest`: `make build`, archive of
the `DrivetekConnect` scheme with `MARKETING_VERSION=X.Y` and build number
`X·1000000 + Y·10000`, Developer ID export, notarization of the app and of the
DMG, Sparkle signature, a GitHub release "Drivetek Connect X.Y - <upstream>"
with `Drivetek_Connect-X.Y.dmg` (and `Drivetek_Connect-X.Y.pkg` when the
installer certificate is set, below), and the new item in `mac-client/appcast.xml`
on `gh-pages` (`scripts/drivetek-appcast.py`). A manual run with "publish to
the update channel" off makes a prerelease and leaves the appcast alone. It stops at the first step
if a secret is missing, since an unsigned system-extension app cannot run.

Before tagging, commit `release-notes/mac-X.Y.md`, a short Markdown list of
what changed ("- " items, `**bold**`, `` `code` ``). It heads the GitHub release, and the
appcast item carries it as HTML in `<description>`, which Sparkle shows in the
update prompt. A release to the update channel stops without it. Until 1.7 the
appcast had only a link to the GitHub release, so the prompt showed no changes.

After an update the new app replaces the packet tunnel system extension at
launch, which stops the tunnel the old one ran. `TunnelManager` notes whether
the tunnel was up before that refresh and, when the extension really changed
version, connects again once the old tunnel is down and the account has loaded
(`reconnectAfterExtensionReplacement`). Quitting from the menu disconnects
first, so an update installed on quit doesn't reconnect.

```sh
git tag dtc-mac-1.0 && git push origin dtc-mac-1.0
```

When GitHub has no Apple silicon runner free (a run fails with "The job was not
acquired by Runner of type hosted"), build the same tag on an Intel runner. The
Go library and the app are universal (arm64 and x86_64) on either:

```sh
gh workflow run drivetek-macos-release.yml -R drivetek-sa/drivetek-connect-apple \
  --ref drivetek -f tag=dtc-mac-1.0 -f runner=macos-15-intel
```

Secrets it needs besides `SPARKLE_ED_PRIVATE_KEY` (set):

| Secret | What it is and where it comes from |
|---|---|
| `MACOS_DEVELOPER_ID_P12_B64` | The "Developer ID Application: … (8747CCQ38T)" certificate **with its private key**. On terra, Keychain Access → My Certificates → right-click → Export… as `.p12` with a password (create the certificate first in Xcode → Settings → Accounts → Manage Certificates if it is missing; only the team's Account Holder can). `base64 -i DeveloperID.p12 \| pbcopy` |
| `MACOS_DEVELOPER_ID_P12_PASSWORD` | The password chosen for that export |
| `MACOS_PROFILE_APP_B64` | Developer ID provisioning profile for `sa.drivetek.connect` with the Network Extension (packet tunnel), System Extension and App Groups (`group.sa.drivetek.connect`) capabilities. developer.apple.com → Profiles → + → Developer ID; download and `base64 -i file.provisionprofile` |
| `MACOS_PROFILE_EXT_B64` | The same for `sa.drivetek.connect.PacketTunnel` (Network Extension, App Groups) |
| `MACOS_PROFILE_SHARE_B64` | The same for `sa.drivetek.connect.Share`, the share extension (App Groups, no group picked: it uses the team-prefixed `8747CCQ38T.sa.drivetek.connect`). App ID and profile ("Drivetek Connect Share Developer ID", Developer ID G2 certificate) were made with the App Store Connect API on 16 Dec 2026; registering an App ID needs a key with the Admin role |
| `APPSTORE_API_KEY_P8_B64` | App Store Connect → Users and Access → Integrations → Team Keys → + (role Developer is enough for notarization; the iOS build workflow needs one that may manage certificates); `base64 -i AuthKey_XXXX.p8`. The key downloads once only |
| `APPSTORE_API_KEY_ID` | That key's ID |
| `APPSTORE_API_ISSUER_ID` | The Issuer ID shown above the keys |
| `MACOS_DEVELOPER_ID_INSTALLER_P12_B64` | Optional: the "Developer ID Installer: … (8747CCQ38T)" certificate with its private key, which signs the installer package. A separate certificate from Developer ID Application; only the team's Account Holder can create it (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Installer, or developer.apple.com → Certificates). Export it from Keychain Access as `.p12`, as above. Without it (and its password) the release has no `.pkg` and the run says so |
| `MACOS_DEVELOPER_ID_INSTALLER_P12_PASSWORD` | The password chosen for that export |

Set each with `gh secret set NAME -R drivetek-sa/drivetek-connect-apple < file`
(or paste at the prompt). The profiles may have any name: the workflow reads
it from the profile and points the project at it.

### Installer package (MDM)

MDMs (Jamf, Kandji, Intune, Mosyle, …) install a signed installer package,
not a DMG, so the release also builds `Drivetek_Connect-X.Y.pkg` once
`MACOS_DEVELOPER_ID_INSTALLER_P12_B64` and its password are set:

- a product archive (`productbuild`) holding one component package
  (`pkgbuild`, identifier `sa.drivetek.connect.pkg`, version the build
  number), signed with the Developer ID Installer identity, notarized and
  stapled; the run checks it with `pkgutil --check-signature` and
  `spctl --assess --type install`;
- the same notarized app as the DMG, always installed to `/Applications`:
  the component isn't relocatable, so an update lands there even if a copy
  was moved elsewhere;
- a postinstall script (`scripts/drivetek-pkg-postinstall.sh`) that opens the
  app once, in the background, for the user signed in at the console, so it
  asks for its system extension at once (the MDM's system extension policy
  approves it). With no one signed in, on another volume or with the app
  already running it does nothing; it never fails the install.

Sparkle still updates from the DMG. On MDM-managed Macs the MDM ships each
new package instead; the managed setting `autoUpdate` = `off` (from the
managed-devices branch, PR #2) turns the app's own updates off. The package and the app are not tested with an MDM
yet.

## Taking a new upstream release

```sh
git fetch upstream
git checkout main && git merge --ff-only upstream/main && git push origin main
git checkout drivetek && git rebase main
```
