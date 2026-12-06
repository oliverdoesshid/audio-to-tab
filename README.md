# Audio to Tab

Record a riff or drop in an audio file, get a guitar tab. iOS 17+, SwiftUI, and a real
neural network running **entirely on the phone** — the recording is never uploaded.
A finished clip is named with ShazamKit and MusicBrainz, and every detail can be
corrected by hand.

```
microphone or song.mp3  ──▶  AAC/m4a or file, decoded to 22.05 kHz mono
          ──▶  Basic Pitch (Core ML, Neural Engine)
          ──▶  note events
          ──▶  voice: full mix, or one tracked melody line
          ──▶  Viterbi string/fret assignment
          ──▶  ASCII tab + chord sheet + playable audio
```

## What it does

- **Record from the microphone** — the primary way in. A clean solo instrument close to
  the phone is the case the note model handles best, so *Record* sits above everything
  else on the entry screen: meter, timer, then *Stop and transcribe*. The clip is
  written as AAC/m4a and takes exactly the same decode → model → tab path as an
  imported file.
- **Import a track** you already have: pick it from the file picker, or share it straight
  in from another app (the share sheet entry is documented below). The app decodes it to
  22.05 kHz mono locally.
- **Transcribes it on-device** with Spotify's Basic Pitch NMP network, converted to
  Core ML and bundled in the app (270 KB, Apache-2.0).
- **Ships with a sample.** A five-second plucked riff is bundled, so *Try the sample*
  runs the whole path — decode, model, arrangement, tab — on the first build, with no
  file to find first.
- **Lays the notes onto the fretboard.** A Viterbi pass picks string/fret positions
  that keep the hand in one place, avoid string jumps and never double up a string
  inside a chord. Notes outside the neck are dropped rather than faked, and the
  result says exactly how many were dropped and why.
- **Fits a capo and upward transpose.** Choose a capo from 0–12 and raise the whole
  arrangement by up to an octave. Tab frets are measured from the capo; the chord
  strip redraws moveable shapes from the capo instead of pretending an open string
  is still available. The 12/15/17/19-fret setting is the physical neck limit, so a
  capo at 12 leaves only the frets above it. Dropped notes are counted, explained by
  reason, and listed one by one in the result header.
- **Pick a voice for a busy mix.** *Melody* keeps one tracked top line per attack and
  drops the accompaniment, rebuilding the tab from the note events already on screen;
  *Full mix* restores the full arrangement. Switching never runs the model again.
- **Shows tab as tab.** Six monospaced string lines, bar lines on a grid whose
  column width follows the song's own note spacing, chord names above each bar, a
  capo-aware diagram strip, and the current system highlighted while it plays.
- **Hear the source as well as the cover.** The result transport switches between
  the rendered tab and the original recording; the same highlight follows either
  clock, so a wrong note is easy to spot. The seek bar scrubs the active source,
  updates the tab highlight immediately, and resumes playback only when the scrub
  started while playing. At the end, Play replays either source from 0:00.
  Switching sources keeps the playhead and play/pause intent; changing voice or
  fret range stops the tab at 0:00.
- **Plays the cover** with a Karplus–Strong plucked-string synth, and can share the
  tab as plain text or the arranged notes as raw MIDI. The MIDI file uses a fixed
  120 BPM tempo, 480 ticks per quarter, and clip-relative timing with zero offset;
  it is not beat-tracked or quantized.
- **Shares sheets with the community.** A finished tab can be published to a
  public CloudKit feed from **Share to community**; other players can browse it in
  the **Community** screen without a custom account. The public record contains the
  printable tab text, title, display name, note count, creation date, capo,
  transpose, maximum fret, voice and the iCloud identity CloudKit associates with
  the upload. Source audio and raw note events, including the dropped-note MIDI and
  timestamp audit, stay on the device. Community sheets are read-only, the feed
  loads 60 records at a time with **Load more**, and the upload form asks for
  explicit confirmation before publishing.
