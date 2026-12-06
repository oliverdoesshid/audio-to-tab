// Round-trip accuracy bench: known tab -> the app's plucked-string synth ->
// Basic Pitch -> decoded notes, scored against the tab.
//
//   bun tools/roundtrip/bench.mjs <path to nmp.onnx>
//   bun tools/roundtrip/bench.mjs <path to nmp.onnx> --wav tools/roundtrip/audio
//   bun tools/roundtrip/bench.mjs <path to nmp.onnx> --type open-chords
//   bun tools/roundtrip/bench.mjs --self-test
//
// basic-pitch ships the ONNX export at
//   <site-packages>/basic_pitch/saved_models/icassp_2022/nmp.onnx
//
// The synth is a transliteration of TabAudioRenderer.swift and the decoder is
// the same mirror used by tools/decoder-parity.mjs and tools/onnx-parity.mjs,
// so the only new code under test is the clip catalogue and the scoring.
//
// A full run with the default tolerance writes tools/roundtrip/report.md and
// report.json. A filtered or custom-tolerance run writes report-<scope>-<ms>ms.*
// instead, so a quick check cannot silently replace the report the README cites.

import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import * as ort from "onnxruntime-node";
import {
  AUDIO_N_SAMPLES,
  BINS,
  FFT_HOP,
  FRAMES_PER_WINDOW,
  HOP,
  KEPT,
  OVERLAP,
  PAD_FRONT,
  decodeNotes,
  modelFrameCount,
} from "../golden/decode-mirror.mjs";
import { CLIPS, CLIP_TYPES, OPEN } from "./clips.mjs";
import { rates, score, statistics } from "./metrics.mjs";
import { buildMarkdown } from "./report.mjs";
import {
  MODEL_SAMPLE_RATE,
  SAMPLE_RATE,
  measureFrequency,
  renderNotes,
  toModelRate,
  toWav,
} from "./synth.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));

// The ICASSP-2022 ONNX export names its maps by call-site index. The mapping is
// established by tools/onnx-parity.mjs against the TensorFlow fixture, not by
// the names themselves; these constants are checked for presence below.
const NOTE_OUTPUT = "StatefulPartitionedCall:1";
const ONSET_OUTPUT = "StatefulPartitionedCall:2";
const DEFAULT_TOLERANCE = 0.05;

const percent = (value) => (Number.isFinite(value) ? `${(value * 100).toFixed(1)}%` : "—");

// ------------------------------------------------------------------ audio

function padAudio(samples) {
  const padded = new Float32Array(PAD_FRONT + samples.length);
  padded.set(samples, PAD_FRONT);
  const windows = Math.ceil(padded.length / HOP);
  const required = (windows - 1) * HOP + AUDIO_N_SAMPLES;
  const buffer = new Float32Array(Math.max(padded.length, required));
  buffer.set(padded);
  return { buffer, windows };
}

function stitch(windowMatrices, windows, frameCount) {
  const rows = new Float32Array(frameCount * BINS);
  for (let w = 0; w < windows; w += 1) {
    const matrix = windowMatrices[w];
    for (let frame = 0; frame < KEPT; frame += 1) {
      const target = w * KEPT + frame;
      if (target >= frameCount) break;
      const source = (OVERLAP / 2 + frame) * BINS;
      rows.set(matrix.subarray(source, source + BINS), target * BINS);
    }
  }
  return rows;
}

function matrix(tensor, label) {
  if (!tensor) throw new Error(`the model returned no ${label} output`);
  if (tensor.dims.length !== 3 || tensor.dims[1] !== FRAMES_PER_WINDOW || tensor.dims[2] !== BINS) {
    throw new Error(`unexpected ${label} shape ${JSON.stringify(tensor.dims)}`);
  }
  return tensor.data;
}

