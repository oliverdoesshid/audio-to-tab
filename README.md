# Audio to Tab

Record a riff or drop in an audio file, get a guitar tab. iOS 17+, SwiftUI, and a real
neural network running **entirely on the phone** — the audio never leaves the device.

```
microphone or song.mp3  ──▶  AAC/m4a or file, decoded to 22.05 kHz mono
          ──▶  Basic Pitch (Core ML, Neural Engine)
          ──▶  note events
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
  inside a chord. Notes outside the neck are dropped rather than faked.
- **Shows tab as tab.** Six monospaced string lines, bar lines on a grid whose
  column width follows the song's own note spacing, chord names above each bar, and
  the current system highlighted while it plays.
- **Plays the cover** with a Karplus–Strong plucked-string synth, and can share the
  tab as plain text.

## Running it

1. `open AudioToTab.xcodeproj` (Xcode 16 or newer — the project uses
   file-system-synchronized groups, `objectVersion = 77`).
2. Set the same team on **both** targets, `AudioToTab` and `AudioToTabShare`, and
   replace the `com.example` bundle identifiers with your own.
3. Enable **App Groups** on both targets with one group id, and keep it in sync with
   `ShareInbox.appGroup` in `Shared/ShareInbox.swift` and with `Config/*.entitlements`.
   App Groups needs a paid Apple Developer account; on a free team the extension has
   no shared container and signing fails.
4. Run on an iPhone or the simulator. A device is recommended: the model is assigned
   to the Neural Engine. The share sheet entry shows up once the extension has been
   installed with the app.
5. The first *Record* asks for microphone access. `INFOPLIST_KEY_NSMicrophoneUsageDescription`
   is set in both configurations, so the prompt appears instead of the system killing
   the app for asking.

No packages, no CocoaPods, no account, and no network calls at all.

If your Xcode is older than 16, regenerate the project instead:

```sh
brew install xcodegen && xcodegen generate
```

## Continuous integration

`.github/workflows/ios-build.yml` builds the app on a macOS runner, so the Swift goes
through a compiler without a Mac in the loop. Two jobs run in parallel:

- **Checked-in project** — builds `AudioToTab.xcodeproj` exactly as committed. This is
the only check that exercises the hand-written `project.pbxproj`: its synchronized
group, the appex embed phase and the target dependency.
- **xcodegen project** — installs xcodegen, regenerates the project from `project.yml`,
prints `xcodebuild -list`, then builds that. This is what keeps the fallback spec
honest.

Both build with `-target AudioToTab` rather than `-scheme`: xcodegen does not generate
schemes, and the checked-in project has none either — Xcode creates them per user in the
UI, and they are not committed — so `-scheme` would fail with "does not contain a scheme
named AudioToTab". Both use `-sdk iphonesimulator` with `IPHONEOS_DEPLOYMENT_TARGET=17.0`,
which checks API availability against iOS 17 even though the runner's SDK is newer, and
`CODE_SIGNING_ALLOWED=NO`, so the App Group entitlement needs no provisioning. Each job
uploads `build.log` when it fails.

Neither job downloads an iOS 17 simulator runtime: the app is compiled for the simulator
with a 17.0 floor, not run on a 17.x device image. The workflow triggers on push, on pull
requests, and manually. This workspace is not a git repository and has no remote, so the
workflow has not run yet — the first push is what produces the first build log.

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
exporting the file and importing it, works every time — and it leaves the app with no
network code at all. It makes no requests, to anywhere, ever.

Only transcribe material you have the rights to use.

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
               TabArranger.swift       onset grouping + Viterbi string assignment
               TabRenderer.swift       ASCII tab geometry
               ChordEstimator.swift    chord names per bar
               TabDocument.swift       the finished document
  Playback/    TabAudioRenderer.swift  offline Karplus-Strong render
               TabPlayer.swift         AVAudioEngine transport + playhead
  Views/       HomeView.swift          recording + file import entry
               ResultView.swift        tab, playback, share
               TimeText.swift          the one clock-label formatter
  Resources/   nmp.mlpackage          the model
               Sample-Riff.wav        the clip behind "Try the sample"
AudioToTabShare/
  ShareViewController.swift            share sheet: copy in, then open the app
Shared/
  ShareInbox.swift                     App Group hand-off, compiled into both targets
Config/                                Info.plists and entitlements for both targets
tools/validate.mjs                     runnable checks for the algorithm layer
```

## Verification

`bun tools/validate.mjs` exercises the non-UI logic and passes:

- **Model frame math** — window hop 36164, 142 kept frames per window, and frame counts
  matching the reference trim (`floor(samples × 86 / 22050)`) for 1/5/30/180 s, anchored
  to the 395 frames basic-pitch keeps for the golden riff.
- **Fret assignment** — a C-major scale keeps every note, every `string + fret`
  reproduces its MIDI pitch, frets stay in range, a triad lands on three different
  strings within a playable span, out-of-range notes are dropped, and a dense
  eight-note onset is capped at six with no repeated string.
- **Tab geometry** — six equal-width lines, correct bar separators, high `e` on top,
  chord row aligned, two-digit frets occupying two columns.
- **Column spacing** — the median onset gap sets the column width: 0.1 s for a fast
  run, 0.4 s for a ballad, clamped to about 1/16–1/2 s, with a chord's notes (within
  60 ms) counting as one onset, a single onset falling back to a sixteenth, and the
  same note landing four columns in at 0.125 s but two columns in at 0.25 s.
- **Chord naming** — C, A, Cm7 and G7 from their pitch-class sets.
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
`onnxruntime-node`, used here and nowhere else.

`bun tools/check-project.mjs` parses the hand-written `project.pbxproj` as an old-style
property list: every object reference has to resolve to a defined object, the app target
has to list its synchronized source folder, and both products have to appear in the
Products group. It also checks the two-target wiring, which is easy to break by hand —
the extension is embedded by a copy-files phase, the app depends on a proxy that points
at it, both targets compile `Shared/ShareInbox.swift`, both declare the App Group through
an entitlements file that exists, and the extension's Info.plist names the share-services
point while leaving generated-plist merging on. Brace balance and imports are checked
across the Swift sources, and it fails if the deleted link importer reappears anywhere,
so the app stays network-free. Useful if you edit the project by hand.

**What was not verified:** the Swift code itself. It was written on a Windows host with
no Swift toolchain or Xcode, so it has never been compiled or run, and no UI was ever
rendered. Every API call was checked against Apple's documented signatures (and the
Core ML model's real I/O was read out of the bundled package), which caught several
real defects, but a documented signature is not a successful build. The checks above
run a line-for-line JavaScript mirror of the algorithms, not the shipped Swift. Expect
to fix a residual compiler-level detail on first build, and treat the transcription
quality as unmeasured until you run it on a device.

The recorder has never run either. There is no microphone on the build host, so
`AVAudioRecorder`, the permission prompt, the route switching between `.record` and
the player's `.playback` category, and the level meter are all unexercised. What is
checked is structural: `bun tools/check-project.mjs` asserts that the recorder exists,
that `finishRecording` ends in `importFile`, that the entry screen wires both buttons,
and that `NSMicrophoneUsageDescription` is present in both build configurations and in
`project.yml`, because a missing key makes iOS terminate the app on the first record.

## Known limits

- **Dense mixes transcribe densely.** Basic Pitch is polyphonic, so a full band turns
  into a lot of notes; the arranger caps chords at six notes and drops what the neck
  cannot reach, which is honest but not always musical. Solo guitar, vocals, piano and
  bass lines are where it shines.
- **Chord names are a template match** over the bar's pitch classes (major, minor,
  7th, minor 7th, major 7th). Useful for a cover sheet, not a substitute for hearing it.
- **The grid follows the notes, not the beat.** The column width is the median gap
  between distinct onsets, clamped to about 1/16–1/2 s, so a bar is roughly one phrase long
  instead of a fixed two seconds. There is still no beat tracking, so bar lines won't
  land on the song's real downbeats; it only affects layout, never playback.
- **One tuning:** standard E A D G B e, fret range selectable from the result screen.
- **The share extension needs a paid team.** It hands files over through an App Group,
  and App Groups are unavailable to free provisioning, so signing fails there. It is
  also unbuilt and unrun like the rest of the app: the embed phase, the share sheet
  entry and the inbox hand-off are unproven until the app is installed on a device.
- The synth is a single plucked-string model — no palm mutes, bends, slides or dynamics
  beyond velocity.

## Credits

Note transcription by [Basic Pitch](https://github.com/spotify/basic-pitch)
(Spotify AB, Apache-2.0). Everything else — acquisition, decoding, tab arrangement,
rendering, synthesis and UI — is in this repository.
