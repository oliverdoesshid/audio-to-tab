// Independent cross-check of the transcription port, without a Mac.
//
// Runs Spotify's own ONNX export of the ICASSP 2022 model through onnxruntime,
// stitches the activations exactly the way BasicPitchPipeline.swift does, decodes
// them with the line-for-line mirror of the Swift decoder, and diffs the resulting
// notes against two oracles:
//
//   1. basic-pitch's own note list for the same audio (tools/golden/riff.reference.json)
//   2. the notes the same decoder produces from the TensorFlow activations
//      (tools/golden/riff.activations.bin)
//
// Nothing in the Swift app runs here, so a wrong window, a wrong frame offset or a
// transposed matrix shows up as a note diff instead of staying hidden behind the
// fixture. The two runtimes are independent: ONNX Runtime here, TensorFlow for the
// reference.
//
//   bun tools/onnx-parity.mjs <path to nmp.onnx>
//
// basic-pitch ships the file at
//   <site-packages>/basic_pitch/saved_models/icassp_2022/nmp.onnx

import { readFileSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import * as ort from "onnxruntime-node";
import { decodeNotes, frameTime, modelFrameCount } from "./golden/decode-mirror.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const GOLDEN = join(HERE, "golden");

// Mirrors BasicPitchPipeline.swift.
const SAMPLE_RATE = 22050;
const AUDIO_N_SAMPLES = 43844;
const FFT_HOP = 256;
const FRAMES_PER_WINDOW = 172;
const OVERLAP = 30;
const KEPT = FRAMES_PER_WINDOW - OVERLAP;
const HOP = AUDIO_N_SAMPLES - OVERLAP * FFT_HOP;
const PAD_FRONT = (OVERLAP * FFT_HOP) / 2;
const FIRST_KEPT = OVERLAP / 2;
const BINS = 88;
const CONTOUR_BINS = 264;
// The fixture was captured with basic-pitch's frequency bounds applied, so bins
// outside MIDI 40..88 are exactly zero there. The Swift decoder masks the same bins
// itself before decoding, so that range is the only place the matrices are comparable.
const LOW_BIN = 19;
const HIGH_BIN = 68;
const ACTIVATION_TOLERANCE = 0.001;

const START_TOLERANCE = 0.02;
const END_TOLERANCE = 0.05;

// ------------------------------------------------------------------ fixtures

function readWav(path) {
  const raw = readFileSync(path);
  const ascii = (start) => raw.toString("latin1", start, start + 4);
  if (ascii(0) !== "RIFF" || ascii(8) !== "WAVE") throw new Error(`${path} is not a RIFF/WAVE file`);

  let offset = 12;
  let format = null;
  let data = null;
  while (offset + 8 <= raw.length) {
    const id = ascii(offset);
    const size = raw.readUInt32LE(offset + 4);
    const body = offset + 8;
    if (id === "fmt ") {
      format = {
        encoding: raw.readUInt16LE(body),
        channels: raw.readUInt16LE(body + 2),
        sampleRate: raw.readUInt32LE(body + 4),
        bits: raw.readUInt16LE(body + 14),
      };
    } else if (id === "data") {
      data = { start: body, size: Math.min(size, Math.max(0, raw.length - body)) };
    }
    offset = body + size + (size % 2);
  }
  if (!format || !data) throw new Error(`${path} has no fmt/data chunk`);
  if (format.encoding !== 1 || format.bits !== 16 || format.channels !== 1) {
    throw new Error("expected 16-bit mono PCM");
  }
  if (format.sampleRate !== SAMPLE_RATE) throw new Error(`expected ${SAMPLE_RATE} Hz`);

  const frames = Math.floor(data.size / 2);
  const samples = new Float32Array(frames);
  for (let i = 0; i < frames; i += 1) {
    samples[i] = raw.readInt16LE(data.start + i * 2) / 32768;
  }
  return samples;
}

function loadGolden() {
  const reference = JSON.parse(readFileSync(join(GOLDEN, "riff.reference.json"), "utf8"));
  const raw = readFileSync(join(GOLDEN, "riff.activations.bin"));
  const floats = new Float32Array(raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength));
  const size = reference.frameCount * reference.bins;
  return {
    reference,
    frames: floats.subarray(0, size),
    onsets: floats.subarray(size, size * 2),
  };
}

