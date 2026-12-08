# Signed TestFlight path

This is the release path for the app **and** its share extension. The checked-in
identity is already a real reverse-DNS namespace, not a placeholder:

| Item | Value |
| --- | --- |
| App bundle ID | `com.oliverdoesshid.audiototab` |
| Share extension bundle ID | `com.oliverdoesshid.audiototab.share` |
| App Group | `group.com.oliverdoesshid.audiototab` |
| iCloud container | `iCloud.com.oliverdoesshid.audiototab` |
| URL scheme (normal app) | `audiototab` |
| URL scheme (Sideload app) | `audiototabsideload` |
| Minimum iOS | 17.0 |
| Team | not checked in; select your own in Xcode |

The IDs must be unique in your Apple Developer account. If one is already taken,
change the namespace everywhere and keep the extension ID prefixed by the app ID:

- `project.yml`
- `AudioToTab.xcodeproj/project.pbxproj`
- `Config/AudioToTab.entitlements`
- `Config/AudioToTabShare.entitlements`
- `Config/AudioToTab-Info.plist` (`CFBundleURLName`)
- `Config/AudioToTab-Sideload-Info.plist` (`CFBundleURLName` and URL scheme)
- `Shared/ShareInbox.swift` (`appGroup`)
- `AudioToTab/Community/CommunityService.swift` (`containerIdentifier`)
- `tools/check-project.mjs` (`APP_BUNDLE_ID`, `EXT_BUNDLE_ID`, `APP_GROUP`, `CLOUD_CONTAINER`)
- the identity table above, `README.md`, and `docs/DEVICE-SMOKE.md`

`bun tools/check-project.mjs` fails if an example bundle-id placeholder, a mismatched App
Group, an invalid icon, or a missing privacy/export-compliance declaration comes back.

## 1. Prerequisites

- A paid Apple Developer Program membership. App Groups and TestFlight are not
  available on a free personal team. The extension target can compile, but its
  App Group hand-off cannot be signed without the paid program.
- Xcode 16 or newer, signed in to the developer account under **Xcode → Settings →
  Accounts**.
- Access to App Store Connect as Account Holder, Admin, App Manager, or Developer.
- An iPhone running iOS 17 or newer for the smoke pass. A Mac is required for the
  signed archive.

## 2. Register the App IDs and App Group

In [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/identifiers/list):

1. Create an explicit App ID for `com.oliverdoesshid.audiototab`.
2. Create an explicit App ID for `com.oliverdoesshid.audiototab.share`. It must be
   prefixed by the app's bundle ID.
3. Create an App Group named `group.com.oliverdoesshid.audiototab`.
4. Add the **App Groups** capability to both App IDs and assign that group to both.
5. Create an iCloud container named `iCloud.com.oliverdoesshid.audiototab` and add
   the **iCloud → CloudKit** capability to the app App ID. The extension does not
   need iCloud. Follow [COMMUNITY.md](COMMUNITY.md) for the `CommunityTab` public
   schema and the production deployment step.
6. Do not add capabilities the app does not use. Microphone usage is described in
   the Info.plist; it is not an App ID capability.

The group id is the contract between the two targets. `ShareInbox.appGroup`, both
entitlements files, and the two App IDs must all agree. A mismatch usually appears as
`containerURL(forSecurityApplicationGroupIdentifier:)` returning `nil`, which the
extension reports as "The shared container isn't available." The iCloud container must
match `CommunityService.containerIdentifier`, the app entitlements, and `project.yml`.

## 3. Sign both targets in Xcode

Open `AudioToTab.xcodeproj`, select the project, then each target:

1. **Signing & Capabilities → Team**: select the same team for `AudioToTab` and
   `AudioToTabShare`.
2. Leave **Automatically manage signing** on. The project already uses
   `CODE_SIGN_STYLE = Automatic`.
3. Confirm the bundle identifiers match the table above. Xcode may write
   `DEVELOPMENT_TEAM` into the project when you select a team; a team ID is not a
   secret, but decide whether you want to commit it.
4. Confirm **App Groups** lists `group.com.oliverdoesshid.audiototab` on both targets.
5. On the app target only, confirm **iCloud** is enabled and uses the
   `iCloud.com.oliverdoesshid.audiototab` container. The extension keeps App Groups
   only.
6. Confirm the extension is embedded:
   `AudioToTab → Build Phases → Embed Foundation Extensions` contains
   `AudioToTabShare.appex`, and the app target depends on the extension target.
7. Let Xcode create or refresh the provisioning profiles. If a profile is stale, use
   **Xcode → Settings → Accounts → Download Manual Profiles**, then clean the build
   folder.

Do not switch either target to manual signing unless you are deliberately managing
profiles. Do not give the extension a different team.

## 4. Create the App Store Connect record