- **Names the song.** The tab is saved first, with the filename as its title, and
  then the app asks ShazamKit to match a one-way signature of the first twelve
  seconds, looks the match up in MusicBrainz for the artist, album and release date,
  and fetches the front cover from the Cover Art Archive. The result screen shows the cover, title, artist and
  date; every field can be corrected by hand, and a correction is marked as yours
  and is never replaced by a later lookup. A cover chosen from the photo library is
  downscaled and re-encoded as a JPEG before it joins the tab's folder. Matching is
  best effort: a clip shorter than three seconds, a bootleg, or an offline phone
  leaves the filename as the title and the result screen says why. See
  [docs/SONG-RECOGNITION.md](docs/SONG-RECOGNITION.md).
- **Keeps a Recent list.** Every finished tab is saved on-device with a copy of its
  source audio and, when recognition found one, its cover. It survives relaunch, can
  be reopened or deleted from the entry screen, and the library keeps the newest 30
  tabs or 500 MB — whichever comes first. The oldest entry is evicted when a new one
  pushes past either limit. Rows show the cover and artist when they are known.
- **Versions the stored tab.** Each `tab.json` records `schemaVersion: 3`; tabs
  written before the version key are read as version 1. A version 1 or 2 record keeps
  its old title as the song name and opens without an artist or cover; version 1 also
  has no capo and no transpose. A tab written by a newer schema is refused with an
  update message instead of being silently misread. A corrupt record is reported while
  the readable tabs stay visible. Bytes in unreadable or newer-version folders still
  count toward the 500 MB cap.

## Running it

1. `open AudioToTab.xcodeproj` (Xcode 16 or newer — the project uses
   file-system-synchronized groups, `objectVersion = 77`).
2. Set the same Team on **both** targets, `AudioToTab` and `AudioToTabShare`.
   The checked-in signing identity is:
   - app: `com.oliverdoesshid.audiototab`
   - extension: `com.oliverdoesshid.audiototab.share`
   - App Group: `group.com.oliverdoesshid.audiototab`

   Register those App IDs or change every occurrence; the signed path is in
   [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md).
3. Enable **App Groups** on both targets with that group id, and keep it in sync with
   `ShareInbox.appGroup` in `Shared/ShareInbox.swift` and with `Config/*.entitlements`.
   App Groups needs a paid Apple Developer account; on a free team the extension has
   no shared container and signing fails.
4. Enable **iCloud → CloudKit** on the app target with the container
   `iCloud.com.oliverdoesshid.audiototab`. The app target's entitlements already
   declare it. The share extension does not need iCloud. Follow
   [docs/COMMUNITY.md](docs/COMMUNITY.md) to create the container and deploy the
   `CommunityTab` public schema to production before TestFlight.
5. Enable **ShazamKit** on the app's App ID in the Apple Developer portal
   (Identifiers → the app ID → App Services). No capability or entitlement key is
   added to the app; the App Service is what lets a signed build match audio against
   the Shazam catalog. Catalog matching does not work in the Simulator, so song
   naming needs a device.
6. Run on an iPhone or the simulator. A device is recommended: the model is assigned
   to the Neural Engine. The share sheet entry shows up once the extension has been
   installed with the app.
7. The first *Record* asks for microphone access. `INFOPLIST_KEY_NSMicrophoneUsageDescription`
   is set in both configurations, so the prompt appears instead of the system killing
   the app for asking.

No packages or CocoaPods. Transcription and audio analysis stay on the device. Song
identification is the one network path: ShazamKit receives a one-way signature derived
from the clip, then the matched title or ISRC goes to MusicBrainz and the cover to the
Cover Art Archive — the recording itself is never uploaded, and nothing is sent when a
clip is never finished or the phone is offline. Community browsing and publishing use
the public CloudKit database only when the user opens **Community** or chooses **Share
to community**. A paid Apple Developer account is needed for App Groups,
iCloud/CloudKit, and TestFlight, not for a simulator run.

## Signed TestFlight path

The repository uses the real namespace above, but the App IDs still have to exist in
your developer account. [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md) covers registering
both App IDs and the App Group, signing both targets with one team, creating the App
Store Connect record, archiving and uploading, export compliance, and internal versus
external TestFlight. The release gate is
[docs/DEVICE-SMOKE.md](docs/DEVICE-SMOKE.md), a concrete TestFlight checklist with
per-row pass/fail criteria for installation and upgrades, recording, the eight-minute
import boundaries, sharing from Files and Voice Memos, tab synthesis, original
playback, source switching, audio-route changes, and TestFlight distribution.