async function transcribe(session, samples) {
  const { buffer, windows } = padAudio(samples);
  const notes = [];
  const onsets = [];
  const inputName = session.inputNames[0];

  for (let windowIndex = 0; windowIndex < windows; windowIndex += 1) {
    const window = buffer.slice(windowIndex * HOP, windowIndex * HOP + AUDIO_N_SAMPLES);
    const feeds = {
      [inputName]: new ort.Tensor("float32", window, [1, AUDIO_N_SAMPLES, 1]),
    };
    const result = await session.run(feeds);
    notes.push(matrix(result[NOTE_OUTPUT], "note"));
    onsets.push(matrix(result[ONSET_OUTPUT], "onset"));
  }

  const frameCount = Math.min(windows * KEPT, modelFrameCount(samples.length));
  return {
    frameCount,
    frames: stitch(notes, windows, frameCount),
    onsets: stitch(onsets, windows, frameCount),
  };
}

// ------------------------------------------------------------------ checks

const checks = [];
function check(name, condition, detail = "") {
  const pass = Boolean(condition);
  checks.push({ name, pass, detail });
  console.log(`  ${pass ? "PASS" : "FAIL"}  ${name}${detail ? ` — ${detail}` : ""}`);
  if (!pass) process.exitCode = 1;
}

/** Same-pitch pairs closer than twice the matching window are inherently ambiguous. */
function countSamePitchPairs(clipList, tolerance) {
  let pairs = 0;
  for (const clip of clipList) {
    const sorted = [...clip.notes].sort((a, b) => a.start - b.start);
    for (let first = 0; first < sorted.length; first += 1) {
      for (let second = first + 1; second < sorted.length; second += 1) {
        if (sorted[second].midi !== sorted[first].midi) continue;
        if (sorted[second].start - sorted[first].start < 2 * tolerance) pairs += 1;
      }
    }
  }
  return pairs;
}

function validateClips() {
  let notes = 0;
  for (const clip of CLIPS) {
    for (const note of clip.notes) {
      notes += 1;
      if (!Number.isInteger(note.string) || note.string < 0 || note.string > 5) {
        check(`${clip.type}/${clip.id} string in range`, false, `string ${note.string}`);
      }
      if (note.fret < 0 || note.fret > 17) {
        check(`${clip.type}/${clip.id} fret in range`, false, `fret ${note.fret}`);
      }
      if (OPEN[note.string] + note.fret !== note.midi) {
        check(`${clip.type}/${clip.id} pitch from string and fret`, false,
          `${note.midi} vs ${OPEN[note.string] + note.fret}`);
      }
      if (note.midi < 40 || note.midi > 88) {
        check(`${clip.type}/${clip.id} inside the model range`, false, `MIDI ${note.midi}`);
      }
      if (!(note.end > note.start)) {
        check(`${clip.type}/${clip.id} positive note length`, false, `${note.start}-${note.end}`);
      }
    }
  }
  check("clip catalogue covers every declared type",
    CLIP_TYPES.every((type) => CLIPS.some((clip) => clip.type === type.id)),
    `${CLIP_TYPES.length} types, ${CLIPS.length} clips, ${notes} scripted notes`);

  const clip = (id) => CLIPS.find((entry) => entry.id === id);
  const lowRiff = clip("low-riff");
  check("low-riff stays on the low strings",
    lowRiff && Math.max(...lowRiff.notes.map((note) => note.midi)) <= 57,
    lowRiff ? `top ${Math.max(...lowRiff.notes.map((note) => note.midi))}` : "missing clip");
  const highMelody = clip("high-melody");
  check("high-melody stays in the upper register",
    highMelody && Math.min(...highMelody.notes.map((note) => note.midi)) >= 64,
    highMelody ? `bottom ${Math.min(...highMelody.notes.map((note) => note.midi))}` : "missing clip");
  const high = CLIPS.filter((entry) => entry.type === "high-register").flatMap((entry) => entry.notes);
  check("high-register leads start at B4 or above",
    Math.min(...high.map((note) => note.midi)) >= 71,
    `bottom ${Math.min(...high.map((note) => note.midi))}`);
}