In [App Store Connect](https://appstoreconnect.apple.com/) → **Apps** → **+** → **New App**:

- Platform: iOS
- Name: **Audio to Tab** (or your available App Store name)
- Primary language: your choice
- Bundle ID: `com.oliverdoesshid.audiototab` — the App ID must already exist
- SKU: a stable internal identifier, e.g. `audio-to-tab-1`
- User access: full access or limited as appropriate

Before external testing or App Store submission, also fill in:

- App Privacy: this build collects no data, has no tracking, and performs audio
  analysis on-device. The checked-in `PrivacyInfo.xcprivacy` declares no tracking,
  no collected data, and the file-metadata reason `C617.1`.
- A privacy policy URL in App Store information. A public policy is required for App
  Store distribution and should be available before external testing.
- Support URL and marketing information when App Store Connect asks for them.

## 5. Version, archive, and upload

1. Set `MARKETING_VERSION` (for example `1.0`) and increment
   `CURRENT_PROJECT_VERSION` for every upload. Both targets currently use `1`; the
   extension must keep the same marketing version and build number as the app.
2. In Xcode, select **Any iOS Device (arm64)**, not a simulator.
3. **Product → Archive**. If Xcode asks for a scheme, create one with the Archive
   action set to Release.
4. In **Organizer → Archives**, select the build and click **Validate App**.
5. **Distribute App → App Store Connect → Upload**. Include app symbols. Let Xcode
   manage the build number if you prefer.
6. The app Info.plist sets `ITSAppUsesNonExemptEncryption` to `NO`. That is correct for
   this code: it uses Apple's standard HTTPS/CloudKit protection and no custom
   cryptography. If you add custom encryption later, revisit the declaration rather
   than leaving it false.

The archive contains the app, the embedded `.appex`, the app icon, and the privacy
manifests. An upload missing the extension, the icon, a required-reason declaration, or
a matching appex version is rejected during processing, not during the local build.

Before uploading, inspect the archive rather than trusting the project file. In Terminal
on the Mac that made it:

```sh
ARCHIVE=$(find "$HOME/Library/Developer/Xcode/Archives" -name 'AudioToTab.xcarchive' -print | sort | tail -1)
APP="$ARCHIVE/Products/Applications/AudioToTab.app"
EXT="$APP/PlugIns/AudioToTabShare.appex"

find "$ARCHIVE/Products/Applications" -name PrivacyInfo.xcprivacy -print
find "$APP/PlugIns" -maxdepth 1 -name '*.appex' -print
plutil -p "$APP/Info.plist" | grep -E 'CFBundleIdentifier|ITSAppUsesNonExemptEncryption'
plutil -p "$EXT/Info.plist" | grep -E 'CFBundleIdentifier|CFBundleShortVersionString|CFBundleVersion'
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -A2 application-groups
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -A3 -E 'icloud-container-identifiers|icloud-services|icloud-container-environment'
codesign -d --entitlements :- "$EXT" 2>/dev/null | grep -A2 application-groups
```

`find` must print one `PrivacyInfo.xcprivacy` under `AudioToTab.app` and one under the
`.appex`; the app `plutil` output must show the app bundle ID and
`ITSAppUsesNonExemptEncryption => 0`; the extension output must show
`com.oliverdoesshid.audiototab.share` and the same version/build; both `codesign`
commands must print `group.com.oliverdoesshid.audiototab`; and the app entitlement output
must show the `iCloud.com.oliverdoesshid.audiototab` container, `CloudKit`, and
`Production` as its container environment. If any of those are missing, fix target
membership, versioning, or signing and archive again before uploading.

This inspection is a macOS step and is not run by CI.

## 6. Process and distribute in TestFlight

1. Open **App Store Connect → TestFlight**. Wait for the build to finish processing.
2. If the build is marked **Missing Compliance**, answer the export-compliance
   questions. With the Info.plist key present this should not appear.
3. **Internal testing**: create an internal group and add up to 100 App Store Connect
   users. Internal builds do not go through Beta App Review. Add the build to the
   group.
4. **External testing**: create an external group, add test information (what to test,
   feedback email, contact), and submit the build for Beta App Review. External testing
   supports up to 10,000 testers through email or a public link. A public privacy policy
   should already be available.
5. Testers install the **TestFlight** app, accept the invitation, and install the build.
   Builds remain testable for 90 days.
6. Launch the app once after installing so iOS registers the share extension. The
   extension appears in the share sheet for audio files after that.

## 7. Release checks before archiving

Run these from the repository root:

```sh
bun tools/validate.mjs
bun tools/check-project.mjs
bun tools/check-gitignore.mjs
bun tools/roundtrip/bench.mjs --self-test
```

`check-project.mjs` is structural. It does not replace the signed archive or the
device pass in [DEVICE-SMOKE.md](DEVICE-SMOKE.md).

## 8. Troubleshooting

| Symptom | Check |
| --- | --- |
| `No profiles for '…' were found` | Same team on both targets; App IDs exist; automatic signing on; refresh profiles. |
| `Provisioning profile doesn't include the App Groups entitlement` | App Group assigned to **both** App IDs; both entitlements list it; regenerate profiles. |
| Share extension missing from the share sheet | App installed and launched once; extension embedded in the app; same team; reinstall the app. |
| `The shared container isn't available` | Entitlement group, `ShareInbox.appGroup`, and App Group record must be byte-for-byte identical. |
| Upload rejected with `ITMS-91053` | Required-reason API declaration missing. Both `PrivacyInfo.xcprivacy` files must ship; the file-metadata reason is `C617.1`. |
| Invalid app icon / alpha channel | `AppIcon-1024.png` must stay 1024×1024 RGB PNG; `Contents.json` must name it. |
| Build stuck on “Processing” | Wait; check App Store Connect email and the build's processing log. Re-upload only with a new build number. |
| Build is “Missing Compliance” | Answer TestFlight export compliance, or confirm `ITSAppUsesNonExemptEncryption` survived into the built Info.plist. |
| External testers see “Beta App Review” | Expected. Internal testers do not require review; external builds do. |
| Free team cannot sign | App Groups/TestFlight require the paid program. This is not an Xcode bug. |

## What is intentionally not automated

CI builds the simulator without signing, so it cannot prove the portal records,
profiles, archive, or upload. The signed archive and the device smoke checklist are the
manual release gate.
