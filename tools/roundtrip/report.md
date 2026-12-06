# Round-trip accuracy bench

Known tab → JavaScript port of `TabAudioRenderer` → 22.05 kHz mono → Basic Pitch (ONNX) → notes.

**Proxy runtime:** the app's Swift renderer and Core ML path are not executed here; this bench renders with a JavaScript transliteration of the synth and runs Spotify's official ONNX export of the same weights.

Generated 2026-12-06 02:14:22 UTC · model `nmp.onnx` (230,444 bytes, sha256 `2c3c1d144bfa61ad…`)
Scope: all 10 types (21 clips) · matching ±50 ms (100 ms tolerant)
Command: `bun tools/roundtrip/bench.mjs <model>`

**21 clips · 117.8 s of audio · 359 scripted notes · 393 detected**

At ±50 ms: **precision 72.5% · recall 79.4% · F1 75.8%**.

At ±100 ms (timing-tolerant): **precision 76.1% · recall 83.3% · F1 79.5%**.

Timing of the strictly matched notes: median absolute error 7.1 ms, 90th percentile 23.0 ms, bias -5.3 ms (negative = early).

Matching is one-to-one and nearest-first. 2 same-pitch pairs are closer than the strict window and 3 closer than the tolerant one, so a fast repeated pitch is inherently ambiguous; the tab's onset order is not consulted.

A perfect score is still an estimate: the 95% Wilson lower bound is 86% for 24/24 and 84% for 20/20. With 15–122 scripted notes per type, treat the ranking as indicative, not precise.

## By clip type

| Clip type | Clips | Truth | TP | FP | FN | Precision ±50 ms | Recall ±50 ms | Precision ±100 ms | Recall ±100 ms | Onset median |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Single-note lines | 2 | 19 | 17 | 11 | 2 | 60.7% | 89.5% | 60.7% | 89.5% | 4.4 ms |
| Fast single-note lines | 2 | 34 | 25 | 10 | 9 | 71.4% | 73.5% | 80.0% | 82.4% | 5.4 ms |
| Repeated notes | 2 | 24 | 24 | 3 | 0 | 88.9% | 100.0% | 88.9% | 100.0% | 4.5 ms |
| Open chords | 2 | 47 | 34 | 13 | 13 | 72.3% | 72.3% | 83.0% | 83.0% | 12.4 ms |
| Power chords | 2 | 20 | 20 | 9 | 0 | 69.0% | 100.0% | 69.0% | 100.0% | 8.9 ms |
| Arpeggios | 2 | 20 | 17 | 12 | 3 | 58.6% | 85.0% | 58.6% | 85.0% | 5.5 ms |
| High-register leads | 2 | 15 | 14 | 4 | 1 | 77.8% | 93.3% | 77.8% | 93.3% | 5.3 ms |
| Bass plus chords or melody | 2 | 25 | 24 | 10 | 1 | 70.6% | 96.0% | 70.6% | 96.0% | 6.4 ms |
| Dense mixes with a melody | 3 | 122 | 89 | 26 | 33 | 77.4% | 73.0% | 78.3% | 73.8% | 7.0 ms |
| Barre/full chords | 2 | 33 | 21 | 10 | 12 | 67.7% | 63.6% | 83.9% | 78.8% | 7.7 ms |
| **All clips** | 21 | 359 | 285 | 108 | 74 | 72.5% | 79.4% | 76.1% | 83.3% | 7.1 ms |

## Melody mode

The dense-mix clips carry an explicit melody annotation. The melody extractor receives the detected note events and returns one note per attack; these figures score that selection against the annotated tune, not the final tab layout. Tune precision counts selected notes that are not the annotated melody as false positives. The two accompaniment drop columns use the strict ±50 ms window: one is end-to-end, the other conditions on accompaniment notes the detector reported.

*Tune detected* is how many annotated melody notes the full-mix detector reported inside the strict ±50 ms window; *selected / detected* is the extractor's recall among those notes, shown as — when the detector supplied none. End-to-end tune recall, by contrast, uses all scripted melody notes.

| Clip type | Clips | Melody notes | Tune detected | Selected / detected | Selected | Tune TP | Tune FP | Tune FN | Tune precision ±50 ms | Tune recall ±50 ms | Accompaniment notes | Accompaniment detected | Kept | Dropped / detected | Dropped / scripted |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Dense mixes with a melody | 3 | 22 | 11 | 81.8% | 48 | 9 | 39 | 13 | 18.8% | 40.9% | 100 | 78 | 21 | 73.1% | 79.0% |
| **All melody clips** | 3 | 22 | 11 | 81.8% | 48 | 9 | 39 | 13 | 18.8% | 40.9% | 100 | 78 | 21 | 73.1% | 79.0% |