The 1024px app icon is included, both targets carry privacy manifests declaring the
file-metadata reason they use, and the app Info.plist answers the export-compliance
question. `bun tools/check-project.mjs` guards those pieces before an archive.

If your Xcode is older than 16, regenerate the project instead:

```sh
brew install xcodegen && xcodegen generate
```

## Continuous integration

`.github/workflows/ios-build.yml` builds the app on a macOS runner, so the Swift goes
through a compiler without a Mac in the loop. Four jobs run in parallel:

- **Checked-in project** — builds `AudioToTab.xcodeproj` exactly as committed. This is
the only check that exercises the hand-written `project.pbxproj`: its synchronized
group, the appex embed phase and the target dependency.
- **xcodegen project** — installs xcodegen, regenerates the project from `project.yml`,
prints `xcodebuild -list`, then builds that. This is what keeps the fallback spec
honest.
- **Algorithm checks** — installs Bun 1.4.2 and the one bench dependency, then runs
`tools/validate.mjs`, `tools/check-project.mjs`, `tools/check-gitignore.mjs` and the
bench self-test. These are the same checks documented below, now gated on every CI run
instead of only run locally.
- **Secret history scan** — fetches all history, refuses a shallow checkout, and runs
pinned Gitleaks 8.30.1 against `--all`, failing on a high-confidence secret anywhere in
the history. Its release archive is verified against a pinned SHA-256 before it runs.
The scan uses a workflow-owned config, deletes any repository `.gitleaksignore` before
scanning, and ignores inline `gitleaks:allow` entries so a change cannot suppress its
own findings.

Mark **Algorithm checks** and **Secret history scan** as required in branch protection;
the jobs can fail without that setting, but a merge can still go through. The first name
is kept stable because existing protection rules may already refer to it.

The checked-in job also runs the standalone MIDI timing, tab-arrangement and community
validation tests before building. The two build jobs use `-target AudioToTab` rather
than `-scheme`:
xcodegen does not
generate schemes, and the checked-in project has none either — Xcode creates them per
user in the UI, and they are not committed — so `-scheme` would fail with "does not
contain a scheme named AudioToTab". Both use `-sdk iphonesimulator` with
`IPHONEOS_DEPLOYMENT_TARGET=17.0`, which checks API availability against iOS 17 even
though the runner's SDK is newer, and `CODE_SIGNING_ALLOWED=NO`, so the App Group
entitlement needs no provisioning. Each build job uploads `build.log` when it fails.

