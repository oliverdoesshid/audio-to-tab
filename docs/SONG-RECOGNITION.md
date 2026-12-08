# Song recognition

A finished transcription is named automatically where possible. The pipeline is
deliberately small and local-first: transcribe and save on the device, then ask
ShazamKit to name the saved clip, and use MusicBrainz for the release details and the
Cover Art Archive for the front cover. Every value it produces is editable, and a
correction is never overwritten by a later lookup.

**The tab is on disk before any network call.** A slow catalog, a failed lookup or a
killed app costs the song name, never the transcription. Identification then writes its
result back through the same library record the editor uses, so a machine match and a
manual correction travel the same path.

```
audio file (already decoded for transcription)
  ──▶ tab.json schema 3 written with the filename as its title
  ──▶ Identify with Shazam on an unidentified saved tab reads the library audio
  ──▶ AVAssetReader, 44.1 kHz mono float, first 12 s
  ──▶ SHSignature (one-way, not the file)
  ──▶ SHSession  ──▶ matched title, artist, ISRC, Shazam artwork URL
  ──▶ MusicBrainz search (ISRC first, then title + artist)
  ──▶ Cover Art Archive front-500
  ──▶ SongMetadata + normalized JPEG
  ──▶ library.updateSong, so the card and Recent row update in place
```

## What each stage does

**Signature.** `SongRecognitionService.signature(from:)` reads at most twelve seconds
from the start of the source through `AVAssetReader`, converting to the 44.1 kHz mono
float layout ShazamKit recommends. It appends the samples to an `SHSignatureGenerator`
in chunks rather than loading a long import into memory, and refuses a clip with fewer
than three seconds of audio.

**Match.** A fresh `SHSession` is asked for one result. A match with no title, or a
`noMatch`, is treated as "not identified" rather than an error. A one-shot `SHSession`
match cannot be cancelled — only `SHManagedSession` offers `cancel()` — so the lookup
runs in the background with a watchdog that clears the song card after 25 seconds
instead of waiting for the catalog to answer.

**Existing tabs.** The result card shows **Identify with Shazam** when the open tab has a
saved record, its title still comes from the filename, and the user has not edited it.
The action reads the library's copy of the source audio and runs the same match,
MusicBrainz and cover path. This is how tabs saved before naming existed, and clips
whose first lookup found nothing or failed, get a name without retyping every field.
A successful match is written through `library.updateSong` with
`replacingUserEdit: false`, so the card, tab title and Recent row update in place. A
hand-edited tab hides the action, and a late answer cannot replace a correction.

**Release data.** `MusicMetadataClient` queries MusicBrainz's recording search. If the
match carries an ISRC it searches by ISRC first, waits 1.1 seconds (the API asks for at
most one request per second), and otherwise searches by `recording` and `artist` with
`status:official`, `-secondarytype:live` and `-secondarytype:compilation` so a bootleg
does not supply the cover. Up to 100 recordings are requested in one call, and the
release candidates are ranked by earliest official date, then album over EP over single.

**Cover.** The first three ranked releases are tried against
`coverartarchive.org/release/<id>/front-500`. A release with art also supplies the album
name and date, so the text and image agree. Shazam's own artwork is the fallback when the
archive has no front image for any candidate.

**Normalization.** Every image — downloaded or picked from the photo library — goes
through `SongArtwork.prepare`: read, downscale so the longest side is at most 1400 px,
draw onto an opaque white background, and re-encode as JPEG at quality 0.82. The result
must be at most 8 MB; a source larger than 25 MB is refused before decoding.

## What leaves the device

| Receiver | What it gets | When |
| --- | --- | --- |
| ShazamKit | A one-way acoustic signature of the first 12 s | Every finished clip, and each **Identify with Shazam** tap on a saved tab |
| MusicBrainz | The matched title and artist, or the ISRC | Only after a Shazam match |
| Cover Art Archive | A release identifier, as a URL path | Only after a MusicBrainz hit |

The recording itself is never uploaded, and transcription never makes a request. No
personal identifier, account or device ID is attached. Automatic identification sends
nothing when a clip is never finished, when the phone is offline, or when the user edits
the details by hand; **Identify with Shazam** sends the saved tab's signature only when the
user taps it. Automatic identification starts only after the tab has been written, and
the manual lookup reads the saved copy, so neither can hold up or endanger the
transcription.

The app privacy manifest therefore declares **Audio Data** (not linked, not used for
tracking, app functionality) alongside the public user content that community sharing
already declared.

## Requirements

- **ShazamKit App Service.** Enable it on the app's App ID in the Apple Developer portal
  (Identifiers → the app ID → App Services). No capability, entitlement key or
  Info.plist key is added to the project; the service is what authorises a signed build
  to match against the catalog.