| Clip | Melody notes | Tune detected | Selected / detected | Selected | Tune TP | Tune FP | Tune FN | Precision | Recall | Accompaniment notes | Accompaniment detected | Kept | Dropped / detected | Dropped / scripted |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| bass-chord-tune | 8 | 5 | 60.0% | 17 | 3 | 14 | 5 | 17.6% | 37.5% | 36 | 32 | 7 | 78.1% | 80.6% |
| pedal-chord-tune | 8 | 2 | 100.0% | 19 | 2 | 17 | 6 | 10.5% | 25.0% | 40 | 28 | 10 | 64.3% | 75.0% |
| strummed-tune | 6 | 4 | 100.0% | 12 | 4 | 8 | 2 | 33.3% | 66.7% | 24 | 18 | 4 | 77.8% | 83.3% |

A high tune recall with a high dropped rate means the extractor found the melody without keeping the accompaniment. A low tune precision means the selected line still contains notes that are not the annotated tune; a low selected/detected rate means the extractor left detected melody notes behind.

### Melody-mode examples

| Clip | Kind | Note | Time |
| --- | --- | --- | ---: |
| dense-mix/bass-chord-tune | not detected in ±50 ms | E4 (MIDI 64) | 0.58 s |
| dense-mix/bass-chord-tune | not detected in ±50 ms | B4 (MIDI 71) | 1.63 s |
| dense-mix/bass-chord-tune | selection miss | A4 (MIDI 69) | 1.28 s |
| dense-mix/bass-chord-tune | selection miss | A4 (MIDI 69) | 1.98 s |
| dense-mix/bass-chord-tune | kept non-tune | E4 (MIDI 64) | 0.42 s |
| dense-mix/bass-chord-tune | kept non-tune | C4 (MIDI 60) | 0.78 s |
| dense-mix/pedal-chord-tune | not detected in ±50 ms | B4 (MIDI 71) | 0.60 s |
| dense-mix/pedal-chord-tune | not detected in ±50 ms | D5 (MIDI 74) | 1.24 s |
| dense-mix/pedal-chord-tune | kept non-tune | G#3 (MIDI 56) | 0.43 s |
| dense-mix/pedal-chord-tune | kept non-tune | G3 (MIDI 55) | 0.74 s |
| dense-mix/strummed-tune | not detected in ±50 ms | G4 (MIDI 67) | 0.93 s |
| dense-mix/strummed-tune | not detected in ±50 ms | B4 (MIDI 71) | 1.63 s |
| dense-mix/strummed-tune | kept non-tune | D4 (MIDI 62) | 0.41 s |
| dense-mix/strummed-tune | kept non-tune | G3 (MIDI 55) | 0.77 s |

## Error anatomy

| Clip type | Missed at ±50 ms | Same pitch 50–100 ms away | No detection | Extra notes | Same pitch nearby | Octave | No nearby note | Other interval |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Single-note lines | 2 | 0 | 2 | 11 | 0 | 3 | 0 | 8 |
| Fast single-note lines | 9 | 3 | 6 | 10 | 6 | 1 | 0 | 3 |
| Repeated notes | 0 | 0 | 0 | 3 | 0 | 2 | 0 | 1 |
| Open chords | 13 | 5 | 8 | 13 | 5 | 3 | 5 | 0 |
| Power chords | 0 | 0 | 0 | 9 | 0 | 4 | 4 | 1 |
| Arpeggios | 3 | 0 | 3 | 12 | 0 | 7 | 4 | 1 |
| High-register leads | 1 | 0 | 1 | 4 | 0 | 1 | 0 | 3 |
| Bass plus chords or melody | 1 | 0 | 1 | 10 | 0 | 6 | 1 | 3 |
| Dense mixes with a melody | 33 | 1 | 32 | 26 | 10 | 9 | 3 | 4 |
| Barre/full chords | 12 | 5 | 7 | 10 | 5 | 0 | 5 | 0 |
| **All clips** | 74 | 14 | 60 | 108 | 26 | 36 | 22 | 24 |

