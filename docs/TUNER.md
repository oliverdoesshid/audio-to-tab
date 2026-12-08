# Guitar tuner

The tuner is a live microphone mode opened from the entry screen and from a
finished tab. It does not save a recording, send audio anywhere, or run the
transcription model. It listens only while its sheet is open and turns the
microphone off when the sheet closes, the app leaves the foreground, or the
tuner fails to start.

## What it shows

- Three built-in presets, plus custom six-note tunings, low string first:
  - **Standard:** E2 · A2 · D3 · G3 · B3 · E4
  - **Drop D:** D2 · A2 · D3 · G3 · B3 · E4
  - **Half-step down:** E♭2 · A♭2 · D♭3 · G♭3 · B♭3 · E♭4
  - **Custom:** a name and six open notes chosen from A1–G4, such as Drop C
    (C2 · G2 · C3 · F3 · A3 · D4) or Drop B (B1 · F♯2 · B2 · E3 · G♯3 · C♯4).
- The tuning menu in the header switches built-in presets and saved custom
  tunings in place. It reuses the same readout, gauge, meter and string picker;
  it does not push or duplicate the tuner screen.
- **New custom tuning…** opens a six-string editor. The saved name and pitches,
  and the last active tuning, persist across launches. **Edit** opens the same
  editor for the active custom tuning; deleting it falls back to Standard. Names
  are case-insensitively unique across the presets and customs. The picker
  offers both sharp and flat spellings, so notes keep the spelling you choose.
- Custom tunings affect the live tuner only. The tab arranger deliberately keeps
  its standard `Fretboard`, so recording and importing tabs are unchanged.
- Automatic string detection by default. The first reading chooses the closest
  open string in the active tuning; the target then stays locked until another
  string is more than 15 cents closer for two consecutive readings. This stops
  near-ties and single noisy/harmonic frames from flipping the gauge or the
  reference target. A silent or low-confidence frame clears the challenger count
  but keeps the selected target. The displayed target is resolved manual-first,
  then from the lock; it never recomputes a nearest string outside the lock.
  `Auto` resets the lock and seeds it from the current reading when selected
  after a manual choice; tuning/capo changes clear it with the old reading. The
  gauge cents, the highlighted string and the reference tone all read that one
  resolved target (`TunerTargetState`), so a locked target measures the heard
  pitch against the locked string even when another string is nearer. A
  transient audio interruption or route/media recovery keeps the target for the
  reference control until the next start resets the lock; a manual choice remains
  available through recovery.
- YIN reports confidence as the complement of its cumulative-mean-normalized
  difference. Frames below **0.65** are treated as unpitched/noisy and produce
  no reading; the target lock still keeps the reference choice stable. Confidence
  is an internal acceptance signal, so the readout shows accepted notes only.
- Optional manual string selection. Tapping a string fixes the target so the
  needle stays relative to that string even while another string is heard.
  Switching tunings keeps a manual choice on the same numbered string, so the
  low-string target follows the active preset or custom tuning.
- A chromatic detected note, frequency, raw signal-level meter and a ±50 cent gauge.
  The meter is updated from every input buffer, so an unpitched room can still
  show signal even when no note is named.
- Green at **±5 cents**. The direction line says **Tune up** below the target and
  **Tune down** above it.
- A short audible reference tone for the selected string. In Auto mode it uses
  the locked Auto target; with no target, the button asks for a string instead
  of guessing.

The reference pitch is fixed at **A4 = 440 Hz**. The free tuner searches
**55–400 Hz**; Drop C's C2 is 65.4 Hz and Drop B's B1 is 61.7 Hz, so both low
strings are inside the range with margin. Custom strings are limited to A1–G4.
The tab-context tuner raises the upper bound only when a high capo puts the top
strings above 400 Hz. Standalone capo presets and a chromatic tuning mode are
still not implemented.

## Tune this tab