// ------------------------------------------------------------------ inference

/** Front pad, per-window slice, and tail pad, as the Swift pipeline sets it up. */
function padAudio(samples) {
  const padded = new Float32Array(PAD_FRONT + samples.length);
  padded.set(samples, PAD_FRONT);
  const windows = Math.ceil(padded.length / HOP);
  const required = (windows - 1) * HOP + AUDIO_N_SAMPLES;
  const buffer = new Float32Array(Math.max(padded.length, required));
  buffer.set(padded);
  return { buffer, windows };
}

/** Keeps frames 15..157 of every window, which is how the 30-frame overlap is split. */
function stitch(windowMatrices, windows, frameCount) {
  const rows = new Float32Array(frameCount * BINS);
  for (let w = 0; w < windows; w += 1) {
    const matrix = windowMatrices[w];
    for (let frame = 0; frame < KEPT; frame += 1) {
      const target = w * KEPT + frame;
      if (target >= frameCount) break;
      const source = (FIRST_KEPT + frame) * BINS;
      rows.set(matrix.subarray(source, source + BINS), target * BINS);
    }
  }
  return rows;
}

function toMatrix(tensor, bins) {
  const data = tensor.data;
  if (tensor.dims.length !== 3 || tensor.dims[1] !== FRAMES_PER_WINDOW || tensor.dims[2] !== bins) {
    throw new Error(`unexpected output shape ${JSON.stringify(tensor.dims)} for a ${bins}-bin matrix`);
  }
  return data;
}

async function run(session, samples) {
  const { buffer, windows } = padAudio(samples);
  const inputName = session.inputNames[0];
  const matrices = { noteA: [], noteB: [], contour: [] };
  const binNames = [];

  for (let w = 0; w < windows; w += 1) {
    const window = buffer.slice(w * HOP, w * HOP + AUDIO_N_SAMPLES);
    const feeds = { [inputName]: new ort.Tensor("float32", window, [1, AUDIO_N_SAMPLES, 1]) };
    const result = await session.run(feeds);

    for (const name of session.outputNames) {
      const tensor = result[name];
      if (tensor.dims[2] === CONTOUR_BINS) {
        matrices.contour.push(tensor);
      } else if (matrices.noteA.length === w) {
        matrices.noteA.push(toMatrix(tensor, BINS));
        binNames[0] = name;
      } else {
        matrices.noteB.push(toMatrix(tensor, BINS));
        binNames[1] = name;
      }
    }
  }
  return { windows, noteA: matrices.noteA, noteB: matrices.noteB, binNames };
}

// ------------------------------------------------------------------ comparing

/** Row-major frame x bin matrices, optionally restricted to a range of bins. */
function stats(actual, expected, low = 0, high = BINS) {
  let max = 0;
  let sum = 0;
  let big = 0;
  let count = 0;
  const frames = Math.floor(Math.min(actual.length, expected.length) / BINS);
  for (let frame = 0; frame < frames; frame += 1) {
    const base = frame * BINS;
    for (let bin = low; bin < high; bin += 1) {
      const diff = Math.abs(actual[base + bin] - expected[base + bin]);
      if (diff > max) max = diff;
      sum += diff;
      if (diff > 0.01) big += 1;
      count += 1;
    }
  }
  return { max, mean: sum / count, big, count };
}

function pearson(a, b, low = 0, high = BINS) {
  const frames = Math.floor(Math.min(a.length, b.length) / BINS);
  let n = 0;
  let sa = 0;
  let sb = 0;
  let saa = 0;
  let sbb = 0;
  let sab = 0;
  for (let frame = 0; frame < frames; frame += 1) {
    const base = frame * BINS;
    for (let bin = low; bin < high; bin += 1) {
      const x = a[base + bin];
      const y = b[base + bin];
      sa += x;
      sb += y;
      saa += x * x;
      sbb += y * y;
      sab += x * y;
      n += 1;
    }
  }
  const cov = sab - (sa * sb) / n;
  const va = saa - (sa * sa) / n;
  const vb = sbb - (sb * sb) / n;
  return cov / Math.sqrt(Math.max(va * vb, 1e-12));
}