A *late* miss is a scripted note missed at the strict window whose pitch was detected inside the tolerant one — most often a strummed chord reported as one onset. The last four columns partition the extra notes: a pitch the tab also plays within 150 ms, an octave from a nearby scripted note, no scripted note of any pitch within 150 ms, or another interval.

## Per clip

| Clip | Type | Range | Truth | Detected | TP | FP | FN | Precision | Recall | Onset median |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| low-riff | single-line | E2–A3 | 8 | 12 | 8 | 4 | 0 | 66.7% | 100.0% | 5.3 ms |
| high-melody | single-line | E4–E5 | 11 | 16 | 9 | 7 | 2 | 56.3% | 81.8% | 4.4 ms |
| e-pentatonic | fast-line | E4–E5 | 11 | 13 | 9 | 4 | 2 | 69.2% | 81.8% | 4.7 ms |
| a-minor-run | fast-line | D4–A5 | 23 | 22 | 16 | 6 | 7 | 72.7% | 69.6% | 5.5 ms |
| open-a | repeated-notes | A2–A2 | 12 | 14 | 12 | 2 | 0 | 85.7% | 100.0% | 4.7 ms |
| b3 | repeated-notes | B3–B3 | 12 | 13 | 12 | 1 | 0 | 92.3% | 100.0% | 4.5 ms |
| g-c-d-g | open-chords | G2–G4 | 21 | 23 | 13 | 10 | 8 | 56.5% | 61.9% | 11.6 ms |
| em-c-g-d-am | open-chords | E2–G4 | 26 | 24 | 21 | 3 | 5 | 87.5% | 80.8% | 13.5 ms |
| e-a-d-g | power-chords | E2–D4 | 8 | 12 | 8 | 4 | 0 | 66.7% | 100.0% | 8.5 ms |
| chromatic | power-chords | E2–E3 | 12 | 17 | 12 | 5 | 0 | 70.6% | 100.0% | 9.1 ms |
| em | arpeggios | E2–G4 | 8 | 11 | 7 | 4 | 1 | 63.6% | 87.5% | 5.4 ms |
| c-to-g | arpeggios | G2–C5 | 12 | 18 | 10 | 8 | 2 | 55.6% | 83.3% | 6.8 ms |
| e-string-12th | high-register | E5–A5 | 7 | 9 | 7 | 2 | 0 | 77.8% | 100.0% | 7.6 ms |
| b-and-e | high-register | B4–A5 | 8 | 9 | 7 | 2 | 1 | 77.8% | 87.5% | 4.1 ms |
| bass-and-chords | mixed | E2–G4 | 13 | 16 | 12 | 4 | 1 | 75.0% | 92.3% | 9.8 ms |
| bass-and-melody | mixed | E2–D4 | 12 | 18 | 12 | 6 | 0 | 66.7% | 100.0% | 4.4 ms |
| bass-chord-tune | dense-mix | E2–B4 | 44 | 47 | 37 | 10 | 7 | 78.7% | 84.1% | 6.3 ms |
| pedal-chord-tune | dense-mix | E2–D5 | 48 | 41 | 30 | 11 | 18 | 73.2% | 62.5% | 8.4 ms |
| strummed-tune | dense-mix | G2–B4 | 30 | 27 | 22 | 5 | 8 | 81.5% | 73.3% | 6.7 ms |
| f-bm-g | full-chords | F2–G4 | 17 | 17 | 10 | 7 | 7 | 58.8% | 58.8% | 10.4 ms |
| g-c-d-barre | full-chords | G2–A4 | 16 | 14 | 11 | 3 | 5 | 78.6% | 68.8% | 7.7 ms |

Per-clip scores above use the ±50 ms window; `report.json` also carries each clip's ±100 ms figures.

## Example failures

