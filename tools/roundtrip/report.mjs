// Markdown rendering for the round-trip bench. Kept apart from the runner so the
// report's wording can be read and changed without touching inference.

import { wilsonLower } from "./metrics.mjs";

const NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

function midiName(midi) {
  return `${NAMES[((midi % 12) + 12) % 12]}${Math.floor(midi / 12) - 1}`;
}

const percent = (value) => (Number.isFinite(value) ? `${(value * 100).toFixed(1)}%` : "—");

function milliseconds(value) {
  return value === null || value === undefined ? "—" : `${(value * 1000).toFixed(1)} ms`;
}

export function buildMarkdown(report) {
  const strictMs = Math.round(report.tolerance * 1000);
  const looseMs = Math.round(report.looseTolerance * 1000);
  const lines = [];

  lines.push("# Round-trip accuracy bench");
  lines.push("");
  lines.push("Known tab → JavaScript port of `TabAudioRenderer` → 22.05 kHz mono → "
    + "Basic Pitch (ONNX) → notes.");
  lines.push("");
  lines.push(`**Proxy runtime:** the app's Swift renderer and Core ML path are not executed here; `
    + "this bench renders with a JavaScript transliteration of the synth and runs Spotify's "
    + "official ONNX export of the same weights.");
  lines.push("");
  lines.push(`Generated ${report.generated} · model \`${report.model.name}\` `
    + `(${report.model.bytes.toLocaleString("en-US")} bytes, sha256 \`${report.model.sha256.slice(0, 16)}…\`)`);
  lines.push(`Scope: ${report.scope} · matching ±${strictMs} ms (${looseMs} ms tolerant)`);
  lines.push(`Command: \`${report.invocation}\``);
  lines.push("");
  lines.push(`**${report.totals.clips} clips · ${report.totals.seconds.toFixed(1)} s of audio · `
    + `${report.totals.truth} scripted notes · ${report.totals.detected} detected**`);
  lines.push("");
  lines.push(`At ±${strictMs} ms: **precision ${percent(report.totals.precision)} · `
    + `recall ${percent(report.totals.recall)} · F1 ${percent(report.totals.f1)}**.`);
  lines.push("");
  lines.push(`At ±${looseMs} ms (timing-tolerant): **precision ${percent(report.totals.loosePrecision)} · `
    + `recall ${percent(report.totals.looseRecall)} · F1 ${percent(report.totals.looseF1)}**.`);
  lines.push("");
  lines.push(`Timing of the strictly matched notes: median absolute error `
    + `${(report.totals.onset.median * 1000).toFixed(1)} ms, 90th percentile `
    + `${(report.totals.onset.p90 * 1000).toFixed(1)} ms, bias `
    + `${(report.totals.onset.signedMedian * 1000).toFixed(1)} ms (negative = early).`);
  lines.push("");
  if (report.ambiguity.strict + report.ambiguity.loose > 0) {
    lines.push(`Matching is one-to-one and nearest-first. ${report.ambiguity.strict} same-pitch pairs are `
      + `closer than the strict window and ${report.ambiguity.loose} closer than the tolerant one, so a `
      + "fast repeated pitch is inherently ambiguous; the tab's onset order is not consulted.");
  } else {
    lines.push("Matching is one-to-one and nearest-first; no same-pitch pairs fall inside either window, "
      + "so pitch and timing are unambiguous here.");
  }
  lines.push("");

  const perfect = report.byType.filter((type) => type.truth > 0 && type.falseNegatives === 0);
  const noteCounts = report.byType.map((type) => type.truth);
  const noteRange = Math.min(...noteCounts) === Math.max(...noteCounts)
    ? `${Math.min(...noteCounts)}`
    : `${Math.min(...noteCounts)}–${Math.max(...noteCounts)}`;
  if (perfect.length > 0) {
    const bounds = perfect
      .map((type) => `${Math.round(wilsonLower(type.truePositives, type.truth) * 100)}% for ${type.truePositives}/${type.truth}`)
      .join(" and ");
    lines.push(`A perfect score is still an estimate: the 95% Wilson lower bound is ${bounds}. `
      + `With ${noteRange} scripted notes per type, treat the ranking as indicative, not precise.`);
    lines.push("");
  }

  lines.push("## By clip type");
  lines.push("");
  lines.push(`| Clip type | Clips | Truth | TP | FP | FN | Precision ±${strictMs} ms | `
    + `Recall ±${strictMs} ms | Precision ±${looseMs} ms | Recall ±${looseMs} ms | Onset median |`);
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const type of report.byType) {
    lines.push(`| ${type.label} | ${type.clips} | ${type.truth} | ${type.truePositives} | `
      + `${type.falsePositives} | ${type.falseNegatives} | ${percent(type.precision)} | `
      + `${percent(type.recall)} | ${percent(type.loosePrecision)} | ${percent(type.looseRecall)} | `
      + `${milliseconds(type.onset.median)} |`);
  }
  lines.push(`| **All clips** | ${report.totals.clips} | ${report.totals.truth} | `
    + `${report.totals.truePositives} | ${report.totals.falsePositives} | ${report.totals.falseNegatives} | `
    + `${percent(report.totals.precision)} | ${percent(report.totals.recall)} | `
    + `${percent(report.totals.loosePrecision)} | ${percent(report.totals.looseRecall)} | `
    + `${milliseconds(report.totals.onset.median)} |`);
  lines.push("");

  if (report.melody) {
    lines.push("## Melody mode");
    lines.push("");
    lines.push("The dense-mix clips carry an explicit melody annotation. The melody extractor receives "
      + "the detected note events and returns one note per attack; these figures score that "
      + "selection against the annotated tune, not the final tab layout. Tune precision counts "
      + "selected notes that are not the annotated melody as false positives. The two accompaniment "
      + `drop columns use the strict ±${strictMs} ms window: one is end-to-end, the other conditions on `
      + "accompaniment notes the detector reported.");
    lines.push("");
    lines.push(`*Tune detected* is how many annotated melody notes the full-mix detector reported inside the strict ±${strictMs} ms window; *selected / detected* is the extractor's recall among those notes, shown as — when the detector supplied none. End-to-end tune recall, by contrast, uses all scripted melody notes.`);
    lines.push("");
    lines.push(`| Clip type | Clips | Melody notes | Tune detected | Selected / detected | Selected | Tune TP | Tune FP | Tune FN | `
      + `Tune precision ±${strictMs} ms | Tune recall ±${strictMs} ms | Accompaniment notes | Accompaniment detected | Kept | Dropped / detected | Dropped / scripted |`);
    lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
    for (const type of report.melody.byType) {
      lines.push(`| ${type.label} | ${type.clips} | ${type.truth} | ${type.available} | `
        + `${percent(type.selectionRecall)} | ${type.selected} | ${type.truePositives} | ${type.falsePositives} | `
        + `${type.falseNegatives} | ${percent(type.precision)} | ${percent(type.recall)} | `
        + `${type.accompanimentTruth} | ${type.accompanimentAvailable} | ${type.accompanimentKept} | `
        + `${percent(type.accompanimentDroppedOfDetected)} | ${percent(type.accompanimentDropped)} |`);
    }
    const melodyTotals = report.melody.totals;
    lines.push(`| **All melody clips** | ${melodyTotals.clips} | ${melodyTotals.truth} | ${melodyTotals.available} | `
      + `${percent(melodyTotals.selectionRecall)} | ${melodyTotals.selected} | ${melodyTotals.truePositives} | `
      + `${melodyTotals.falsePositives} | ${melodyTotals.falseNegatives} | ${percent(melodyTotals.precision)} | `
      + `${percent(melodyTotals.recall)} | ${melodyTotals.accompanimentTruth} | ${melodyTotals.accompanimentAvailable} | `
      + `${melodyTotals.accompanimentKept} | ${percent(melodyTotals.accompanimentDroppedOfDetected)} | `
      + `${percent(melodyTotals.accompanimentDropped)} |`);
    lines.push("");
    lines.push("| Clip | Melody notes | Tune detected | Selected / detected | Selected | Tune TP | Tune FP | Tune FN | Precision | Recall | Accompaniment notes | Accompaniment detected | Kept | Dropped / detected | Dropped / scripted |");
    lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
    for (const clip of report.clips.filter((entry) => entry.melody)) {
      const melody = clip.melody;
      lines.push(`| ${clip.id} | ${melody.truth} | ${melody.available} | ${percent(melody.selectionRecall)} | `
        + `${melody.selected} | ${melody.truePositives} | ${melody.falsePositives} | ${melody.falseNegatives} | `
        + `${percent(melody.precision)} | ${percent(melody.recall)} | ${melody.accompanimentTruth} | `
        + `${melody.accompanimentAvailable} | ${melody.accompanimentKept} | `
        + `${percent(melody.accompanimentDroppedOfDetected)} | ${percent(melody.accompanimentDropped)} |`);
    }
    lines.push("");
    lines.push("A high tune recall with a high dropped rate means the extractor found the melody without "
      + "keeping the accompaniment. A low tune precision means the selected line still contains "
      + "notes that are not the annotated tune; a low selected/detected rate means the extractor "
      + "left detected melody notes behind.");
    lines.push("");

    if (report.melody.examples.length > 0) {
      lines.push("### Melody-mode examples");
      lines.push("");
      lines.push("| Clip | Kind | Note | Time |");
      lines.push("| --- | --- | --- | ---: |");
      for (const example of report.melody.examples) {
        lines.push(`| ${example.clip} | ${example.kind} | ${midiName(example.midi)} (MIDI ${example.midi}) | `
          + `${example.start.toFixed(2)} s |`);
      }
      lines.push("");
    }
  }

  lines.push("## Error anatomy");
  lines.push("");
  lines.push(`| Clip type | Missed at ±${strictMs} ms | Same pitch ${strictMs}–${looseMs} ms away | `
    + "No detection | Extra notes | Same pitch nearby | Octave | No nearby note | Other interval |");
  lines.push("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const type of report.byType) {
    lines.push(`| ${type.label} | ${type.falseNegatives} | ${type.lateSamePitch} | ${type.absent} | `
      + `${type.falsePositives} | ${type.extras.samePitch} | ${type.extras.octave} | `
      + `${type.extras.noNearby} | ${type.extras.otherPitch} |`);
  }
  lines.push(`| **All clips** | ${report.totals.falseNegatives} | ${report.totals.lateSamePitch} | `
    + `${report.totals.absent} | ${report.totals.falsePositives} | ${report.totals.extras.samePitch} | `
    + `${report.totals.extras.octave} | ${report.totals.extras.noNearby} | ${report.totals.extras.otherPitch} |`);
  lines.push("");
  lines.push("A *late* miss is a scripted note missed at the strict window whose pitch was detected "
    + "inside the tolerant one — most often a strummed chord reported as one onset. The last four "
    + "columns partition the extra notes: a pitch the tab also plays within 150 ms, an octave from "
    + "a nearby scripted note, no scripted note of any pitch within 150 ms, or another interval.");
  lines.push("");

  lines.push("## Per clip");
  lines.push("");
  lines.push("| Clip | Type | Range | Truth | Detected | TP | FP | FN | Precision | Recall | Onset median |");
  lines.push("| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |");
  for (const clip of report.clips) {
    lines.push(`| ${clip.id} | ${clip.type} | ${midiName(clip.range.min)}–${midiName(clip.range.max)} | `
      + `${clip.truth} | ${clip.detected} | ${clip.truePositives} | ${clip.falsePositives} | `
      + `${clip.falseNegatives} | ${percent(clip.precision)} | ${percent(clip.recall)} | `
      + `${milliseconds(clip.onset.median)} |`);
  }
  lines.push("");
  lines.push(`Per-clip scores above use the ±${strictMs} ms window; \`report.json\` also carries each `
    + `clip's ±${looseMs} ms figures.`);
  lines.push("");

  if (report.examples.length > 0) {
    lines.push("## Example failures");
    lines.push("");
    lines.push("| Clip | Kind | Note | Time |");
    lines.push("| --- | --- | --- | ---: |");
    for (const example of report.examples) {
      lines.push(`| ${example.clip} | ${example.kind} | ${midiName(example.midi)} (MIDI ${example.midi}) | `
        + `${example.start.toFixed(2)} s |`);
    }
    lines.push("");
    lines.push("Representative first misses and extras; the complete lists are in `report.json`.");
    lines.push("");
  }

  lines.push("## How the score is computed");
  lines.push("");
  lines.push("- **Ground truth** is the tab itself: `tools/roundtrip/clips.mjs` writes every note as");
  lines.push("  string, fret and onset. Nothing in the app's arranger or renderer is involved.");
  lines.push("- **Audio** is rendered by a line-for-line JavaScript transliteration of");
  lines.push("  `AudioToTab/Playback/TabAudioRenderer.swift`: same 12 voices, same allpass fractional");
  lines.push("  delay, same seeded noise excitation, same feedback filter and soft clip, at 44.1 kHz.");
  lines.push("  It is then decimated 2:1 with a Kaiser-windowed low-pass to the 22.05 kHz mono the");
  lines.push("  app hands the model (`AVAssetReader` does that conversion on device).");
  lines.push("- **The model** is Spotify's official `nmp.onnx` export from basic-pitch 0.4.0 — the same");
  lines.push("  weights as the bundled `nmp.mlpackage`. Windowing and decoding use");
  lines.push("  `tools/golden/decode-mirror.mjs`, the mirror already checked against TensorFlow and");
  lines.push("  basic-pitch by `tools/decoder-parity.mjs` and `tools/onnx-parity.mjs`.");
  lines.push(`- **A detection counts** when it has the same MIDI number and an onset within ${strictMs} ms`);
  lines.push("  of the scripted note. Precision = TP / (TP + FP); recall = TP / (TP + FN).");
  lines.push(`- **The timing-tolerant pass** repeats the match at ±${looseMs} ms. It separates missing`);
  lines.push("  pitches from late onsets: a strummed chord is often reported at the first string's");
  lines.push("  attack, so its upper voices land 50–80 ms after their scripted onset. Because it is");
  lines.push("  wider, it can assign a detection across a fast repeated pitch; read it as an upper bound.");
  lines.push("- **Onset median** is the median absolute timing error of strictly matched detections.");
  lines.push("");

  lines.push("## What it does and does not prove");
  lines.push("");
  lines.push("- **It is a proxy for the shipped path.** The synth is JavaScript, and inference runs");
  lines.push("  through ONNX Runtime rather than Core ML. The ONNX activations agree with the");
  lines.push("  TensorFlow reference to 1.8e-4 and the decoder matches basic-pitch note-for-note on");
  lines.push("  the fixture, but the Swift renderer and Core ML model are never executed.");
  lines.push("- These are clean synthetic plucks with no room, no noise and one fixed timbre. Onset");
  lines.push("  detection is therefore easier than on a phone recording, but the excitation is brighter");
  lines.push("  and more harmonically dense than a real pluck, which probably makes the extra-note rate");
  lines.push("  pessimistic. Recall is the more transferable number; precision is closer to a floor.");
  lines.push(`- The report covers ${report.totals.clips} clips and ${report.totals.truth} scripted notes `
    + `(${noteRange} per type). These are point estimates. A 100% figure is not a guarantee for new material.`);
  lines.push("- It measures note detection and, for the dense-mix clips, melody selection and");
  lines.push("  accompaniment retention. String/fret assignment, tab layout, chord names and playback are");
  lines.push("  downstream and scored separately (or not at all).");
  lines.push("- The synth is polyphonic and lets notes ring, so chords and arpeggios do overlap;");
  lines.push("  but it has no bends, slides, palm mutes or picking dynamics.");
  lines.push("- The JavaScript synth has never been diffed sample-for-sample against the Swift");
  lines.push("  renderer — there is no Swift toolchain on this host. `--self-test` checks the port's");
  lines.push("  tuning at E2, A4 and E6, its determinism, its soft clip and the decimator.");
  lines.push("");

  if (report.selfTests.length > 0) {
    const failed = report.selfTests.filter((test) => !test.pass);
    lines.push(`Self-test: ${report.selfTests.length - failed.length}/${report.selfTests.length} checks passed.`);
  }

  return lines.join("\n");
}
