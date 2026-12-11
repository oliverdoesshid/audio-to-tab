# Automatic sideload updates

`AudioToTabSideload` is published as a rolling GitHub release together with a
SideStore/AltStore source. SideStore reads that source, downloads the newest
IPA, re-signs it with the phone's own Apple ID, and installs it — so updates
arrive on the phone without a Mac, Xcode, or a signed archive.

- Source URL (stable across builds):
  `https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/appcast.json`
- The IPA itself is named per build, for example
  `…/releases/download/sideload-latest/AudioToTabSideload-123.ipa`. The source
  always names the current one; older builds stay downloadable.
- Only `main` publishes. A run on a `ci/sideload-*` branch builds and uploads an
  artifact, but it does not change the release.

## One-time setup

Install [SideStore](https://sidestore.io) with its current tools. This setup
needs a computer once.

- On the computer, install [iloader](https://iloader.app). Connect the iPhone
  by USB, open iloader, sign in with your Apple Account, and choose **Install
  SideStore**. iloader installs SideStore and places the pairing file; you do
  not need JitterbugPair.
- On the iPhone, open **Settings ▸ General ▸ VPN & Device Management** and
  trust your Apple Account under **Developer App**. Then open **Settings ▸
  Privacy & Security** and turn on **Developer Mode**; the iPhone restarts.
  [SideStore's install guide](https://docs.sidestore.io/docs/installation/install)
  has the same steps for each iOS version.
- Install **LocalDevVPN** from the
  [App Store](https://apps.apple.com/app/localdevvpn/id6755608044) and tap
  **Connect**. Keep it connected while SideStore installs, updates or refreshes
  apps. Do not use StosVPN.
- Use SideStore **0.7.0-alpha** or newer. Its
  [release notes](https://github.com/SideStore/SideStore/releases/tag/0.7.0-alpha)
  say it fixes the 503 error at sign-in; 0.6.4 and older cannot sign in. Check
  the version in SideStore's settings; if it is 0.6.4 or older, install the
  current release with iloader.
- On **iOS 26.4 or later**, if SideStore shows VPN errors, reinstall SideStore
  with iloader, trust the new install, and connect LocalDevVPN again. SideStore's
  [0.6.3 release note](https://github.com/SideStore/SideStore/releases/tag/0.6.3)
  gives the reinstall step for iOS 26.4 and later.

## Add the source

1. In SideStore, open **Sources**, tap **+**, and paste the source URL above.
2. Install **Audio to Tab** from that source. SideStore signs it with your Apple
   ID at install time.
3. Later builds appear as an update on the same entry. SideStore refreshes
   installed apps on its own schedule; refreshing signs the new build and
   replaces the old one.

AltStore works the same way, but its refresh needs AltServer reachable on the
same network, so it is the wrong choice away from home.

## What is updated, and what is not

This is the **free-account** build, not the TestFlight app:

- It has no App Group and no iCloud/CloudKit entitlements, so a free Apple ID can
  sign it. The share-sheet hand-off and the CloudKit community feed are
  therefore absent; Community uses the Supabase backend in this build.
- The normal `AudioToTab` target cannot be installed this way. Its App Group and
  iCloud entitlements require a paid Apple Developer Program membership, and
  SideStore cannot grant them. Use TestFlight for that target.
- A free signed app expires after 7 days unless SideStore refreshes it. The
  source keeps the *app* current; it does not extend the certificate.

## Expiry reminders and refresh

The sideload build also adds local notices, so the signature can be renewed
before the app stops opening. The phone schedules them; nothing is sent to a
server.

- **Reminders.** Two notices arrive at 9 a.m. local time, two days and one day
  before the embedded profile expires. Each body names the exact expiry, for
  example “The SideStore signature ends 17 Dec 2026 at 14:32…”. The app
  reschedules them each time it becomes active, so a refresh that moves the
  expiry also moves the notices. A 9 a.m. that has already passed is skipped,
  not fired late.
- **Permission.** The first launch asks for notifications, with alerts and
  sound. If permission is off, the Home card says **Expiry reminders are off**
  and offers **Open Settings**. Off means denied, or allowed but silenced in
  every place it could show: banners, the notification centre and the lock
  screen. No visible reminder can arrive while the card says that.
- **Test.** **Send test reminder** sends one notice five seconds later, so
  delivery can be checked without waiting for a warning day. The button becomes
  **Open Settings** while reminders are off.
- **Backup first.** When the card shows a warning, **Back up library** exports
  the saved tabs, with their audio and artwork, to an `.audiotab` file through
  the share sheet. A tab that cannot be read is skipped. Do this before a
  refresh: SideStore replaces the app, and the backup is your copy if the
  install goes wrong.
- **One tap.** **Update in SideStore** (a newer build is published) or
  **Refresh in SideStore** (the build is current, the signature needs renewing)
  opens `sidestore://install?url=…` for the IPA the source names. SideStore
  downloads it, signs it with your Apple ID and installs it over the same
  bundle ID, so the library should stay. If the source names no valid IPA
  link, the button says **Open SideStore** instead and only opens SideStore.

The test button renews nothing; it only proves that a notice can reach this
phone.

## How the build is produced

`.github/workflows/sideload-ipa.yml` runs on `main` and on `ci/sideload-*`
branches whenever a sideload build input changes, and on demand. It:

1. resolves the `ytdlp-apple` package and builds `AudioToTabSideload` for
   `iphoneos` in Release with signing disabled;
2. sets `CURRENT_PROJECT_VERSION` to the higher of the commit count and the
   published build number plus one. The run counter restarts if the workflow is
   renamed or recreated, and the commit count alone can stall after a rebase,
   a history reset or a move to another repository. Reading the published
   source means the number still grows in those cases. The highest per-build
   IPA name in the release is a second floor, so a cached appcast cannot make
   the number repeat a build that already shipped;
3. zips `Payload/AudioToTabSideload.app` into `AudioToTabSideload-<build>.ipa`
   (the Python runtime and yt-dlp bundle must be present, or the job fails
   before packaging);
4. generates `appcast.json` from the real version, build number, byte size and
   SHA-256, and uploads the workflow artifact;
5. on `main`, publishes only from a commit that contains every source change on
   `main`. The number now rises above the published build, so an old commit
   would otherwise ship stale code as an update. A commit that only touches
   files this workflow ignores can still publish. The check runs at the start
   and again immediately before the source moves. A guard refuses a build that
   is not strictly newer than the published one, and fails rather than publish
   blind when the release state or its source cannot be read. It then uploads
   the IPA and downloads that asset to check the packaged size and digest;
6. uploads the source only once the IPA matches, then re-downloads the public
   source and IPA and compares the URL, bundle ID, build number, size and
   digest. Downloads are retried for up to three minutes, because release assets
   can serve a cached copy just after an upload. A wrong IPA is never
   advertised.

The sideload build reads this source on launch. Home shows the installed version
and build, names a newer published build, and reads the embedded signing profile
to show how many days the SideStore signature has left. At 2 days or less the
line turns orange and offers the one-tap SideStore button.

Branch runs stop after packaging: they upload the IPA as a workflow artifact and
leave the release alone, so unmerged code can never be offered as an update.

Sideload runs created before commit `7110b3c` were deleted. Their workflow file
had no tip check, so a rerun could have published stale code. A remaining run
checks only the build inputs its own commit watched; after a package-pin change,
start a new run from the tip instead of rerunning an older one.

If the guard stops publishing because the release lists a source it cannot
read, upload a valid one and rerun the tip:

```sh
gh release upload sideload-latest appcast.json --clobber
```

The source document is validated by `tools/appcast.mjs`, which rejects a
non-HTTPS or non-`.ipa` download URL, a zero size, a malformed digest, or a
version that SideStore would not compare correctly. Run its checks with:

```sh
bun tools/appcast.mjs --self-test
```

Generate a source by hand (the workflow does this automatically):

```sh
bun tools/appcast.mjs \
  --version 1.0 --build 42 --size 12345678 \
  --sha256 <64 hex characters> \
  --download-url https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/AudioToTabSideload-42.ipa \
  --icon-url https://raw.githubusercontent.com/oliverdoesshid/audio-to-tab/main/AudioToTab/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png \
  --out appcast.json
```

## Verify an update on the phone

1. Install the current build from SideStore and note its version in the app.
2. Push a change under `AudioToTab/**` to `main` and wait for **Sideload IPA +
   appcast** to pass. Its summary shows the new build number.
3. In SideStore, refresh **Audio to Tab**. It should download
   `AudioToTabSideload-<new build>.ipa`, sign it and replace the app.
4. Launch the app and confirm the change. If SideStore still shows the old
   build, open the source page and pull to refresh the source itself.

This is the acceptance test for the updater. CI proves the IPA is built,
packaged, published and byte-identical to what the source advertises; it cannot
prove the phone installs it. That remains a device check.

## Limits

- The repository and its release assets must stay public; SideStore cannot
  authenticate to a private repository.
- The IPA is unsigned on purpose. A certificate and provisioning profile must
  never be committed or placed in CI secrets for this path.
- Updating in place requires the installed bundle ID to stay
  `com.oliverdoesshid.audiototab.sideload`. Changing it makes SideStore treat the
  build as a different app.
- Only `main` publishes; branch builds cannot move the release.
- A build that fails to compile, package or generate its source publishes
  nothing. A build that compiles but crashes on launch does publish — CI cannot
  detect that, so run the device check above before trusting a change.
- Old IPA assets are kept. They cost storage, not correctness, and they keep
  older versions available if a new build must be replaced.