- **A device.** Catalog matching does not work in the Simulator, so recognition is a
  device-only feature. A Simulator run falls back to the filename.
- **Network.** MusicBrainz and the Cover Art Archive are public HTTPS services with no
  key. The app identifies itself with
  `AudioToTab/1.0 (https://github.com/oliverdoesshid/audiototab)`.

## Storage

Song details are part of the saved tab, not a parallel store. `SavedTab` schema 3 adds a
`song: SongMetadata` object (title, artist, album, release date, artwork file name,
source, `isUserEdited`) and keeps the old `title` key as a readable fallback. Decoding:

- **version 1 or 2** — no song object, so the stored title becomes
  `SongMetadata(title:source: .filename)`. Version 1 also defaults capo and transpose to 0.
- **version 3** — the song object is read directly.
- **newer than 3** — refused with `SavedTabError.unsupportedSchema`; the row is not shown
  but its bytes still count toward the library cap.

`TabLibrary.save(...)` validates the song, copies the audio, and only then writes
`tab.json` atomically. A machine-supplied title or credit is first clamped to the
stored limits, so an unusually long filename or catalog credit cannot fail the save;
typed-in values are validated rather than cut.

The name and the cover arrive later through `TabLibrary.updateSong(...)`, which writes
a **new** uniquely named
`artwork-<UUID>.jpg`, commits the manifest, and only then deletes the previous cover — an
interrupted write can never leave the manifest pointing at a half-written image. The
cover file name is treated as a bare file name: a value containing `/`, `\` or a leading
dot is ignored, so a malformed record cannot read outside its own folder.

Recognition never blocks a tab: the result is on screen, and the song card says
*Identifying song…* while the lookup runs. A failed save still shows the result; it
simply has no library record, so the edit pencil is hidden and nothing is identified.

## Corrections

The pencil on the result card opens `SongDetailsEditor`. Saving marks the song
`source: .manual` and `isUserEdited: true`, clears the "no match" explanation, and
renames the tab in place, so the shared text and the MIDI file name follow the new title
without rebuilding the document or interrupting playback. The model is not run again,
the arrangement is preserved, and the source audio is untouched.

The model records the edit before it writes, and `TabLibrary.updateSong` refuses an
automatic match over a record that already says `isUserEdited`. A lookup that was
queued while the sheet was open therefore cannot land on top of the correction. Nothing
about a correction is sent anywhere.

## Failure modes

| Situation | What the user sees |
| --- | --- |
| Clip under 3 s | Filename title; "Keep at least three seconds of audio so the song can be identified." |
| No catalog match | Filename title; "No song match. Try again, or add the details yourself." |
| Offline or catalog error | Filename title; the service's error line on the card |
| Lookup past the 25 s deadline | Filename title and "Song matching took too long."; a match already on its way can still land while the tab stays usable |
| Tab changed or corrected first | The late match is dropped, so a newer tab or your edit wins |
| MusicBrainz has no release | Shazam title and artist, no album or date |
| No front cover anywhere | The placeholder note; the text fields still fill in |
| New import or **New** | All song state is cleared, so the old cover cannot appear on a new tab |

## Limits

| Limit | Value |
| --- | --- |
| Signature window | 12 s (3 s minimum) |
| Recognition deadline | 25 s, then the card stops waiting |
| MusicBrainz page | 100 recordings, one request per second |
| Request timeouts | 6 s search, 5 s cover |
| Covers tried | 2 ranked releases |
| Stored cover | JPEG, longest side 1400 px, 8 MB maximum |
| Photo-library source | 25 MB maximum before decoding |

## Verification status

The schema, migration, validation and wiring are compiled by the macOS CI job: the
tab-arrangement step now compiles `AudioToTab/Song/SongMetadata.swift` with
`SavedTab.swift` and `Tests/TabArrangementTests.swift`, which round-trips a schema 3
record, migrates a schema 1 record, refuses a newer schema, and exercises date
normalization and validation.

`bun tools/check-project.mjs` checks the source wiring: the ShazamKit and MusicBrainz
client, the signature minimum, artwork normalization, the model's recognition state and
deadline, the manual identify action, the card and editor, the Recent thumbnail and artist,
the privacy declaration, and the README/schema documentation.

**Not verified:** ShazamKit itself has never run. Matching requires a signed build on a
device, and the build host has neither. The MusicBrainz and Cover Art Archive query
shapes were exercised by hand against the live services, but the app's own request path,
the signature reader, the background lookup and the whole edit sheet have only been
compiled. Use the N1–N7 rows in [DEVICE-SMOKE.md](DEVICE-SMOKE.md) as the release gate.