function validateScoring() {
  const truth = [{ midi: 64, start: 1.0, end: 1.5 }];
  const exact = score(truth, [{ midi: 64, start: 1.005, end: 1.5 }], DEFAULT_TOLERANCE, 0.1);
  check("scorer counts an exact detection as a true positive",
    exact.truePositives === 1 && exact.falsePositives === 0 && exact.falseNegatives === 0,
    `${exact.truePositives}/${exact.truePositives + exact.falsePositives}`);

  const late = score(truth, [{ midi: 64, start: 1.07, end: 1.5 }], DEFAULT_TOLERANCE, 0.1);
  check("scorer treats a 70 ms late note as a strict miss and a loose hit",
    late.truePositives === 0 && late.falseNegatives === 1
      && late.lateSamePitch === 1 && late.looseTruePositives === 1,
    `${late.truePositives}/${late.looseTruePositives} strict/loose`);

  const wrong = score(truth, [{ midi: 65, start: 1.0, end: 1.5 }], DEFAULT_TOLERANCE, 0.1);
  check("scorer counts a wrong pitch as an extra",
    wrong.falsePositives === 1 && wrong.extras.otherPitch === 1 && wrong.recall === 0,
    `${wrong.falsePositives} extra, recall ${wrong.recall.toFixed(2)}`);

  const doubled = score(
    truth,
    [{ midi: 64, start: 1.0, end: 1.5 }, { midi: 64, start: 1.02, end: 1.5 }],
    DEFAULT_TOLERANCE,
    0.1,
  );
  check("scorer counts a doubled detection as a same-pitch extra",
    doubled.truePositives === 1 && doubled.extras.samePitch === 1 && doubled.precision === 0.5,
    `${doubled.truePositives} TP, ${doubled.extras.samePitch} same-pitch extras`);
}

function validateReportScope() {
  const extras = { samePitch: 1, octave: 1, noNearby: 1, otherPitch: 0 };
  const onset = { median: 0.005, meanAbs: 0.007, p90: 0.014, signedMedian: 0.002 };
  const strict = rates(24, 3, 0);
  const type = {
    id: "high-register",
    label: "High-register leads",
    clips: 2,
    truth: 24,
    detected: 24,
    truePositives: 24,
    falsePositives: 3,
    falseNegatives: 0,
    ...strict,
    looseTruePositives: 24,
    looseFalsePositives: 3,
    looseFalseNegatives: 0,
    loosePrecision: strict.precision,
    looseRecall: strict.recall,
    looseF1: strict.f1,
    lateSamePitch: 0,
    absent: 0,
    extras,
    onset,
  };
  const report = {
    generated: "test",
    model: { name: "nmp.onnx", bytes: 1, sha256: "0".repeat(64) },
    scope: "type high-register (2 clips)",
    invocation: "bun tools/roundtrip/bench.mjs <model> --type high-register",
    tolerance: 0.05,
    looseTolerance: 0.1,
    ambiguity: { strict: 0, loose: 0 },
    selfTests: [],
    byType: [type],
    totals: {
      clips: 2,
      seconds: 7,
      truth: 24,
      detected: 24,
      truePositives: 24,
      falsePositives: 3,
      falseNegatives: 0,
      ...strict,
      looseTruePositives: 24,
      looseFalsePositives: 3,
      looseFalseNegatives: 0,
      loosePrecision: strict.precision,
      looseRecall: strict.recall,
      looseF1: strict.f1,
      lateSamePitch: 0,
      absent: 0,
      extras,
      onset,
    },
    clips: [],
    examples: [],
  };

  const markdown = buildMarkdown(report);
  check("filtered report derives its own scope",
    markdown.includes("Scope: type high-register (2 clips)")
      && markdown.includes("2 clips and 24 scripted notes")
      && markdown.includes("With 24 scripted notes per type")
      && markdown.includes("86% for 24/24")
      && !markdown.includes("15–47")
      && !markdown.includes("18 clips")
      && !markdown.includes("two per type"),
    markdown.includes("18 clips") ? "leaked the full-run clip count" : "scope text follows the data");
}