function diffNotes(actual, expected) {
  const mine = actual.map((note) => ({ ...note, matched: false }));
  const theirs = expected.map((note) => ({ ...note, matched: false }));
  const pairs = [];

  for (const a of theirs) {
    let best = null;
    let bestDistance = Infinity;
    for (const b of mine) {
      if (b.matched || b.midi !== a.midi) continue;
      const distance = Math.abs(b.start - a.start);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = b;
      }
    }
    if (best && bestDistance <= START_TOLERANCE) {
      a.matched = true;
      best.matched = true;
      pairs.push({ expected: a, actual: best });
    }
  }

  return {
    pairs,
    missing: theirs.filter((note) => !note.matched),
    extra: mine.filter((note) => !note.matched),
    drifted: pairs.filter((pair) => Math.abs(pair.actual.end - pair.expected.end) > END_TOLERANCE),
  };
}

function describe(note) {
  return `midi ${String(note.midi).padStart(3)}  ${note.start.toFixed(3)}-${note.end.toFixed(3)}s`;
}

// ---------------------------------------------------------------------- main

const modelPath = process.argv[2];
if (!modelPath) {
  console.error("usage: bun tools/onnx-parity.mjs <path to nmp.onnx>");
  console.error("  basic-pitch ships it at <site-packages>/basic_pitch/saved_models/icassp_2022/nmp.onnx");
  process.exit(2);
}

const samples = readWav(join(GOLDEN, "riff.wav"));
const golden = loadGolden();
const session = await ort.InferenceSession.create(modelPath);
const { windows, noteA, noteB, binNames } = await run(session, samples);

const frameCount = Math.min(
  windows * KEPT,
  modelFrameCount(samples.length),
  (noteA.length * KEPT * BINS) / BINS,
);

// Which 172x88 map is which is decided by the fixture, not by the output names.
const asNote = stitch(noteA, windows, frameCount);
const asOnset = stitch(noteB, windows, frameCount);
const direct = Math.max(
  stats(asNote, golden.frames, LOW_BIN, HIGH_BIN).max,
  stats(asOnset, golden.onsets, LOW_BIN, HIGH_BIN).max,
);
const swapped = Math.max(
  stats(asNote, golden.onsets, LOW_BIN, HIGH_BIN).max,
  stats(asOnset, golden.frames, LOW_BIN, HIGH_BIN).max,
);
// The export names its maps by call-site index, which says nothing about which is
// which, so the fixture decides. The two assignments are far apart, so a wrong one
// cannot be mistaken for float noise.
const firstMapIsNote = direct <= swapped;
const chosen = Math.min(direct, swapped);
const rejected = Math.max(direct, swapped);
const onnxFrames = firstMapIsNote ? asNote : asOnset;
const onnxOnsets = firstMapIsNote ? asOnset : asNote;
const noteName = firstMapIsNote ? binNames[0] : binNames[1];
const onsetName = firstMapIsNote ? binNames[1] : binNames[0];

const portNotes = decodeNotes(onnxFrames, onnxOnsets, frameCount);
const goldenNotes = decodeNotes(golden.frames, golden.onsets, golden.reference.frameCount);

const vsReference = diffNotes(portNotes, golden.reference.noteEvents);
const vsGolden = diffNotes(portNotes, goldenNotes);

const failures = [];
function check(name, condition, detail = "") {
  console.log(`  ${condition ? "PASS" : "FAIL"}  ${name}${detail ? ` — ${detail}` : ""}`);
  if (!condition) failures.push(name);
}