**Tune this tab** on the result screen opens the tuner with the tab's capo and
its standard tuning. The tuner is locked to **Standard** in this context: custom
tunings and the tuning menu are not offered, because the tab arranger is
standard-tuning only. For capo N, every target is the pitch that sounds when a
standard string is plucked at the capo, N semitones above its open pitch. Capo 2
therefore asks for F♯2 · B2 · E3 · A3 · C♯4 · F♯4 instead of E2 · A2 · D3 · G3 ·
B3 · E4. The string numbers, automatic matcher, gauge and reference tones all
follow those shifted targets.

The capo card provides the clear ways back to open strings:

- **Tune open strings** retargets the tuner to the standard open strings without
  changing the tab; **Tune at capo N** switches back to the capo targets.
- **Remove capo from this tab** rebuilds the tab at no capo and retargets the
  tuner to open strings. It is the same capo control as the result's Capo menu,
  made visible in the tuning context.

The free tuner opened from the entry screen keeps its presets, custom tunings and
persisted selection. Opening the tab context never overwrites that selection.

## Signal path

```
AVAudioEngine input tap (4,096 frames)
  ──▶ mono Float32 copy, off the audio thread
  ──▶ one YIN analysis at a time, in a detached task
  ──▶ 55–400 Hz period estimate (tab context raises the ceiling for a high capo)
  ──▶ YIN confidence (reject below 0.65) + octave/harmonic guard
  ──▶ log-frequency smoothing
  ──▶ locked Auto target (two-reading hysteresis) + cents
  ──▶ SwiftUI readout
```

`AudioToTab/Tuner/PitchDetector.swift` is pure: it has no AVFoundation or
SwiftUI dependency, which is why it can be compiled and exercised in CI. It
removes DC, rejects frames below an RMS floor, computes the cumulative mean
normalized difference, takes the first strong period, interpolates the period
to a sub-sample value, and converts it to a frequency. It reports the YIN
confidence and uses a direct spectral magnitude check at half and double the
candidate frequency: a real lower octave wins over a strong second harmonic, and
a candidate with almost no energy at its own frequency can be promoted to a
stronger upper octave. Its free-tuner 55–400 Hz
search range covers Drop B's low B1 through the custom editor's G4 ceiling,
while rejecting most background hiss and higher harmonics. A tab context passes
a higher upper bound only for the capo-shifted targets, up to E5 at capo 12.

`AudioToTab/Tuner/GuitarTuner.swift` owns the audio session and engine. It
starts the engine only after microphone permission is granted and uses
`.record` / `.measurement`, so input processing is kept out of the pitch path.
The tap copies the buffer before hopping to the main actor; the detector runs off
the main actor. A generation counter prevents a late result from a previous
session being applied after the user closes and reopens the tuner. Only one
analysis is in flight at a time, so a slow detector drops frames instead of
building a queue.

## Reference tone

Tapping **Play [note] reference** stops the tuner first, then plays a two-second
harmonic-rich tone at that string's target pitch through the speaker. In the
tab context the target is the capo-shifted sounding pitch, so the reference
matches the gauge instead of the open string. The
tuner's input engine and tap are gone while the tone sounds, so the detector
cannot hear the speaker and feed a false reading back into the gauge. The
harmonic content is deliberate: a phone speaker cannot reproduce the low E
fundamental usefully, so the upper partials carry the pitch.

When the tone ends, or **Stop reference** is tapped, the tone player deactivates
its `.playback` session. When microphone access is available the tuner restarts
its `.record` session; the old reading is gone, so Auto returns to **Listening…**
instead of staying locked to the reference. A manual string choice is unchanged.
The reference tone also works when microphone access is denied if a string is
selected manually; it does not need the microphone, and the action does not
promise a microphone restart that cannot happen.

The entry screen disables the tuner while a recording or transcription is in
progress. Opening the tuner stops any tab or original playback first. Closing it
deactivates the audio session, which releases the microphone and lets other
audio resume.