function validateSynth() {
  const testNote = { start: 0.1, end: 1.6, midi: 69, velocity: 0.9 };
  const first = renderNotes([testNote], 2.0);
  const second = renderNotes([testNote], 2.0);
  let identical = first.length === second.length;
  for (let index = 0; identical && index < first.length; index += 1) {
    identical = first[index] === second[index];
  }
  check("synth is deterministic", identical, `${first.length} frames`);

  let peak = 0;
  let finite = true;
  for (const sample of first) {
    if (!Number.isFinite(sample)) finite = false;
    peak = Math.max(peak, Math.abs(sample));
  }
  check("synth produces finite samples", finite);
  check("synth stays below full scale", peak > 0.02 && peak <= 0.9 + 1e-6, `peak ${peak.toFixed(3)}`);

  const cents = (measured, target) => 1200 * Math.log2(measured / target);
  for (const [name, midi] of [["E2", 40], ["A4", 69], ["E6", 88]]) {
    const target = 440 * 2 ** ((midi - 69) / 12);
    const audio = renderNotes([{ start: 0.1, end: 2.2, midi, velocity: 0.9 }], 2.6);
    const fullRate = measureFrequency(audio, SAMPLE_RATE, target);
    const downsampled = toModelRate(audio);
    const modelRate = measureFrequency(downsampled, MODEL_SAMPLE_RATE, target);
    check(`${name} within 5 cents at 44.1 kHz`, Math.abs(cents(fullRate, target)) < 5,
      `${cents(fullRate, target).toFixed(2)} cents (${fullRate.toFixed(2)} Hz)`);
    check(`${name} within 5 cents after the 22.05 kHz decimation`, Math.abs(cents(modelRate, target)) < 5,
      `${cents(modelRate, target).toFixed(2)} cents (${modelRate.toFixed(2)} Hz)`);
  }

  const tone = new Float32Array(SAMPLE_RATE);
  for (let index = 0; index < tone.length; index += 1) {
    tone[index] = 0.5 * Math.sin((2 * Math.PI * 440 * index) / SAMPLE_RATE);
  }
  const toneDown = toModelRate(tone);
  const rms = (samples, start, end) => {
    let sum = 0;
    for (let index = start; index < end; index += 1) sum += samples[index] * samples[index];
    return Math.sqrt(sum / (end - start));
  };
  const levelRatio = rms(toneDown, 1000, toneDown.length - 1000)
    / rms(tone, 2000, tone.length - 2000);
  check("decimator preserves a 440 Hz sine's level within 2%",
    Math.abs(levelRatio - 1) < 0.02, `${(levelRatio * 100).toFixed(2)}%`);
  check("decimation halves the sample count", toneDown.length === Math.floor(tone.length / 2),
    `${tone.length} -> ${toneDown.length}`);

  const dense = renderNotes(
    [40, 47, 52, 55, 59, 64].map((midi, index) => ({ start: index * 0.02, end: 1.8, midi, velocity: 0.9 })),
    2.4,
  );
  let densePeak = 0;
  for (const sample of dense) densePeak = Math.max(densePeak, Math.abs(sample));
  check("dense chord still never exceeds the soft clip", densePeak <= 0.9 + 1e-6, `peak ${densePeak.toFixed(3)}`);

  const wav = toWav(toneDown);
  check("WAV header is 16-bit mono at 22.05 kHz",
    wav.toString("latin1", 0, 4) === "RIFF"
      && wav.toString("latin1", 8, 12) === "WAVE"
      && wav.readUInt16LE(22) === 1
      && wav.readUInt32LE(24) === MODEL_SAMPLE_RATE
      && wav.readUInt16LE(34) === 16
      && wav.readUInt32LE(40) === toneDown.length * 2,
    `${wav.length} bytes`);

  check("bench geometry matches the decoder mirror",
    BINS === 88 && KEPT === 142 && HOP === 36164 && FFT_HOP === 256 && OVERLAP === 30,
    `bins ${BINS}, kept ${KEPT}, hop ${HOP}`);
}

// ------------------------------------------------------------------ scoring

