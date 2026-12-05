// Decoder parity: our port vs. the reference implementation.
//
// Reads the fixture captured by tools/golden/run_reference.py, runs the same
// activations through the decoder mirrored from BasicPitchPipeline.swift, and
// reports every note the two disagree about.
//
//   bun tools/decoder-parity.mjs
//
// Unlike tools/validate.mjs this is not circular: the note list on the right
// comes from Spotify's own basic_pitch, not from our code.

import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { decodeNotes, frameTime, modelFrameCount } from "./golden/decode-mirror.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const GOLDEN = join(HERE, "golden");

const START_TOLERANCE = 0.02;   // ~1.7 frames
const END_TOLERANCE = 0.05;

function loadFixture() {
  const reference = JSON.parse(readFileSync(join(GOLDEN, "riff.reference.json"), "utf8"));
  const raw = readFileSync(join(GOLDEN, "riff.activations.bin"));
  const floats = new Float32Array(
    raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength),
  );
  const size = reference.frameCount * reference.bins;
  if (floats.length !== size * 2) {
    throw new Error(`activations file holds ${floats.length} floats, expected ${size * 2}`);
  }
  return {
    reference,
    frames: floats.subarray(0, size),
    onsets: floats.subarray(size, size * 2),
  };
}

function describe(note, label) {
  return `${label} midi ${String(note.midi).padStart(3)}  ` +
    `${note.start.toFixed(3)}-${note.end.toFixed(3)}s  (frames ${note.startFrame}-${note.endFrame})`;
}

const { reference, frames, onsets } = loadFixture();
const mine = decodeNotes(frames, onsets, reference.frameCount)
  .map((note) => ({ ...note, matched: false }));

const theirs = reference.noteEvents.map((note) => ({
  ...note,
  startFrame: Math.round((note.start * reference.sampleRate) / reference.fftHop),
  endFrame: Math.round((note.end * reference.sampleRate) / reference.fftHop),
  matched: false,
}));

// Greedy match on pitch, then nearest start.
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
    pairs.push({ reference: a, mine: best });
  }
}

const missing = theirs.filter((note) => !note.matched);
const extra = mine.filter((note) => !note.matched);
const drifted = pairs.filter(
  (pair) => Math.abs(pair.mine.end - pair.reference.end) > END_TOLERANCE,
);

const failures = [];
function check(name, condition, detail = "") {
  console.log(`  ${condition ? "PASS" : "FAIL"}  ${name}${detail ? ` — ${detail}` : ""}`);
  if (!condition) failures.push(name);
}

console.log("\nFixture");
console.log(`  ${reference.frameCount} frames ` +
  `(${frameTime(reference.frameCount - 1).toFixed(3)}s of audio)`);
console.log(`  reference notes: ${theirs.length}, port notes: ${mine.length}`);

console.log("\nMatched");
for (const { reference: a, mine: b } of pairs) {
  const startDelta = ((b.start - a.start) * 1000).toFixed(1);
  const endDelta = ((b.end - a.end) * 1000).toFixed(1);
  console.log(`  midi ${String(a.midi).padStart(3)}  ` +
    `start ${a.start.toFixed(3)}s (${startDelta}ms)  ` +
    `end ${a.end.toFixed(3)}s (${endDelta}ms)`);
}

if (missing.length > 0) {
  console.log("\nOnly in reference");
  for (const note of missing) console.log("  " + describe(note, "ref "));
}
if (extra.length > 0) {
  console.log("\nOnly in port");
  for (const note of extra) console.log("  " + describe(note, "port"));
}
if (drifted.length > 0) {
  console.log("\nEnd-time drift");
  for (const { reference: a, mine: b } of drifted) {
    console.log(`  midi ${String(a.midi).padStart(3)}  ` +
      `ref end ${a.end.toFixed(3)}s  port end ${b.end.toFixed(3)}s`);
  }
}

console.log("\nChecks");
check(
  "frame count matches the reference",
  modelFrameCount(reference.audioSamples) === reference.frameCount,
  `port ${modelFrameCount(reference.audioSamples)} vs reference ${reference.frameCount}`,
);
check("same number of notes", theirs.length === mine.length, `${mine.length}/${theirs.length}`);
check("every reference note reproduced by pitch and start", missing.length === 0,
  missing.map((n) => `midi ${n.midi}@${n.start.toFixed(2)}s`).join(", "));
check("no spurious notes", extra.length === 0,
  extra.map((n) => `midi ${n.midi}@${n.start.toFixed(2)}s`).join(", "));
check("note ends agree", drifted.length === 0,
  drifted.map((p) => `midi ${p.reference.midi}`).join(", "));

// Branch-by-branch check against the reference decoder fed hand-built matrices.
const edgePath = join(GOLDEN, "edge-cases.json");
if (!existsSync(edgePath)) {
  check("boundary cases available", false, "run tools/golden/edge_cases.py");
} else {
  const { cases, bins } = JSON.parse(readFileSync(edgePath, "utf8"));
  console.log(`\nBoundary cases (${cases.length})`);
  for (const testCase of cases) {
    const frameCount = testCase.frames.length / bins;
    const produced = decodeNotes(
      Float32Array.from(testCase.frames),
      Float32Array.from(testCase.onsets),
      frameCount,
    );
    const key = (note) => `${note.midi}:${note.startFrame}-${note.endFrame}`;
    const port = produced.map(key).sort().join(" ");
    const reference = testCase.notes.map(key).sort().join(" ");
    check(testCase.name, port === reference,
      port === reference ? "" : `port [${port || "none"}] vs reference [${reference || "none"}]`);
  }
}

const boundaryCount = existsSync(edgePath) ? JSON.parse(readFileSync(edgePath, "utf8")).cases.length : 0;
console.log("\n" + (failures.length === 0
  ? `Decoder parity holds: ${theirs.length} model notes and ${boundaryCount} boundary cases.`
  : `${failures.length} check(s) failed:\n  - ${failures.join("\n  - ")}`));
process.exit(failures.length === 0 ? 0 : 1);