Neither build job downloads an iOS 17 simulator runtime: the app is compiled for the
simulator with a 17.0 floor, not run on a 17.x device image. The workflow builds on every
push to `main`, on pull requests, and manually. The repository is at
[github.com/oliverdoesshid/audio-to-tab](https://github.com/oliverdoesshid/audio-to-tab);
the first push (run 47590007794) built both project variants successfully.

## Recording

*Record* is the first card on the entry screen, and the one the app is built around: put
the phone in front of a solo instrument and play. `Recorder` opens an `.record` audio
session, asks for the microphone once, and writes a 44.1 kHz mono AAC/m4a file into a
fresh folder in the temporary directory. Its own folder is named `Recording.m4a` so the
title the pipeline derives from the filename reads as "Recording" rather than a UUID.

Stopping hands the file to `AppModel.finishRecording`, which calls the same
`importFile` a picked file uses — one transcription path, not two. The meter is
`averagePower(forChannel:)` sampled at 10 Hz and mapped from the top 50 dB, so it moves
with the input rather than pinning at the top. Cancel deletes the folder; cancelling is
the only branch that never reaches the pipeline. Anything else that starts an import
while a recording is live stops and discards it first, so the microphone is never left
open behind a transcription.

The screen says to keep it under eight minutes because the pipeline caps clips there
anyway (`AudioAcquirer` trims); recording has no hard stop of its own.

## Sharing a track in

Anywhere iOS offers a share sheet, **Audio to Tab** appears for audio files — Voice
Memos, Files, a Mail attachment, a recording app's export. The extension copies the
file into an App Group container, asks iOS to open the app, and the app starts
transcribing as it becomes active. If iOS declines the open (some hosts do), the file
is already waiting in the inbox and the app collects it on next launch, so a share is
never silently lost. Taking a file removes it from the inbox, so nothing is transcribed
twice.

The extension deliberately does no analysis: a share sheet lives for a few seconds, and
the note model needs longer than that. It only moves the file and hands over.

## What you can put in

| Input | Works? |
| --- | --- |
| Record from the microphone | yes — the primary path |
| A file you exported and imported with the file picker | yes |
| Share sheet → Audio to Tab | yes |
| Anything longer than 8 minutes | no — capped so transcription stays quick |

There is no link field, and no URL input of any kind. A link field sounds convenient and
isn't: YouTube, Spotify, SoundCloud and TikTok keep their audio behind a player, so a
paste fails on nearly every song link anyone would actually want to try. Recording, or
exporting the file and importing it, works every time. The transcription path itself
stays on-device; the only network feature is the separate, opt-in community feed, which
receives a printed sheet when the user explicitly publishes one.

Only transcribe material you have the rights to use. Only publish community sheets you
made and have the rights to share.

## The model

`AudioToTab/Resources/nmp.mlpackage` is the ICASSP-2022 Basic Pitch model from
[spotify/basic-pitch](https://github.com/spotify/basic-pitch), Apache-2.0 (full text in
`AudioToTab/Resources/BASIC_PITCH_LICENSE.txt`).

The bundled package was taken from the official `basic-pitch` PyPI wheel (0.4.0). Its
signature, which `BasicPitchModel.swift` and `BasicPitchPipeline.swift` depend on:

| | |
| --- | --- |
| input | `input_2`, Float32 `[1, 43844, 1]` — 22.05 kHz mono, ~2 s |
| outputs | `Identity_1` `[1,172,88]` note · `Identity_2` `[1,172,88]` onset · `Identity` `[1,172,264]` contour |
| frame rate | 86 fps (hop 256 at 22.05 kHz), 172 frames per window |
| windowing | 30-frame overlap, hop 36164 samples, 3840 samples of leading silence |
| decode | onset threshold 0.5, frame threshold 0.3, min note 11 frames, "melodia" pass |

`BasicPitchPipeline` is a step-for-step port of `basic_pitch/inference.py` and
`note_creation.py`: window stitching, onset inference from frame deltas, local-maximum
onset picking, the note-growth walk, the melodia pass, and the drift-corrected
frame→seconds mapping. The only deliberate change is that frequency limits are given
as MIDI bounds (E2–E6, the guitar's range) instead of Hz.

To use a different model, drop it in as `nmp.mlpackage` (or `nmp.mlmodelc`) with the
same I/O names; `BasicPitchModel` also falls back to shape matching (88 vs 264 output
bins) if the names differ.

## Project layout

```
AudioToTab/
  App/         AudioToTabApp.swift     entry point, share pickup, navigation root
               AppModel.swift          pipeline orchestration, phase state
  Audio/       AudioAcquirer.swift     file import + AVAssetReader decode
               Recorder.swift          microphone → AAC/m4a, metering, permission
  Analysis/    NoteEvent.swift         transcription value types
               BasicPitchModel.swift   Core ML wrapper, model discovery
               BasicPitchPipeline.swift windowing + note decoding
  Tab/         Fretboard.swift         open strings, placements
               MelodyExtractor.swift   one top line from the decoder's note events
               TabArranger.swift       onset grouping + Viterbi string assignment
               TabRenderer.swift       ASCII tab geometry
               ChordEstimator.swift    chord names per bar
               ChordDiagram.swift      capo-aware chord grips
               TabDocument.swift       the finished document
               MidiExporter.swift      raw Standard MIDI File writer
               MidiExportFile.swift    named .mid file for the share sheet
  Playback/    PlaybackMode.swift      tab synth or source recording
               TabAudioRenderer.swift  offline Karplus-Strong render
               TabPlayer.swift         AVAudioEngine transport + playhead
               OriginalPlayer.swift    AVAudioPlayer source transport
  Community/   Community.swift         public sheet fields + upload validation
               CommunityService.swift  CloudKit public-database read/publish
               CommunityModel.swift    feed state and upload transaction
  Views/       HomeView.swift          recording, file import, Recent list, Community
               ResultView.swift        tab, capo/transpose controls, playback, share
               CommunityView.swift     public feed
               CommunityTabDetailView.swift read-only public sheet
               CommunityUploadView.swift public-sharing confirmation + form
               ChordDiagramView.swift  compact capo-aware chord grid
               TimeText.swift          the one clock-label formatter
  Library/     SavedTab.swift          versioned persisted tab + Recent metadata
               TabLibrary.swift        Application Support storage, cap, eviction
  PrivacyInfo.xcprivacy                 no tracking; file-metadata reason
  Resources/   nmp.mlpackage          the model
               Sample-Riff.wav        the clip behind "Try the sample"
AudioToTabShare/
  ShareViewController.swift            share sheet: copy in, then open the app
  PrivacyInfo.xcprivacy                same no-tracking/file-metadata declaration
Shared/
  ShareInbox.swift                     App Group hand-off, compiled into both targets
Config/                                Info.plists and entitlements for both targets
docs/        TESTFLIGHT.md             signed archive + TestFlight runbook
             DEVICE-SMOKE.md           real-device release checklist
             COMMUNITY.md              CloudKit public schema + community smoke setup
tools/validate.mjs                     runnable checks for the algorithm layer
tools/check-gitignore.mjs              fails if tracked files match .gitignore
tools/melody-mirror.mjs                shared melody-extractor mirror
tools/roundtrip/                       known-tab accuracy bench + generated report
Tests/MidiExportTimingTests.swift      compiled MIDI timing test for CI
Tests/TabArrangementTests.swift       compiled capo/transpose/drop test for CI
Tests/CommunitySubmissionTests.swift  compiled public-upload validation test for CI
```

## Verification

`bun tools/validate.mjs` exercises the non-UI logic and passes:

- **Model frame math** — window hop 36164, 142 kept frames per window, and frame counts
  matching the reference trim (`floor(samples × 86 / 22050)`) for 1/5/30/180 s, anchored
  to the 395 frames basic-pitch keeps for the golden riff.
- **Fret assignment** — a C-major scale keeps every note, every `string + fret`
  reproduces its MIDI pitch, frets stay in range, a triad lands on three different
  strings within a playable span, out-of-range notes are dropped, and a dense
  eight-note onset is capped at six with no repeated string. Capo 2 makes F#2 a
  low-E fret 0, drops the low E below it, and still reproduces the sounding pitch;
  an octave upward transpose raises E2 to E3; the dropped-note report separates
  below-capo from above-neck misses; capo 12 on a 17-fret neck leaves only five
  frets above the capo, and capo 12 on a 12-fret neck leaves only the capo.
- **Melody voice** — a rolled chord collapses to its top note, an unplayable top
  cannot hide a playable line, a much stronger lower note can beat a quiet top,
  fast repeated notes stay separate, a monophonic line passes through unchanged,
  a 30 ms+ run keeps every attack through extraction and arrangement, and every
  chosen note is cut at the next onset so the accompaniment cannot ring through.
  The mirror also checks that the source note events are not mutated.
- **Tab geometry** — six equal-width lines, correct bar separators, high `e` on top,
  chord row aligned, two-digit frets occupying two columns.
- **Column spacing** — the median onset gap sets the column width: 0.1 s for a fast
  run, 0.4 s for a ballad, clamped to about 1/16–1/2 s, with a chord's notes (within
  60 ms) counting as one onset, a single onset falling back to a sixteenth, and the
  same note landing four columns in at 0.125 s but two columns in at 0.25 s.
- **Chord naming** — C, A, Cm7 and G7 from their pitch-class sets.
- **Voice handoff** — changing voice stops playback at 0:00, returning to cached
  audio clears the preparing state, and a render from an older voice cannot
  overwrite the current one. A completed prepare does not auto-resume.
- **Original playback wiring** — the acquired audio carries its source URL, the
  result exposes a Tab/Original picker, and the highlight follows the active
  transport. A JS source-switch contract checks that Original is available while
  the tab renders, Tab is gated on the current document's buffer, a source switch
  keeps its playhead, and a rebuilt voice hands over at 0:00 without play intent.
  The AVFoundation path has not run here.
- **Plucked-string tuning** — every note from E2 to E6 within 5 cents of equal
  temperament (measured worst case 0.3 cents). This check is why the synth uses an
  allpass fractional delay: linear interpolation detuned the upper frets by up to
  50 cents, and the feedback averaging filter adds half a sample of delay that has to
  be subtracted from the delay line.

`bun tools/onnx-parity.mjs <path to nmp.onnx>` is the check that trusts nothing in this
repository. It runs Spotify's own ONNX export — shipped inside the basic-pitch package
at `saved_models/icassp_2022/nmp.onnx` — through onnxruntime, cuts the audio into the
same 2 s windows, stitches the same frames, and decodes them with the mirror of the
Swift decoder. Against the TensorFlow fixture the activations agree to 1.9e-4 over bins
19..67, the range the decoder keeps (outside it the fixture is masked to zero by
basic-pitch's frequency bounds, which the decoder repeats itself), and the ten notes
match both basic-pitch and the port in pitch, start and end. The ONNX runtime and the TF
reference are independent, so a wrong window, hop or frame offset shows up as a note
diff. Needs `bun install` once: the only JavaScript dependency in the project is
`onnxruntime-node`, used by the ONNX checks and the bench, never by the app.

`bun tools/roundtrip/bench.mjs <path to nmp.onnx>` is the round-trip accuracy bench: 21
short clips across ten types, rendered with a line-for-line JavaScript transliteration
of `TabAudioRenderer` and scored against the tabs. It is a proxy for the shipped path —
the JavaScript synth is not the Swift renderer, and inference uses the official ONNX
export, not the Core ML model. The render is decimated to the model's 22.05 kHz mono and
a detection counts when the MIDI number matches and the onset is within 50 ms.

| Matching window | Precision | Recall | F1 |
| --- | ---: | ---: | ---: |
| ±50 ms | 72.5% | 79.4% | 75.8% |
| ±100 ms (timing-tolerant) | 76.1% | 83.3% | 79.5% |

Repeated notes and power chords were all detected (24/24 and 20/20; with samples this
small the 95% Wilson lower bounds are 86% and 84%, not guarantees). Full barre chords
are weakest (63.6% recall at ±50 ms, 78.8% at ±100 ms), and precision is held down by
extra notes — 108 against 285 correct, of which 36 are octaves of a scripted note and 22
have no scripted note within 150 ms. `tools/roundtrip/report.md` breaks the numbers out
by type and clip, separates late onsets from missing pitches, and shows representative
failures; `report.json` carries every per-clip figure plus the timing-tolerant pass.

The three `dense-mix` clips also carry an explicit melody annotation. Melody mode
recovered 9 of 22 scripted tune notes at ±50 ms (40.9% recall, 18.8% precision). Of the
78 accompaniment notes the detector reported, it dropped 73.1% (21 of 78 kept); against
all 100 scripted accompaniment notes, 79.0% are absent from the selected line. The
full-mix detector reported only 11 of the 22 tune notes inside ±50 ms; of those 11,
melody mode selected 9 (81.8%). That split is the useful part: the selection step is
doing most of its job on the notes it is given, but dense-mix detection is the larger
bottleneck and the selected line still contains many non-tune notes from
accompaniment-only attacks.
Filtered runs write `report-<scope>-*.md` instead of replacing the canonical report.
`--self-test` checks the catalogue, scorer and synth without the model; `--wav DIR`
writes the 22.05 kHz audio the model heard. These are clean synthetic plucks, not phone
recordings — read the caveats in the report before treating the figures as real-world
accuracy.

Community upload validation has a third compiled test. macOS CI compiles the pure
`Community/Community.swift` rules with `Tests/CommunitySubmissionTests.swift`, then
checks trimmed titles, the anonymous fallback, blank and too-large sheets, non-positive
note counts, and out-of-range capo/transpose/fret values. It does not exercise CloudKit,
which needs an iCloud container and a device. See [docs/COMMUNITY.md](docs/COMMUNITY.md)
for the dashboard schema, indexes, production deployment and two-account pass.

The capo/transpose path has a second compiled test. macOS CI compiles the real
`Fretboard`, arranger, melody, renderer, chord estimator, chord diagram, document and
saved-tab sources with `Tests/TabArrangementTests.swift`, then checks capo-relative
frets, upward transpose, below-capo/above-neck reporting, the six-note and
duplicate-pitch drop reasons, all-dropped documents, melody accounting,
physical-neck limits above a capo, version 1 to 2 saved-tab migration, and open/capo
chord diagrams with real barres only. The MIDI writer
has its own compiled timing test. macOS CI compiles the real
`Fretboard.swift`, `MidiExporter.swift` and `MidiExportFile.swift` with
`Tests/MidiExportTimingTests.swift`, then parses the generated bytes and checks the
`MThd` header, 120 BPM tempo meta event,
480 PPQ division, zero-origin note ticks, note-off/note-on pairing, velocities, and
zero-length clamping. A one-second note lands at tick 960 because the exporter maps
clip seconds directly onto 960 ticks per second rather than normalizing the first note
to zero.

`bun tools/check-project.mjs` parses the hand-written `project.pbxproj` as an old-style
property list: every object reference has to resolve to a defined object, the app target
has to list its synchronized source folder, and both products have to appear in the
Products group. It also checks the two-target wiring, which is easy to break by hand —
the extension is embedded by a copy-files phase, the app depends on a proxy that points
at it, both targets compile `Shared/ShareInbox.swift`, both declare the App Group through
an entitlements file that exists, and the extension's Info.plist names the share-services
point while leaving generated-plist merging on. It also checks the signing identity:
the checked-in app and extension bundle IDs, the matching App Group in both entitlements
and `ShareInbox.appGroup`, the iCloud/CloudKit container and service in the app
entitlements, the export-compliance key, both privacy manifests, and a 1024px PNG app
icon with no alpha. It checks the community service, feed, detail, upload sheet,
validation test and CI step, and fails if the deleted link importer reappears anywhere,
so recording and transcription keep their no-link-import boundary. It also fails if the
library loses its Application Support root, its 30-tab/500 MB caps, its
save/list/load/delete entry points, or the model and entry-screen wiring that saves,
reopens and deletes a tab. The song layer is checked the same way: the stored schema 3
record, the migrate-from-title path, the recognition service's Shazam and MusicBrainz
steps, the song card and editor wiring, and the privacy manifest's audio declaration.
Useful if you edit the project by hand.

`bun tools/check-gitignore.mjs` uses `git ls-files -ci --exclude-standard` and fails if
any file in the index is matched by `.gitignore`. Git keeps serving a tracked ignored
file until it is removed from the index, so this catches what a clean `git status`
hides. The CI secret job separately fetches full history and runs Gitleaks over every
ref, which catches a credential that was added and later deleted. The library checks
also require the `schemaVersion` field, the missing-version default, and the
unsupported-version error path.

**What was not verified:** the app on a device. macOS CI now compiles both project
variants, but the Swift has never been launched in a simulator or on a device, and no UI
has ever been rendered. The melody extractor is mirrored in `tools/melody-mirror.mjs`,
but that mirror is not the Swift implementation and the voice picker has not been seen on
a screen. Every API call was checked against Apple's documented signatures (and the Core ML
model's real I/O was read out of the bundled package); the first CI build then passed on
both variants. A successful build is still not a device run. The checks above run a
line-for-line JavaScript mirror of the algorithms, not the shipped Swift. The bench now
measures transcription quality on clean synthetic plucks; microphone recordings and the
shipped Core ML path remain unmeasured until you run the app on a device.

The original-audio transport has never run either: `AVAudioPlayer`, the Tab/Original
switch, and the shared highlight are checked only by source wiring, not by playback on
a device. There is no audio output on the build host.

The recorder has never run either. There is no microphone on the build host, so
`AVAudioRecorder`, the permission prompt, the route switching between `.record` and
the player's `.playback` category, and the level meter are all unexercised. What is
checked is structural: `bun tools/check-project.mjs` asserts that the recorder exists,
that `finishRecording` ends in `importFile`, that the entry screen wires both buttons,
and that `NSMicrophoneUsageDescription` is present in both build configurations and in
`project.yml`, because a missing key makes iOS terminate the app on the first record.

The tab library has not been exercised either. Its folder layout, audio copy, JSON
round-trip, version default/rejection, and oldest-first eviction are checked only
structurally; no device run has saved a tab, relaunched, reopened it, or filled the
library to its cap. The signed archive, TestFlight upload and device checklist in
[docs/TESTFLIGHT.md](docs/TESTFLIGHT.md) and [docs/DEVICE-SMOKE.md](docs/DEVICE-SMOKE.md)
are the remaining release work.

Song recognition has not run either. ShazamKit needs a signed build on a device with a
working catalog connection, and the build host has neither, so the signature reader,
the MusicBrainz query, the cover download and the edit sheet are checked by compilation
and source wiring only. The query shapes were exercised by hand against the live
MusicBrainz and Cover Art Archive APIs; the app's own request path has not been.
See [docs/SONG-RECOGNITION.md](docs/SONG-RECOGNITION.md) for the design and its limits.

## Known limits

- **Dense mixes transcribe densely.** Basic Pitch is polyphonic, so a full band turns
  into a lot of notes; the arranger caps chords at six notes and drops what the neck
  cannot reach, which is honest but not always musical. *Melody* mode is a heuristic,
  not source separation: it follows the strongest top voice per onset, so a high
  accompaniment that is louder than the tune can win. Solo guitar, vocals, piano and
  bass lines are where it shines.
- **Chord names are a template match** over the bar's pitch classes (major, minor,
  7th, minor 7th, major 7th), and the diagrams use familiar open shapes or moveable
  E/A-root barre shapes. Useful for a cover sheet, not a substitute for hearing it.
- **The grid follows the notes, not the beat.** The column width is the median gap
  between distinct onsets, clamped to about 1/16–1/2 s, so a bar is roughly one phrase long
  instead of a fixed two seconds. There is still no beat tracking, so bar lines won't
  land on the song's real downbeats; it only affects layout, never playback.
- **The Recent library is capped.** It keeps 30 tabs or 500 MB, whichever is reached
  first, and evicts the oldest tab when a new save pushes past either limit. Each
  entry includes a copy of its source audio, so deleting a tab frees both its record
  and that audio. The cap is enforced when a tab is saved and again when the Recent
  list loads, so an interrupted save cannot leave the library permanently over it.
  The saved record is the full-mix build at finish time; changing voice, max fret,
  capo or transpose on the result screen previews that build but is not written back
  to the library.
- **Raw MIDI is not a DAW arrangement.** The export uses a fixed 120 BPM and
  clip-relative ticks with no offset, count-in, instrument program, or beat grid.
  Open it in a DAW to edit tempo or quantize; the source note attacks stay as
  transcribed.
- **One tuning:** standard E A D G B e, with a selectable 0–12 capo, 0–12 upward
  transpose and a 12/15/17/19-fret physical neck limit from the result screen. The
  capo is physical: notes below it are reported as below-capo rather than moved or
  faked, and the frets above the capo shrink by the capo's position.
- **The tab grid still has a 60 ms column floor.** Melody mode preserves a faster
  run as separate notes and plays them, but consecutive attacks closer than that
  can share a printed column.
- **The share extension needs a paid team.** It hands files over through an App Group,
  and App Groups are unavailable to free provisioning, so signing fails there. CI
  compiles the extension target, but it has never been signed or run: the embed phase,
  the share sheet entry and the inbox hand-off are unproven until the app is installed
  on a device.
- The synth is a single plucked-string model — no palm mutes, bends, slides or dynamics
  beyond velocity.

## Credits

Note transcription by [Basic Pitch](https://github.com/spotify/basic-pitch)
(Spotify AB, Apache-2.0). Everything else — acquisition, decoding, tab arrangement,
rendering, synthesis and UI — is in this repository.