function summarize(rows) {
  const totals = {
    clips: rows.length,
    truth: 0,
    detected: 0,
    truePositives: 0,
    falsePositives: 0,
    falseNegatives: 0,
    looseTruePositives: 0,
    looseFalsePositives: 0,
    looseFalseNegatives: 0,
    lateSamePitch: 0,
    absent: 0,
    extras: { samePitch: 0, octave: 0, noNearby: 0, otherPitch: 0 },
  };
  const errors = [];

  for (const row of rows) {
    totals.truth += row.truth;
    totals.detected += row.detected;
    totals.truePositives += row.truePositives;
    totals.falsePositives += row.falsePositives;
    totals.falseNegatives += row.falseNegatives;
    totals.looseTruePositives += row.looseTruePositives;
    totals.looseFalsePositives += row.looseFalsePositives;
    totals.looseFalseNegatives += row.looseFalseNegatives;
    totals.lateSamePitch += row.lateSamePitch;
    totals.absent += row.absent;
    for (const key of Object.keys(totals.extras)) totals.extras[key] += row.extras[key];
    errors.push(...row.pairs.map((pair) => pair.error));
  }

  const strict = rates(totals.truePositives, totals.falsePositives, totals.falseNegatives);
  const loose = rates(totals.looseTruePositives, totals.looseFalsePositives, totals.looseFalseNegatives);
  return {
    ...totals,
    ...strict,
    loosePrecision: loose.precision,
    looseRecall: loose.recall,
    looseF1: loose.f1,
    onset: statistics(errors),
  };
}

// --------------------------------------------------------------------- main

const argv = process.argv.slice(2);
let modelPath = null;
let outDir = HERE;
let outProvided = false;
let wavDir = null;
let onlyType = null;
let selfTestOnly = false;
let tolerance = DEFAULT_TOLERANCE;

for (let index = 0; index < argv.length; index += 1) {
  const argument = argv[index];
  const readValue = () => {
    const value = argv[index + 1];
    if (value === undefined || value.startsWith("--")) {
      console.error(`${argument} needs a value`);
      process.exit(2);
    }
    index += 1;
    return value;
  };

  if (argument === "--out") {
    outDir = readValue();
    outProvided = true;
  } else if (argument === "--wav") {
    wavDir = readValue();
  } else if (argument === "--type") {
    onlyType = readValue();
  } else if (argument === "--tolerance") {
    tolerance = Number(readValue());
  } else if (argument === "--self-test") {
    selfTestOnly = true;
  } else if (argument.startsWith("--")) {
    console.error(`unknown option ${argument}`);
    process.exit(2);
  } else if (!modelPath) {
    modelPath = argument;
  } else {
    console.error(`unexpected argument ${argument}`);
    process.exit(2);
  }
}

if (!Number.isFinite(tolerance) || tolerance <= 0 || tolerance > 0.1) {
  console.error("--tolerance must be between 0 and 0.1 seconds");
  process.exit(2);
}
const clips = onlyType ? CLIPS.filter((clip) => clip.type === onlyType) : CLIPS.slice();
if (clips.length === 0) {
  console.error(`no clips of type ${onlyType}; types: ${CLIP_TYPES.map((type) => type.id).join(", ")}`);
  process.exit(2);
}
const looseTolerance = Math.min(0.2, tolerance * 2);
const ambiguity = {
  strict: countSamePitchPairs(clips, tolerance),
  loose: countSamePitchPairs(clips, looseTolerance),
};

console.log("\nSelf-tests");
validateClips();
validateScoring();
validateReportScope();
validateSynth();
console.log(`  note    ${ambiguity.strict} same-pitch pairs inside ±${Math.round(tolerance * 1000)} ms, `
  + `${ambiguity.loose} inside ±${Math.round(looseTolerance * 1000)} ms (matching is nearest-first)`);

if (selfTestOnly) {
  const failures = checks.filter((test) => !test.pass);
  console.log(`\n${checks.length - failures.length}/${checks.length} checks passed${failures.length ? `; ${failures.length} failed` : ""}.`);
  process.exit(failures.length ? 1 : 0);
}