The tuner observes audio-session interruptions, route changes,
`AVAudioEngineConfigurationChange`, and the media-server lost/reset
notifications. A phone call or Siri stops the engine and offers **Try again**;
when iOS says the interruption can resume, it restarts automatically. A
headphone or input route change rebuilds the engine and tap against the new
input, and a media-server reset rebuilds it once the server returns. Every
scheduled restart carries the generation of the session that scheduled it, so
closing the sheet or backgrounding the app cancels the restart instead of
reopening the microphone. These paths are compiled and source-checked, but
remain part of the U6/U7 device pass.

## Permissions and privacy

The target already declares `NSMicrophoneUsageDescription`; the usage string now
mentions both recording and tuning. Tuner audio never enters the library, the
share extension, ShazamKit, or the network.

## Verification

The pure detector has a compiled test at `Tests/PitchDetectorTests.swift`. CI
compiles and runs it on every push and every branch run, not just locally. It
generates sine tones at all six standard open-string frequencies, checks the
detected frequency in cents, confirms string matching and note labels, checks a
harmonic-rich low E, and rejects silence. It also checks that Drop D lowers only
the sixth string, that half-step down is exactly 100 cents below every standard
string, that the flat note names are used, and that the tuning order is stable.
It also feeds Drop D's 73.4 Hz low D and half-step-down's 77.8 Hz low E♭ through
the YIN detector and the automatic string matcher, and checks the string-number
lookup used when a manual selection survives a tuning change.

The custom tests build six-note Drop C and Drop B tunings, feed every open
string through the 55 Hz-floor detector, confirm the automatic matcher, check the
editor's A1–G4 menu bounds, and round-trip definitions and the active selection
through a throwaway `UserDefaults` suite. They also confirm corrupt or incomplete
records are ignored and that using a custom tuning never mutates
`GuitarTuning.standard`. The standard tab-arrangement tests are unchanged, which
is the guard that the arranger still uses its standard `Fretboard`.

The capo tests confirm that the tab context is standard-only, clamps to the
tab's 0–12 capo range, leaves zero-capo targets unchanged, and shifts all six
targets by the capo (capo 2's low string is F♯2; capo 12's high string is E5).
They also detect the high E5 with the raised tab-context ceiling, while the free
tuner keeps 55–400 Hz. The new pure tests bound YIN confidence, reject aperiodic
noise, make a dominant second harmonic stay on the low E, keep a clean second
string from being lowered, and exercise the Auto lock through its one-reading
hold, two-reading switch, silence-broken challenger sequence, close-tie margin,
manual-vs-lock resolution, reset and capo targets. A behavior test then drives
the pure target state end to end: with Auto locked to the low E, an A-string
reading must show **+500 cents** and keep the E2 reference; the second A reading
must move both to A2 and re-zero the gauge; a manual high E must move both
targets again (a low E reading then shows −2400 cents); an invalid manual number
must fall back to the lock; and a silent frame must keep the target and
reference in place.

The reference tone's sample math is tested for length, peak and fade edges, but
the custom editor, persistence across a real app relaunch, the microphone,
`AVAudioEngine`, permission flow, route changes, menu interaction and rendered UI
remain device checks. U11 covers the editor, relaunch persistence and Drop C/B;
U12 covers the result's capo-tuner action and both open-string paths. Neither has
been run.

A tuning switch clears the previous reading and discards any analysis already in
flight, so the gauge never judges one tuning's pitch against another tuning's
target. A manual string choice follows its string number into the new tuning;
automatic mode retargets through the lock as new readings arrive.

Device checks are listed as U1–U12 in [DEVICE-SMOKE.md](DEVICE-SMOKE.md), and
D1–D2 cover installing and updating the free sideload build. Until
those pass on a signed build, the live path, custom editor, Drop C/B tuning and
the result's capo-tuner action are source-checked and pure-tested but **not
device-verified**.
