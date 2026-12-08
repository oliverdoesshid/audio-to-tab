# Automatic sideload updates

`AudioToTabSideload` is published as a rolling GitHub release together with a
SideStore/AltStore source. SideStore reads that source, downloads the newest
IPA, re-signs it with the phone's own Apple ID, and installs it — so updates
arrive on the phone without a Mac, Xcode, or a signed archive.

- Source URL (stable across builds):
  `https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/appcast.json`
- IPA: `https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/AudioToTabSideload.ipa`

## Add the source

1. Install [SideStore](https://sidestore.io) and finish its one-time setup (the
   pairing file and StosVPN). That setup needs a computer once.
2. In SideStore, open **Sources**, tap **+**, and paste the source URL above.
3. Install **Audio to Tab** from that source. SideStore signs it with your Apple
   ID at install time.
4. Later builds appear as an update on the same entry. SideStore refreshes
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

## How the build is produced

`.github/workflows/sideload-ipa.yml` runs on `main` and on `ci/sideload-*`
branches whenever app sources change, and on demand. It:

1. resolves the `ytdlp-apple` package and builds `AudioToTabSideload` for
   `iphoneos` in Release with signing disabled;
2. sets `CURRENT_PROJECT_VERSION` to the workflow run number, so every build is
   newer than the last and SideStore offers it as an update;
3. strips the app's signature and zips `Payload/AudioToTabSideload.app` into an
   `.ipa` (the Python runtime and yt-dlp bundle must be present, or the job
   fails before publishing);
4. generates `appcast.json` from the real version, build number, byte size and
   SHA-256, and replaces both files on the `sideload-latest` release.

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
  --download-url https://github.com/oliverdoesshid/audio-to-tab/releases/download/sideload-latest/AudioToTabSideload.ipa \
  --icon-url https://raw.githubusercontent.com/oliverdoesshid/audio-to-tab/main/AudioToTab/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png \
  --out appcast.json
```

## Limits

- The repository and its release assets must stay public; SideStore cannot
  authenticate to a private repository.
- The IPA is unsigned on purpose. A certificate and provisioning profile must
  never be committed or placed in CI secrets for this path.
- Updating in place requires the installed bundle ID to stay
  `com.oliverdoesshid.audiototab.sideload`. Changing it makes SideStore treat the
  build as a different app.
- A broken build publishes nothing: the release upload happens only after the
  IPA is packaged and the appcast is generated successfully.