if (checks.some((test) => !test.pass)) {
  console.error("\nSelf-tests failed; not running the model.");
  process.exit(1);
}

if (!modelPath) {
  console.error("usage: bun tools/roundtrip/bench.mjs <path to nmp.onnx> [--out DIR] [--wav DIR] [--type TYPE] [--tolerance SECONDS]");
  console.error("       bun tools/roundtrip/bench.mjs --self-test");
  console.error("  basic-pitch ships the model at <site-packages>/basic_pitch/saved_models/icassp_2022/nmp.onnx");
  process.exit(2);
}
if (!existsSync(modelPath)) {
  console.error(`no model at ${modelPath}`);
  process.exit(2);
}

const modelBytes = readFileSync(modelPath);
const modelInfo = {
  name: basename(modelPath),
  bytes: modelBytes.length,
  sha256: createHash("sha256").update(modelBytes).digest("hex"),
};

console.log("\nModel");
const session = await ort.InferenceSession.create(modelPath);
console.log(`  input ${session.inputNames.join(", ")}, outputs ${session.outputNames.join(", ")}`);
for (const name of [NOTE_OUTPUT, ONSET_OUTPUT]) {
  if (!session.outputNames.includes(name)) {
    console.error(`missing output ${name}; found ${session.outputNames.join(", ")}`);
    process.exit(1);
  }
}

if (wavDir) mkdirSync(wavDir, { recursive: true });

const results = [];
const startedAt = Date.now();

for (const clip of clips) {
  const audio = renderNotes(clip.notes, clip.duration);
  const modelAudio = toModelRate(audio);
  if (wavDir) {
    writeFileSync(join(wavDir, `${clip.type}-${clip.id}.wav`), toWav(modelAudio));
  }

  const inference = await transcribe(session, modelAudio);
  const detected = decodeNotes(inference.frames, inference.onsets, inference.frameCount);
  const scored = score(clip.notes, detected, tolerance, looseTolerance);
  const pitches = clip.notes.map((note) => note.midi);
  results.push({
    clip,
    modelAudio,
    range: { min: Math.min(...pitches), max: Math.max(...pitches) },
    ...scored,
  });

  console.log(
    `  ${clip.type}/${clip.id}: ${scored.truePositives}/${scored.truth} matched, `
    + `${scored.falsePositives} extra, precision ${percent(scored.precision)}, recall ${percent(scored.recall)}`,
  );
}

const elapsed = (Date.now() - startedAt) / 1000;
if (results.every((result) => result.detected === 0)) {
  console.error("\nEvery clip decoded to zero notes. The output map names are probably swapped.");
  process.exit(1);
}

const byType = CLIP_TYPES
  .map((type) => {
    const rows = results.filter((result) => result.clip.type === type.id);
    return rows.length === 0 ? null : { ...type, ...summarize(rows) };
  })
  .filter(Boolean);

const totals = {
  ...summarize(results),
  seconds: results.reduce((sum, result) => sum + result.modelAudio.length / MODEL_SAMPLE_RATE, 0),
};

const invariants = [];
for (const result of results) {
  if (result.truePositives + result.falsePositives !== result.detected) {
    invariants.push(`${result.clip.id}: TP + FP != detected`);
  }
  if (result.truePositives + result.falseNegatives !== result.truth) {
    invariants.push(`${result.clip.id}: TP + FN != truth`);
  }
  if (result.extras.samePitch + result.extras.octave + result.extras.noNearby + result.extras.otherPitch
    !== result.falsePositives) {
    invariants.push(`${result.clip.id}: extra categories do not partition FP`);
  }
  if (result.lateSamePitch + result.absent !== result.falseNegatives) {
    invariants.push(`${result.clip.id}: late + absent != FN`);
  }
}
check("score invariants hold for every clip", invariants.length === 0, invariants.slice(0, 3).join("; "));
if (invariants.length > 0) {
  console.error("\nScoring invariants failed; not writing a report.");
  process.exit(1);
}