| Clip | Kind | Note | Time |
| --- | --- | --- | ---: |
| single-line/high-melody | missed | C5 (MIDI 72) | 1.60 s |
| single-line/high-melody | missed | B4 (MIDI 71) | 3.20 s |
| fast-line/e-pentatonic | missed | B4 (MIDI 71) | 1.17 s |
| fast-line/e-pentatonic | missed | A4 (MIDI 69) | 1.28 s |
| fast-line/a-minor-run | missed | E4 (MIDI 64) | 0.49 s |
| fast-line/a-minor-run | missed | B4 (MIDI 71) | 0.94 s |
| fast-line/a-minor-run | missed | D5 (MIDI 74) | 1.66 s |
| fast-line/a-minor-run | missed | B4 (MIDI 71) | 1.84 s |
| fast-line/a-minor-run | missed | A4 (MIDI 69) | 2.02 s |
| fast-line/a-minor-run | missed | G4 (MIDI 67) | 2.11 s |
| fast-line/a-minor-run | missed | F4 (MIDI 65) | 2.20 s |
| open-chords/g-c-d-g | missed | B2 (MIDI 47) | 0.42 s |
| open-chords/g-c-d-g | missed | G3 (MIDI 55) | 0.46 s |
| open-chords/g-c-d-g | missed | B3 (MIDI 59) | 0.48 s |
| open-chords/g-c-d-g | missed | E3 (MIDI 52) | 2.24 s |
| open-chords/g-c-d-g | missed | C4 (MIDI 60) | 2.28 s |
| open-chords/g-c-d-g | missed | G2 (MIDI 43) | 5.80 s |
| open-chords/g-c-d-g | missed | B2 (MIDI 47) | 5.82 s |
| single-line/low-riff | extra | E3 (MIDI 52) | 3.11 s |
| single-line/low-riff | extra | G5 (MIDI 79) | 3.09 s |
| single-line/low-riff | extra | G3 (MIDI 55) | 0.85 s |
| single-line/low-riff | extra | E3 (MIDI 52) | 0.39 s |
| single-line/high-melody | extra | B4 (MIDI 71) | 3.51 s |
| single-line/high-melody | extra | C5 (MIDI 72) | 3.19 s |

Representative first misses and extras; the complete lists are in `report.json`.

## How the score is computed

- **Ground truth** is the tab itself: `tools/roundtrip/clips.mjs` writes every note as
  string, fret and onset. Nothing in the app's arranger or renderer is involved.
- **Audio** is rendered by a line-for-line JavaScript transliteration of
  `AudioToTab/Playback/TabAudioRenderer.swift`: same 12 voices, same allpass fractional
  delay, same seeded noise excitation, same feedback filter and soft clip, at 44.1 kHz.
  It is then decimated 2:1 with a Kaiser-windowed low-pass to the 22.05 kHz mono the
  app hands the model (`AVAssetReader` does that conversion on device).
- **The model** is Spotify's official `nmp.onnx` export from basic-pitch 0.4.0 — the same
  weights as the bundled `nmp.mlpackage`. Windowing and decoding use
  `tools/golden/decode-mirror.mjs`, the mirror already checked against TensorFlow and
  basic-pitch by `tools/decoder-parity.mjs` and `tools/onnx-parity.mjs`.
- **A detection counts** when it has the same MIDI number and an onset within 50 ms
  of the scripted note. Precision = TP / (TP + FP); recall = TP / (TP + FN).
- **The timing-tolerant pass** repeats the match at ±100 ms. It separates missing
  pitches from late onsets: a strummed chord is often reported at the first string's
  attack, so its upper voices land 50–80 ms after their scripted onset. Because it is
  wider, it can assign a detection across a fast repeated pitch; read it as an upper bound.
- **Onset median** is the median absolute timing error of strictly matched detections.

## What it does and does not prove

- **It is a proxy for the shipped path.** The synth is JavaScript, and inference runs
  through ONNX Runtime rather than Core ML. The ONNX activations agree with the
  TensorFlow reference to 1.8e-4 and the decoder matches basic-pitch note-for-note on
  the fixture, but the Swift renderer and Core ML model are never executed.
- These are clean synthetic plucks with no room, no noise and one fixed timbre. Onset
  detection is therefore easier than on a phone recording, but the excitation is brighter
  and more harmonically dense than a real pluck, which probably makes the extra-note rate
  pessimistic. Recall is the more transferable number; precision is closer to a floor.
- The report covers 21 clips and 359 scripted notes (15–122 per type). These are point estimates. A 100% figure is not a guarantee for new material.
- It measures note detection and, for the dense-mix clips, melody selection and
  accompaniment retention. String/fret assignment, tab layout, chord names and playback are
  downstream and scored separately (or not at all).
- The synth is polyphonic and lets notes ring, so chords and arpeggios do overlap;
  but it has no bends, slides, palm mutes or picking dynamics.
- The JavaScript synth has never been diffed sample-for-sample against the Swift
  renderer — there is no Swift toolchain on this host. `--self-test` checks the port's
  tuning at E2, A4 and E6, its determinism, its soft clip and the decimator.

Self-test: 32/32 checks passed.