console.log("\nModel");
console.log(`  ${session.inputNames.join(", ")} → ${session.outputNames.join(", ")}`);
console.log(`  ${samples.length} samples, ${windows} windows, ${frameCount} frames kept`);
console.log(`  172x88 maps: ${noteName} = notes, ${onsetName} = onsets ` +
  `(fixture agreement ${chosen.toFixed(6)} as ordered vs ${rejected.toFixed(4)} swapped)`);

console.log(`\nActivations (ONNX vs TensorFlow fixture, bins ${LOW_BIN}..${HIGH_BIN - 1})`);
const noteStats = stats(onnxFrames, golden.frames, LOW_BIN, HIGH_BIN);
const onsetStats = stats(onnxOnsets, golden.onsets, LOW_BIN, HIGH_BIN);
const noteR = pearson(onnxFrames, golden.frames, LOW_BIN, HIGH_BIN);
const onsetR = pearson(onnxOnsets, golden.onsets, LOW_BIN, HIGH_BIN);
console.log(`  notes : max |Δ| ${noteStats.max.toFixed(6)}  mean |Δ| ${noteStats.mean.toFixed(6)}  ` +
  `>0.01: ${noteStats.big}/${noteStats.count}  r = ${noteR.toFixed(6)}`);
console.log(`  onsets: max |Δ| ${onsetStats.max.toFixed(6)}  mean |Δ| ${onsetStats.mean.toFixed(6)}  ` +
  `>0.01: ${onsetStats.big}/${onsetStats.count}  r = ${onsetR.toFixed(6)}`);
const excluded = stats(onnxFrames, golden.frames) .max;
console.log(`  (outside that range the fixture is masked to zero; unmasked |Δ| there ` +
  `reaches ${excluded.toFixed(4)}, which is why the range is excluded)`);

console.log("\nNotes");
console.log(`  onnx ${portNotes.length}, tf fixture ${goldenNotes.length}, ` +
  `basic-pitch ${golden.reference.noteEvents.length}`);

for (const [label, diff] of [["vs basic-pitch", vsReference], ["vs tf fixture", vsGolden]]) {
  console.log(`  ${label}: ${diff.pairs.length} matched, ${diff.missing.length} missing, ` +
    `${diff.extra.length} extra, ${diff.drifted.length} drifted`);
  for (const note of diff.missing) console.log(`    only in reference  ${describe(note)}`);
  for (const note of diff.extra) console.log(`    only in onnx       ${describe(note)}`);
  for (const pair of diff.drifted) {
    console.log(`    end drift midi ${pair.expected.midi}: ` +
      `${pair.expected.end.toFixed(3)}s → ${pair.actual.end.toFixed(3)}s`);
  }
}

console.log("\nChecks");
check("frame count matches basic-pitch", frameCount === golden.reference.frameCount,
  `${frameCount} vs ${golden.reference.frameCount}`);
check("note/onset maps identified unambiguously",
  chosen <= ACTIVATION_TOLERANCE && rejected >= 0.01,
  `chosen assignment differs by ${chosen.toFixed(6)}, the other by ${rejected.toFixed(4)}`);
check(`activations agree within ${ACTIVATION_TOLERANCE} in the decoded range`,
  noteStats.max <= ACTIVATION_TOLERANCE && onsetStats.max <= ACTIVATION_TOLERANCE,
  `max ${Math.max(noteStats.max, onsetStats.max).toFixed(6)}`);
check("same notes as basic-pitch",
  vsReference.missing.length === 0 && vsReference.extra.length === 0,
  `${vsReference.missing.length} missing, ${vsReference.extra.length} extra`);
check("same notes as the tf fixture",
  vsGolden.missing.length === 0 && vsGolden.extra.length === 0,
  `${vsGolden.missing.length} missing, ${vsGolden.extra.length} extra`);
check("note ends agree", vsReference.drifted.length === 0 && vsGolden.drifted.length === 0);

console.log(`\nFirst frame at ${frameTime(0).toFixed(3)}s, last at ${frameTime(frameCount - 1).toFixed(3)}s.`);
if (failures.length) {
  console.log(`\n${failures.length} check(s) failed.`);
  process.exit(1);
}
console.log("\nONNX and Swift-port activations agree; the note lists match.");