const examples = [];
for (const result of results) {
  for (const note of result.missed) {
    if (examples.length >= 18) break;
    examples.push({ clip: `${result.clip.type}/${result.clip.id}`, kind: "missed", midi: note.midi, start: note.start });
  }
}
for (const result of results) {
  for (const note of result.extra) {
    if (examples.length >= 24) break;
    examples.push({ clip: `${result.clip.type}/${result.clip.id}`, kind: "extra", midi: note.midi, start: note.start });
  }
}

const canonical = !onlyType && tolerance === DEFAULT_TOLERANCE;
const suffix = canonical || outProvided
  ? ""
  : `-${onlyType ?? "all"}-${Math.round(tolerance * 1000)}ms`;

const report = {
  generated: new Date().toISOString().replace("T", " ").slice(0, 19) + " UTC",
  model: modelInfo,
  scope: onlyType
    ? `type ${onlyType} (${clips.length} clips)`
    : `all ${CLIP_TYPES.length} types (${clips.length} clips)`,
  invocation: `bun tools/roundtrip/bench.mjs <model>`
    + (onlyType ? ` --type ${onlyType}` : "")
    + (tolerance !== DEFAULT_TOLERANCE ? ` --tolerance ${tolerance}` : ""),
  tolerance,
  looseTolerance,
  ambiguity,
  selfTests: checks,
  byType,
  totals,
  clips: results.map((result) => ({
    type: result.clip.type,
    id: result.clip.id,
    summary: result.clip.summary,
    duration: result.clip.duration,
    range: result.range,
    truth: result.truth,
    detected: result.detected,
    truePositives: result.truePositives,
    falsePositives: result.falsePositives,
    falseNegatives: result.falseNegatives,
    precision: result.precision,
    recall: result.recall,
    f1: result.f1,
    loosePrecision: result.loosePrecision,
    looseRecall: result.looseRecall,
    looseF1: result.looseF1,
    lateSamePitch: result.lateSamePitch,
    absent: result.absent,
    onset: result.onset,
    extras: result.extras,
    missed: result.missed.map((note) => ({ midi: note.midi, start: note.start, end: note.end })),
    extra: result.extra.map((note) => ({ midi: note.midi, start: note.start, end: note.end })),
  })),
  examples,
};

mkdirSync(outDir, { recursive: true });
const markdownPath = join(outDir, `report${suffix}.md`);
const jsonPath = join(outDir, `report${suffix}.json`);
writeFileSync(markdownPath, buildMarkdown(report) + "\n");
writeFileSync(jsonPath, JSON.stringify(report, null, 2) + "\n");

console.log("\nBy clip type");
for (const type of byType) {
  console.log(`  ${type.label}: ${percent(type.precision)} precision, ${percent(type.recall)} recall `
    + `(±${Math.round(tolerance * 1000)} ms), ${percent(type.loosePrecision)} / ${percent(type.looseRecall)} `
    + `(±${Math.round(looseTolerance * 1000)} ms), ${type.truePositives}/${type.truth} notes`);
}
console.log(`\nOverall: precision ${percent(totals.precision)}, recall ${percent(totals.recall)} `
  + `at ±${Math.round(tolerance * 1000)} ms; ${percent(totals.loosePrecision)} / ${percent(totals.looseRecall)} `
  + `at ±${Math.round(looseTolerance * 1000)} ms; ${totals.clips} clips (${totals.seconds.toFixed(1)} s audio) in ${elapsed.toFixed(1)} s.`);
console.log(`Wrote ${markdownPath} and ${jsonPath}.`);
console.log(`Onset error: median ${(totals.onset.median * 1000).toFixed(1)} ms, `
  + `mean |error| ${(totals.onset.meanAbs * 1000).toFixed(1)} ms, p90 ${(totals.onset.p90 * 1000).toFixed(1)} ms.`);

const failed = checks.filter((test) => !test.pass);
if (failed.length) {
  console.error(`\n${failed.length} self-test(s) failed.`);
  process.exit(1);
}
