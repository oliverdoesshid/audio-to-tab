// Runnable checks for the non-UI logic in AudioToTab.
//
// This host has no Swift toolchain, so these functions mirror the Swift
// implementations line for line to exercise the *algorithms* (fret assignment,
// tab geometry, chord scoring, plucked-string tuning, model frame math) with
// synthetic input. Run with: bun tools/validate.mjs
//
// It does not compile or test the Swift code itself. The reference-parity section
// at the end is different in kind: its expected answers come from Spotify's own
// basic_pitch 0.4.0 (written to tools/golden/ by tools/golden/run_reference.py),
// so it can catch a mistake this mirror would otherwise repeat.

import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { decodeNotes } from './golden/decode-mirror.mjs';
import {
  MELODY_ONSET_GAP,
  STANDARD,
  extractMelody,
  isPlayable,
  placements,
} from './melody-mirror.mjs';

const failures = [];
function check(name, condition, detail = '') {
  if (condition) {
    console.log(`  PASS  ${name}`);
  } else {
    console.log(`  FAIL  ${name}${detail ? ' — ' + detail : ''}`);
    failures.push(name);
  }
}

// ---------------------------------------------------------------- arranger

function group(notes, tolerance = 0.06, maxChordNotes = 6) {
  const sorted = [...notes].sort((a, b) => (a.start === b.start ? a.midi - b.midi : a.start - b.start));
  const groups = [];
  for (const note of sorted) {
    const last = groups[groups.length - 1];
    if (last && note.start - last.start <= tolerance) {
      last.notes.push(note);
      last.end = Math.max(last.end, note.end);
    } else {
      groups.push({ start: note.start, end: note.end, notes: [note] });
    }
  }
  return groups.map((g) => {
    let ns = g.notes;
    if (ns.length > maxChordNotes) {
      ns = [...ns].sort((a, b) => b.velocity - a.velocity).slice(0, maxChordNotes);
    }
    const seen = new Set();
    ns = [...ns].sort((a, b) => a.midi - b.midi).filter((n) => {
      if (seen.has(n.midi)) return false;
      seen.add(n.midi);
      return true;
    });
    return { ...g, notes: ns };
  });
}

function makeOption(positions, relativeMaxFret) {
  const frets = positions.map((p) => p.fret);
  const mean = frets.reduce((a, b) => a + b, 0) / Math.max(1, frets.length);
  const low = Math.min(...frets);
  const high = Math.max(...frets);
  const open = frets.filter((f) => f === 0).length;
  let cost = 0.55 * mean - 0.9 * open + 2.5 * Math.max(0, high - low - 2);
  if (mean > 12) cost += 1.5;
  if (high > relativeMaxFret) cost += 10;
  return { positions, mean, strings: new Set(positions.map((p) => p.string)), cost };
}

function placementsFor(group_, maxFret, maxSpan, limit = 96, capo = 0, transpose = 0) {
  const results = [];
  const current = [];
  const relativeMaxFret = Math.max(0, maxFret - capo);
  function search(i, minString, low, high) {
    if (results.length >= limit) return;
    if (i === group_.notes.length) {
      // Copy: `current` keeps being mutated by the search.
      results.push(makeOption([...current], relativeMaxFret));
      return;
    }
    for (const c of placements(group_.notes[i].midi + transpose, maxFret, capo)) {
      if (c.string < minString) continue;
      const nl = current.length === 0 ? c.fret : Math.min(low, c.fret);
      const nh = current.length === 0 ? c.fret : Math.max(high, c.fret);
      if (current.length > 0 && nh - nl > maxSpan) continue;
      current.push(c);
      search(i + 1, c.string + 1, nl, nh);
      current.pop();
    }
  }
  search(0, 0, 0, 0);
  return results;
}

function optionsFor(group_, maxFret, preferredSpan = 4, limit = 96, capo = 0, transpose = 0) {
  const relativeMaxFret = Math.max(0, maxFret - capo);
  for (const span of [preferredSpan, preferredSpan + 3, relativeMaxFret]) {
    const found = placementsFor(group_, maxFret, span, limit, capo, transpose);
    if (found.length > 0) return found;
  }
  return [];
}

function rangeReason(midi, maxFret, capo) {
  const low = STANDARD[0].midi + capo;
  const high = STANDARD[STANDARD.length - 1].midi + maxFret;
  if (midi < low) {
    return capo > 0 && midi >= STANDARD[0].midi ? 'belowCapo' : 'belowNeck';
  }
  if (midi > high) return 'aboveNeck';
  return null;
}

function arrange(notes, maxFret = 17, tolerance = 0.06, capo = 0, transpose = 0) {
  const playable = notes.filter((n) => isPlayable(n.midi + transpose, maxFret, capo));
  if (playable.length === 0) return [];
  const groups = group(playable, tolerance);
  const options = groups.map((g) => optionsFor(g, maxFret, 4, 96, capo, transpose));
  const sequence = [];
  groups.forEach((g, i) => {
    if (options[i].length > 0) sequence.push({ group: g, options: options[i] });
  });
  if (sequence.length === 0) return [];

  let costs = sequence[0].options.map((o) => o.cost);
  const back = [sequence[0].options.map(() => -1)];
  for (let i = 1; i < sequence.length; i++) {
    const prevGroup = sequence[i - 1].group;
    const prevOptions = sequence[i - 1].options;
    const cur = sequence[i].options;
    const overlap = sequence[i].group.start < prevGroup.end - 0.03;
    const next = cur.map(() => Number.POSITIVE_INFINITY);
    const pointers = cur.map(() => -1);
    for (let c = 0; c < cur.length; c++) {
      for (let p = 0; p < prevOptions.length; p++) {
        const shift = Math.abs(cur[c].mean - prevOptions[p].mean);
        let cost = 0.8 * shift;
        if (shift > 4) cost += 3;
        const disjoint = [...cur[c].strings].every((s) => !prevOptions[p].strings.has(s));
        if (disjoint) cost += 1.2;
        if (overlap && !disjoint) cost += 4;
        const candidate = costs[p] + cost;
        if (candidate < next[c]) {
          next[c] = candidate;
          pointers[c] = p;
        }
      }
    }
    costs = next;
    back.push(pointers);
  }

  let cursor = costs.indexOf(Math.min(...costs));
  const path = new Array(sequence.length).fill(0);
  path[sequence.length - 1] = cursor;
  for (let i = sequence.length - 1; i > 0; i--) {
    cursor = Math.max(0, back[i][cursor]);
    path[i - 1] = cursor;
  }

  const arranged = [];
  let id = 0;
  sequence.forEach((entry, i) => {
    const option = entry.options[path[i]];
    option.positions.forEach((position, index) => {
      if (index >= entry.group.notes.length) return;
      const note = entry.group.notes[index];
      arranged.push({
        id: id++, start: note.start, end: note.end, midi: note.midi + transpose,
        string: position.string, fret: position.fret, velocity: note.velocity,
      });
    });
  });
  return arranged;
}

function arrangementReport(notes, maxFret = 17, tolerance = 0.06, capo = 0, transpose = 0) {
  const dropped = notes
    .map((source) => ({ source, reason: rangeReason(source.midi + transpose, maxFret, capo) }))
    .filter((entry) => entry.reason !== null)
    .map((entry) => ({
      id: entry.source.id,
      midi: entry.source.midi,
      reason: entry.reason,
    }));
  return {
    notes: arrange(notes, maxFret, tolerance, capo, transpose),
    dropped,
    sourceNoteCount: notes.length,
  };
}

// ---------------------------------------------------------------- renderer

const BARS_PER_SYSTEM = 2;
const COLUMNS_PER_BAR = 16;
// Matches the arranger's chord tolerance, so a strummed chord counts once, and
// doubles as the narrowest column since nothing closer can be separated.
const ONSET_MERGE_TOLERANCE = 0.06;
const MIN_COLUMN_DURATION = ONSET_MERGE_TOLERANCE;
const MAX_COLUMN_DURATION = 0.5;
const DEFAULT_COLUMN_DURATION = 0.125;

// Median gap between distinct onsets, clamped — the notes of a chord count once.
function columnDuration(notes) {
  const distinct = [];
  for (const onset of notes.map((n) => n.start).sort((a, b) => a - b)) {
    const last = distinct[distinct.length - 1];
    if (last !== undefined && onset - last <= ONSET_MERGE_TOLERANCE) continue;
    distinct.push(onset);
  }
  if (distinct.length < 2) return DEFAULT_COLUMN_DURATION;

  const gaps = [];
  for (let i = 1; i < distinct.length; i++) gaps.push(distinct[i] - distinct[i - 1]);
  gaps.sort((a, b) => a - b);
  const middle = Math.floor(gaps.length / 2);
  const median = gaps.length % 2 === 1
    ? gaps[middle]
    : (gaps[middle - 1] + gaps[middle]) / 2;
  return Math.min(MAX_COLUMN_DURATION, Math.max(MIN_COLUMN_DURATION, median));
}

function renderTab(notes, chords, maxFret, barCount, columnDuration = DEFAULT_COLUMN_DURATION) {
  const bars = Math.max(1, barCount);
  const totalColumns = bars * COLUMNS_PER_BAR;
  const secondsPerColumn = columnDuration;
  const secondsPerBar = columnDuration * COLUMNS_PER_BAR;
  const grid = Array.from({ length: 6 }, () => new Array(totalColumns).fill('-'));

  const isFree = (row, at, width) => {
    if (at < 0 || width <= 0 || at + width > row.length) return false;
    for (let k = 0; k < width; k++) if (row[at + k] !== '-') return false;
    return true;
  };

  for (const note of [...notes].sort((a, b) => (a.start === b.start ? a.string - b.string : a.start - b.start))) {
    const row = 5 - note.string;
    if (row < 0 || row > 5) continue;
    const digits = String(note.fret).split('');
    if (digits.length > totalColumns) continue;
    let column = Math.round(note.start / Math.max(0.0001, secondsPerColumn));
    column = Math.min(Math.max(column, 0), totalColumns - digits.length);
    let at = column;
    for (let attempt = 0; attempt < 4; attempt++) {
      if (isFree(grid[row], at, digits.length)) break;
      if (at + digits.length >= totalColumns) break;
      at++;
    }
    if (at + digits.length > totalColumns || !isFree(grid[row], at, digits.length)) continue;
    digits.forEach((d, k) => { grid[row][at + k] = d; });
  }

  const labels = STANDARD.map((s) => s.name).reverse();
  const labelWidth = Math.max(...labels.map((l) => l.length));
  const systemCount = Math.max(1, Math.ceil(bars / BARS_PER_SYSTEM));
  const systems = [];

  for (let systemIndex = 0; systemIndex < systemCount; systemIndex++) {
    const firstBar = systemIndex * BARS_PER_SYSTEM;
    const lastBar = Math.min(bars, firstBar + BARS_PER_SYSTEM);
    if (lastBar <= firstBar) break;
    const lines = [];
    for (let row = 0; row < 6; row++) {
      let line = labels[row].padEnd(labelWidth) + '|';
      for (let bar = firstBar; bar < lastBar; bar++) {
        for (let col = bar * COLUMNS_PER_BAR; col < (bar + 1) * COLUMNS_PER_BAR; col++) {
          line += grid[row][col];
        }
        line += '|';
      }
      lines.push(line);
    }
    let chordLine = ' '.repeat(labelWidth) + '|';
    for (let bar = firstBar; bar < lastBar; bar++) {
      const label = chords[bar] ?? '';
      chordLine += (label.length >= COLUMNS_PER_BAR ? label.slice(0, COLUMNS_PER_BAR) : label.padEnd(COLUMNS_PER_BAR)) + '|';
    }
    systems.push({ lines, chordLine, startTime: firstBar * secondsPerBar, endTime: lastBar * secondsPerBar });
  }
  return systems;
}

// ---------------------------------------------------------------- chords

const ROOTS = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B'];
const TEMPLATES = [
  { suffix: '', intervals: [0, 4, 7] },
  { suffix: 'm', intervals: [0, 3, 7] },
  { suffix: '7', intervals: [0, 4, 7, 10] },
  { suffix: 'm7', intervals: [0, 3, 7, 10] },
  { suffix: 'maj7', intervals: [0, 4, 7, 11] },
];

function chordLabel(notes) {
  const histogram = new Array(12).fill(0);
  let bass = null;
  let bassMidi = Infinity;
  for (const note of notes) {
    const overlap = note.end - note.start;
    if (overlap <= 0) continue;
    histogram[((note.midi % 12) + 12) % 12] += overlap * (0.4 + note.velocity);
    if (note.midi < bassMidi) {
      bassMidi = note.midi;
      bass = ((note.midi % 12) + 12) % 12;
    }
  }
  const total = histogram.reduce((a, b) => a + b, 0);
  if (total <= 0.05) return '';
  let best = '';
  let bestScore = 0;
  for (let root = 0; root < 12; root++) {
    for (const template of TEMPLATES) {
      let inside = 0;
      for (const interval of template.intervals) inside += histogram[(root + interval) % 12];
      // Reward explaining the notes played, punish the ones left over.
      let score = inside / total - 0.7 * (1 - inside / total);
      if (bass === root) score += 0.1;
      if (score > bestScore) {
        bestScore = score;
        best = ROOTS[root] + template.suffix;
      }
    }
  }
  return bestScore >= 0.45 ? best : '';
}

// ---------------------------------------------------------------- synth

function renderPlucked(midi, seconds = 1.2, sr = 44100) {
  const freq = 440 * Math.pow(2, (midi - 69) / 12);
  // The two-point average in the feedback path delays by half a sample;
  // the rest of the period is an allpass fractional delay.
  const target = Math.max(3, sr / freq - 0.5);
  const whole = Math.max(4, Math.floor(target));
  const fraction = Math.max(0, Math.min(0.999, target - whole));
  const coefficient = (1 - fraction) / (1 + fraction);

  const buffer = new Float32Array(whole + 2);
  let state = 12345;
  for (let i = 0; i < whole; i++) {
    state = (state * 1664525 + 1013904223) >>> 0;
    buffer[i] = (state | 0) / 2147483647;
  }

  const out = new Float32Array(Math.floor(seconds * sr));
  let write = 0;
  let previous = 0;
  let allpassInput = 0;
  let allpassOutput = 0;
  for (let n = 0; n < out.length; n++) {
    const raw = buffer[write];
    const allpassed = coefficient * (raw - allpassOutput) + allpassInput;
    allpassInput = raw;
    allpassOutput = allpassed;
    const filtered = (allpassed + previous) * 0.5 * 0.9965;
    previous = allpassed;
    buffer[write] = filtered;
    write = (write + 1) % whole;
    out[n] = allpassed;
  }
  return { out, sr };
}

/// Measures the fundamental by scanning candidate frequencies with a windowed
/// DFT — precise enough to judge tuning to a few cents.
function measureFrequency(samples, sr, center) {
  const window = 8192;
  const start = Math.floor(samples.length * 0.25);
  const weights = new Float64Array(window);
  for (let n = 0; n < window; n++) {
    weights[n] = 0.5 - 0.5 * Math.cos((2 * Math.PI * n) / (window - 1));
  }
  let best = center;
  let bestMagnitude = -1;
  for (let f = center * 0.95; f <= center * 1.05; f += 0.05) {
    let real = 0;
    let imaginary = 0;
    for (let n = 0; n < window; n++) {
      const value = samples[start + n] * weights[n];
      const phase = (2 * Math.PI * f * n) / sr;
      real += value * Math.cos(phase);
      imaginary -= value * Math.sin(phase);
    }
    const magnitude = Math.hypot(real, imaginary);
    if (magnitude > bestMagnitude) {
      bestMagnitude = magnitude;
      best = f;
    }
  }
  return best;
}

// ---------------------------------------------------------------- model math

const SR = 22050;
const FFT_HOP = 256;
const AUDIO_N_SAMPLES = 43844;
const FRAMES_PER_WINDOW = 172;
const OVERLAP = 30;
const KEPT = FRAMES_PER_WINDOW - OVERLAP;
const HOP = AUDIO_N_SAMPLES - OVERLAP * FFT_HOP;
const PAD_FRONT = (OVERLAP * FFT_HOP) / 2;
const WINDOW_OFFSET = (FFT_HOP / SR) * (FRAMES_PER_WINDOW - AUDIO_N_SAMPLES / FFT_HOP) + 0.0018;
const ANNOTATIONS_FPS = 86;                        // basic_pitch's declared frame rate

function modelFrameCount(sampleCount) {
  const windows = Math.ceil((sampleCount + PAD_FRONT) / HOP);
  // The reference trims to its declared frame rate, which is a little slower than
  // the 142 frames each 36164-sample hop actually yields.
  return Math.min(windows * KEPT, Math.floor((sampleCount * ANNOTATIONS_FPS) / SR));
}
function frameTime(frame) {
  const original = (frame * FFT_HOP) / SR;
  const windowNumber = Math.floor(frame / FRAMES_PER_WINDOW);
  return original - WINDOW_OFFSET * windowNumber;
}

// ---------------------------------------------------------------- tests

console.log('\nGeometry constants');
check('window hop is 36164 samples', HOP === 36164, String(HOP));
check('142 kept frames per window', KEPT === 142, String(KEPT));

for (const seconds of [1, 5, 30, 180]) {
  const samples = Math.round(seconds * SR);
  const frames = modelFrameCount(samples);
  const lastTime = frameTime(frames - 1);
  check(
    `${seconds}s keeps the reference frame count`,
    frames === Math.floor((samples * ANNOTATIONS_FPS) / SR),
    `${frames} frames`,
  );
  check(`${seconds}s ends inside the audio`, lastTime > 0 && lastTime < seconds,
    `last frame at ${lastTime.toFixed(3)}s`);
}
// Anchored to the real model run recorded in tools/golden/riff.reference.json.
check('the golden riff yields 395 frames, as basic-pitch does', modelFrameCount(101429) === 395,
  String(modelFrameCount(101429)));
const fiveMinutes = modelFrameCount(300 * SR);
const naiveFrames = Math.floor(((300 * SR) / HOP) * KEPT);
check('a five-minute song trims ~2s the naive kept-frame rate would keep',
  naiveFrames - fiveMinutes >= 170 && naiveFrames - fiveMinutes <= 180,
  `${naiveFrames - fiveMinutes} frames (${((naiveFrames - fiveMinutes) / 86).toFixed(2)}s)`);
check('frame time is monotonic', frameTime(200) > frameTime(199));

console.log('\nFret assignment');
const scale = [];
const cMajor = [60, 62, 64, 65, 67, 69, 71, 72];
cMajor.forEach((midi, i) => {
  scale.push({ start: i * 0.125, end: i * 0.125 + 0.2, midi, velocity: 0.8 });
});
const scaleTab = arrange(scale);
check('every scale note survives arranging', scaleTab.length === scale.length, `${scaleTab.length}/${scale.length}`);
check('string + fret reproduces the pitch',
  scaleTab.every((n) => STANDARD[n.string].midi + n.fret === n.midi));
check('frets stay in range', scaleTab.every((n) => n.fret >= 0 && n.fret <= 17));
check('hand stays in one neighbourhood',
  Math.max(...scaleTab.map((n) => n.fret)) - Math.min(...scaleTab.map((n) => n.fret)) <= 8,
  `span ${Math.min(...scaleTab.map((n) => n.fret))}..${Math.max(...scaleTab.map((n) => n.fret))}`);

const triad = [
  { start: 0, end: 0.5, midi: 48, velocity: 0.9 },
  { start: 0.01, end: 0.5, midi: 52, velocity: 0.9 },
  { start: 0.02, end: 0.5, midi: 55, velocity: 0.9 },
];
const triadTab = arrange(triad);
check('triad keeps all three notes', triadTab.length === 3, String(triadTab.length));
check('triad uses three different strings', new Set(triadTab.map((n) => n.string)).size === 3);
check('triad chord span is playable',
  Math.max(...triadTab.map((n) => n.fret)) - Math.min(...triadTab.map((n) => n.fret)) <= 4);

const outOfRange = [{ start: 0, end: 0.3, midi: 30, velocity: 1 }];
check('notes below the neck are dropped', arrange(outOfRange).length === 0);

const capoNote = [{ id: 0, start: 0, end: 0.3, midi: 42, velocity: 1 }];
const capoTab = arrange(capoNote, 17, 0.06, 2);
check('capo 2 makes F#2 a low-E fret 0',
  capoTab.length === 1 && capoTab[0].string === 0 && capoTab[0].fret === 0,
  JSON.stringify(capoTab[0]));
check('capo-relative tab reproduces the sounding pitch',
  capoTab.every((n) => STANDARD[n.string].midi + 2 + n.fret === n.midi));
check('capo 2 drops the low E below it', arrange([
  { start: 0, end: 0.3, midi: 40, velocity: 1 },
], 17, 0.06, 2).length === 0);

const raised = arrange([{ start: 0, end: 0.3, midi: 40, velocity: 1 }], 17, 0.06, 0, 12);
check('upward transpose raises the sounding pitch', raised.length === 1 && raised[0].midi === 52,
  JSON.stringify(raised[0]));
const capoReport = arrangementReport([
  { id: 1, start: 0, end: 0.3, midi: 40, velocity: 1 },
  { id: 2, start: 0, end: 0.3, midi: 100, velocity: 1 },
], 17, 0.06, 2);
check('the arrangement report separates below-capo and above-neck drops',
  capoReport.notes.length === 0
    && capoReport.dropped.some((d) => d.reason === 'belowCapo')
    && capoReport.dropped.some((d) => d.reason === 'aboveNeck'),
  JSON.stringify(capoReport));
check('the arrangement report accounts for every source note',
  capoReport.notes.length + capoReport.dropped.length === capoReport.sourceNoteCount);
const highCapoNeck = arrangementReport([
  { id: 3, start: 0, end: 0.3, midi: 81, velocity: 1 },
  { id: 4, start: 0, end: 0.3, midi: 82, velocity: 1 },
], 17, 0.06, 12);
check('capo 12 keeps the five physical frets above it',
  highCapoNeck.notes.length === 1
    && highCapoNeck.notes[0].string === 5
    && highCapoNeck.notes[0].fret === 5,
  JSON.stringify(highCapoNeck));
check('capo 12 drops the note above the physical neck',
  highCapoNeck.dropped.some((d) => d.reason === 'aboveNeck'),
  JSON.stringify(highCapoNeck));
check('capo 12 leaves only the capo on a 12-fret neck',
  isPlayable(76, 12, 12) && !isPlayable(77, 12, 12));
const capoMelody = extractMelody([
  { start: 0, end: 0.3, midi: 42, velocity: 1 },
], 17, 2);
check('melody mode sees the capo while selecting a line', capoMelody.length === 1,
  String(capoMelody.length));

const crowded = [40, 47, 52, 56, 59, 64, 67, 71].map((midi, i) => ({
  start: 0, end: 0.4, midi, velocity: 0.7, id: i,
}));
const crowdedTab = arrange(crowded);
check('dense onsets cap at six notes', crowdedTab.length <= 6, String(crowdedTab.length));
check('dense onsets never double up a string', new Set(crowdedTab.map((n) => n.string)).size === crowdedTab.length);

console.log('\nColumn spacing');
const at = (start, midi = 64) => ({ start, end: start + 0.2, midi, velocity: 0.8 });
check('a fast run narrows the column', Math.abs(columnDuration([0, 0.1, 0.2, 0.3].map((t) => at(t))) - 0.1) < 1e-9,
  String(columnDuration([0, 0.1, 0.2, 0.3].map((t) => at(t)))));
check('a slow ballad widens it', Math.abs(columnDuration([0, 0.4, 0.8].map((t) => at(t))) - 0.4) < 1e-9,
  String(columnDuration([0, 0.4, 0.8].map((t) => at(t)))));
check('a fast run sits just above the floor',
  Math.abs(columnDuration([0, 0.07, 0.14].map((t) => at(t))) - 0.07) < 1e-9,
  String(columnDuration([0, 0.07, 0.14].map((t) => at(t)))));
check('the floor is the merge tolerance', MIN_COLUMN_DURATION === ONSET_MERGE_TOLERANCE);
check('slow playing is clamped', columnDuration([0, 3, 6].map((t) => at(t))) === MAX_COLUMN_DURATION);
check('a chord counts as one onset',
  Math.abs(columnDuration([at(0), at(0.01), at(0.02), at(0.5)]) - 0.5) < 1e-9,
  String(columnDuration([at(0), at(0.01), at(0.02), at(0.5)])));
check('one onset falls back to the default', columnDuration([at(1)]) === DEFAULT_COLUMN_DURATION);
check('a spread chord counts as one onset',
  Math.abs(columnDuration([at(0), at(0.03), at(0.05), at(0.4)]) - 0.4) < 1e-9,
  String(columnDuration([at(0), at(0.03), at(0.05), at(0.4)])));
check('the median ignores one long pause',
  Math.abs(columnDuration([0, 0.2, 0.4, 0.6, 2.0].map((t) => at(t))) - 0.2) < 1e-9,
  String(columnDuration([0, 0.2, 0.4, 0.6, 2.0].map((t) => at(t)))));

const singleNote = (start) => [{ id: 0, start, end: start + 0.2, midi: 64, string: 5, fret: 3, velocity: 1 }];
const narrow = renderTab(singleNote(0.5), [''], 17, 1, 0.125)[0].lines[0];
const wide = renderTab(singleNote(0.5), [''], 17, 1, 0.25)[0].lines[0];
check('a wider column places the same note earlier in the bar',
  narrow.indexOf('3') === 6 && wide.indexOf('3') === 4,
  `column ${narrow.indexOf('3')} vs ${wide.indexOf('3')}`);

console.log('\nTab rendering');
const chords = ['C', 'Am'];
const systems = renderTab(scaleTab, chords, 17, 2);
check('renders one system for two bars', systems.length === 1, String(systems.length));
check('six string lines per system', systems[0].lines.length === 6);
check('lines are all the same width',
  new Set(systems[0].lines.map((l) => l.length)).size === 1,
  systems[0].lines.map((l) => l.length).join(','));
check('two bar separators plus the label separator',
  (systems[0].lines[0].match(/\|/g) || []).length === 3,
  systems[0].lines[0]);
check('top line is the high e string', systems[0].lines[0].startsWith('e|'), systems[0].lines[0]);
check('chord row lines up with the tab', systems[0].chordLine.length === systems[0].lines[0].length);

console.log('\n' + systems[0].chordLine);
console.log(systems[0].lines.join('\n'));

const twoDigit = [{ id: 0, start: 0, end: 0.5, midi: 64, string: 5, fret: 12, velocity: 1 }];
const twoDigitSystems = renderTab(twoDigit, [''], 17, 1);
check('two-digit frets occupy two columns', twoDigitSystems[0].lines[0].includes('12'), twoDigitSystems[0].lines[0]);

console.log('\nChord naming');
const note = (midi, start = 0, end = 1, velocity = 0.8) => ({ midi, start, end, velocity });
check('C E G is C', chordLabel([note(48), note(52), note(55)]) === 'C', chordLabel([note(48), note(52), note(55)]));
check('A C# E is A', chordLabel([note(57), note(61), note(64)]) === 'A', chordLabel([note(57), note(61), note(64)]));
check('C Eb G Bb is Cm7', chordLabel([note(48), note(51), note(55), note(58)]) === 'Cm7', chordLabel([note(48), note(51), note(55), note(58)]));
check('G B D F is G7', chordLabel([note(43), note(47), note(50), note(53)]) === 'G7', chordLabel([note(43), note(47), note(50), note(53)]));
check('empty bar has no label', chordLabel([]) === '');

console.log('\nMelody voice');
const melodyMix = [
  note(40, 0, 1, 0.9), note(55, 0.01, 1, 0.8), note(64, 0.02, 1, 0.7),
  note(43, 0.5, 1.4, 0.85), note(59, 0.51, 1.4, 0.6), note(67, 0.52, 1.4, 0.65),
];
const melodyLine = extractMelody(melodyMix);
check('one note per attack', melodyLine.length === 2, String(melodyLine.length));
check('the top of each attack wins', melodyLine.map((n) => n.midi).join(',') === '64,67',
  melodyLine.map((n) => n.midi).join(','));
check('the line is cut at the next onset', Math.abs(melodyLine[0].end - 0.5) < 1e-9,
  String(melodyLine[0].end));
check('the source note events are untouched', melodyMix[0].end === 1 && melodyMix[2].end === 1);

const melodyRun = [note(64, 0, 0.3), note(67, 0.4, 0.7), note(69, 0.8, 1.1)];
const melodyRunLine = extractMelody(melodyRun);
check('a monophonic line passes through', melodyRunLine.map((n) => n.midi).join(',') === '64,67,69',
  melodyRunLine.map((n) => n.midi).join(','));
check('short notes are not stretched', melodyRunLine.every((n, i) => n.end === melodyRun[i].end));

const fastRepeat = [0, 0.09, 0.18].map((start) => note(64, start, start + 0.08));
check('fast repeated notes stay separate', extractMelody(fastRepeat).length === 3,
  String(extractMelody(fastRepeat).length));

const strum = [40, 45, 50, 55, 59, 64].map((midi, i) => note(midi, i * 0.02, 1, 0.8));
const strumLine = extractMelody(strum);
check('a rolled chord collapses to one note', strumLine.length === 1, String(strumLine.length));
check('the top of a rolled chord wins', strumLine[0].midi === 64, String(strumLine[0]?.midi));

const unplayableTop = [note(88, 0, 1, 0.9), note(64, 0.01, 1, 0.5)];
check('an unplayable top does not hide a playable line',
  extractMelody(unplayableTop).map((n) => n.midi).join(',') === '64',
  extractMelody(unplayableTop).map((n) => n.midi).join(','));

const quietTop = [note(60, 0, 1, 0.95), note(76, 0, 1, 0.2)];
check('a much stronger lower line can beat a quiet top', extractMelody(quietTop)[0].midi === 60,
  String(extractMelody(quietTop)[0].midi));

const octave = [note(48, 0, 1, 0.8), note(60, 0, 1, 0.7)];
check('octave doubling keeps the upper note', extractMelody(octave)[0].midi === 60,
  String(extractMelody(octave)[0].midi));

const leap = [note(64, 0, 0.4, 0.8), note(76, 0.5, 1, 0.5), note(65, 0.5, 1, 0.65)];
check('a much weaker leap gives way to a step', extractMelody(leap)[1].midi === 65,
  String(extractMelody(leap)[1].midi));

const fastLine = [0, 0.03, 0.08, 0.14, 0.20, 0.26, 0.32, 0.38]
  .map((start, i) => note(60 + i, start, start + 0.02, 0.8));
const fastMelody = extractMelody(fastLine);
check('a 30 ms+ line keeps every attack', fastMelody.length === fastLine.length,
  `${fastMelody.length}/${fastLine.length}`);
const fastTab = arrange(fastMelody, 17, MELODY_ONSET_GAP);
check('a fast line stays separate through arrangement', fastTab.length === fastMelody.length,
  `${fastTab.length}/${fastMelody.length}`);
check('the arranged fast line has one attack per note',
  new Set(fastTab.map((n) => n.start)).size === fastTab.length);

const melodyTab = arrange(melodyLine);
check('the melody survives arrangement', melodyTab.length === melodyLine.length,
  `${melodyTab.length}/${melodyLine.length}`);
check('the arranged melody has one attack per note',
  new Set(melodyTab.map((n) => n.start)).size === melodyTab.length);

check('empty input gives an empty line', extractMelody([]).length === 0);
check('a single playable note survives', extractMelody([note(64, 0, 1)]).length === 1);
check('an entirely unplayable clip gives an empty line', extractMelody([note(30, 0, 1), note(90, 0, 1)]).length === 0);
check('melody uses its own two-frame onset gap', MELODY_ONSET_GAP === 0.025);

console.log('\nReference parity (basic-pitch 0.4.0)');
{
  const GOLDEN = join(dirname(fileURLToPath(import.meta.url)), 'golden');
  const reference = JSON.parse(readFileSync(join(GOLDEN, 'riff.reference.json'), 'utf8'));
  const raw = readFileSync(join(GOLDEN, 'riff.activations.bin'));
  const floats = new Float32Array(
    raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength),
  );
  const size = reference.frameCount * reference.bins;
  const decoded = decodeNotes(
    floats.subarray(0, size),
    floats.subarray(size, size * 2),
    reference.frameCount,
  );

  check(
    "the riff keeps basic-pitch's frame count",
    modelFrameCount(reference.audioSamples) === reference.frameCount,
    `port ${modelFrameCount(reference.audioSamples)} vs reference ${reference.frameCount}`,
  );

  // Match on pitch, then nearest start within a twentieth of a second.
  const unmatchedReference = [];
  const remaining = [...decoded];
  for (const note of [...reference.noteEvents].sort((a, b) => a.start - b.start)) {
    let index = -1;
    let best = Infinity;
    remaining.forEach((candidate, i) => {
      if (candidate.midi !== note.midi) return;
      const distance = Math.abs(candidate.start - note.start);
      if (distance < best) {
        best = distance;
        index = i;
      }
    });
    if (index >= 0 && best <= 0.02) remaining.splice(index, 1);
    else unmatchedReference.push(`midi ${note.midi} at ${note.start.toFixed(3)}s`);
  }

  check('the decoder finds every note basic-pitch finds',
    unmatchedReference.length === 0, unmatchedReference.join(', '));
  check('the decoder invents no notes basic-pitch misses',
    remaining.length === 0,
    remaining.map((n) => `midi ${n.midi} at ${n.start.toFixed(3)}s`).join(', '));
  console.log(`  (${decoded.length} notes decoded from activations basic-pitch recorded)`);
}

console.log('\nPlucked-string tuning');
for (const midi of [40, 52, 57, 64, 69, 76, 83, 88]) {
  const { out, sr } = renderPlucked(midi);
  const target = 440 * Math.pow(2, (midi - 69) / 12);
  const measured = measureFrequency(out, sr, target);
  const cents = 1200 * Math.log2(measured / target);
  check(`midi ${midi} within 5 cents`, Math.abs(cents) < 5, `${cents.toFixed(2)} cents (${measured.toFixed(2)} Hz)`);
}

// A small mirror of TabPlayer's prepare contract: a voice change stops at zero,
// the cached path must clear the spinner, and an older render must not land after
// a newer request.
function prepareGate() {
  let generation = 0;
  let prepared = null;
  let preparing = false;
  let playing = false;
  let playhead = 0;
  return {
    get audio() { return prepared?.audio ?? null; },
    get preparing() { return preparing; },
    get playing() { return playing; },
    get playhead() { return playhead; },
    isPrepared(documentID) { return prepared?.documentID === documentID; },
    playAt(time) { playing = true; playhead = time; },
    async prepare(key, documentID, render) {
      generation += 1;
      const current = generation;
      playing = false;
      playhead = 0;
      if (prepared && key === prepared.key) {
        preparing = false;
        prepared = { key, documentID, audio: prepared.audio };
        return;
      }
      preparing = true;
      const rendered = await render();
      if (current !== generation) return;
      preparing = false;
      prepared = { key, documentID, audio: rendered };
    },
  };
}

// Mirrors the result transport's source contract: Original is available while
// the tab synth renders, but Tab is unlocked only by a buffer for this document.
function playbackSwitchGate() {
  let mode = 'tab';
  const tab = { time: 0, playing: false, preparing: false, prepared: true };
  const original = { time: 0, playing: false, ready: true };
  const active = () => (mode === 'tab' ? tab : original);
  return {
    get mode() { return mode; },
    get time() { return active().time; },
    get playing() { return active().playing; },
    setTab(time, playing) {
      tab.time = time;
      tab.playing = playing;
      tab.prepared = true;
      tab.preparing = false;
    },
    setOriginal(time, playing, ready = true) {
      original.time = time;
      original.playing = playing;
      original.ready = ready;
    },
    markTabPreparing() { tab.preparing = true; },
    markTabPrepared() { tab.preparing = false; tab.prepared = true; },
    markTabRebuilt() {
      tab.playing = false;
      tab.prepared = false;
      tab.time = 0;
    },
    toggle() {
      if (mode === 'tab') {
        if (tab.preparing || !tab.prepared) return false;
      } else if (!original.ready) {
        return false;
      }
      active().playing = !active().playing;
      return true;
    },
    switchTo(next) {
      if (next === mode) return false;
      if (next === 'original' && !original.ready) return false;
      if (next === 'tab' && (tab.preparing || !tab.prepared)) return false;
      const time = active().time;
      const playing = active().playing;
      tab.playing = false;
      original.playing = false;
      mode = next;
      active().time = time;
      active().playing = playing;
      return true;
    },
    stop() {
      tab.playing = false;
      original.playing = false;
      tab.time = 0;
      original.time = 0;
    },
  };
}

// Mirrors the result transport's scrub transaction. A drag pauses once and
// keeps the play intent until release; a value-only accessibility change pauses,
// seeks and resumes in one step. Both clamp to the active source's duration.
function seekGate() {
  let mode = 'tab';
  let scrubbing = false;
  let wasPlaying = false;
  const tab = { time: 0, duration: 10, playing: false, preparing: false, prepared: true, notes: 1 };
  const original = { time: 0, duration: 20, playing: false, ready: true };
  const active = () => (mode === 'tab' ? tab : original);
  const canSeek = () => active().duration > 0
    && (mode === 'tab' ? tab.notes > 0 && tab.prepared && !tab.preparing : original.ready);
  const canPlay = () => mode === 'tab'
    ? tab.notes > 0 && tab.prepared && !tab.preparing
    : original.ready;
  const resume = () => {
    if (!canSeek() || active().time >= active().duration - 0.05) return false;
    active().playing = true;
    return true;
  };
  return {
    get mode() { return mode; },
    get time() { return active().time; },
    get playing() { return active().playing; },
    get scrubbing() { return scrubbing; },
    canPlay,
    setTab(time, playing, notes = 1) {
      tab.time = time;
      tab.playing = playing;
      tab.notes = notes;
      tab.prepared = true;
      tab.preparing = false;
    },
    setOriginal(time, playing, ready = true) {
      original.time = time;
      original.playing = playing;
      original.ready = ready;
    },
    setMode(next) { mode = next; },
    markTabPreparing() { tab.preparing = true; },
    begin() {
      if (!canSeek() || scrubbing) return false;
      wasPlaying = active().playing;
      scrubbing = true;
      active().playing = false;
      return true;
    },
    seek(time) {
      if (!canSeek()) return false;
      const playing = active().playing;
      if (playing) active().playing = false;
      active().time = Math.min(Math.max(0, time), active().duration);
      if (playing && !scrubbing) resume();
      return true;
    },
    end() {
      if (!scrubbing) return false;
      const shouldResume = wasPlaying;
      scrubbing = false;
      wasPlaying = false;
      if (shouldResume) resume();
      return true;
    },
    cancel() {
      scrubbing = false;
      wasPlaying = false;
    },
  };
}

console.log('\nPlayback source switch');
{
  const gate = playbackSwitchGate();
  gate.setTab(4.25, true);
  check('a source switch keeps the playhead and play state',
    gate.switchTo('original') && gate.mode === 'original' && gate.time === 4.25 && gate.playing);
  check('switching back to a prepared tab keeps the position',
    gate.switchTo('tab') && gate.time === 4.25 && gate.playing);

  gate.markTabRebuilt();
  gate.markTabPreparing();
  check('playback cannot start a pending tab rebuild', !gate.toggle());
  check('Original is available while the tab renders', gate.switchTo('original'));
  check('a rebuild does not carry play intent to Original', gate.time === 0 && !gate.playing);
  check('Tab stays locked until the new buffer is ready', !gate.switchTo('tab'));
  gate.markTabPrepared();
  check('Tab unlocks when the current buffer is ready', gate.switchTo('tab'));

  const unavailable = playbackSwitchGate();
  unavailable.setOriginal(0, false, false);
  check('Original cannot be selected without a playable file', !unavailable.switchTo('original'));

  gate.stop();
  check('stopping the transport clears both clocks', gate.time === 0 && !gate.playing);
}

console.log('\nPlayback seek');
{
  const gate = seekGate();
  gate.setTab(3, true);
  check('starting a scrub pauses the active transport',
    gate.begin() && gate.scrubbing && !gate.playing);
  check('a drag moves the playhead while paused',
    gate.seek(4.5) && gate.time === 4.5 && !gate.playing);
  check('releasing restores play intent', gate.end() && !gate.scrubbing && gate.playing);

  gate.setTab(9.95, true);
  gate.begin();
  check('a drag clamps to the tab duration', gate.seek(99) && gate.time === 10);
  check('a scrub at the end does not restart playback',
    gate.end() && !gate.playing && gate.time === 10);

  gate.setTab(2, false);
  gate.begin();
  gate.seek(5);
  check('a paused scrub stays paused on release', gate.end() && !gate.playing && gate.time === 5);

  gate.setTab(3, true);
  check('a value-only seek pauses, moves and resumes',
    gate.seek(6) && gate.time === 6 && gate.playing && !gate.scrubbing);

  gate.setMode('original');
  gate.setOriginal(18, true);
  gate.begin();
  check('a drag clamps to the original duration', gate.seek(99) && gate.time === 20);
  check('releasing at the original end stays paused', gate.end() && !gate.playing);

  gate.setMode('tab');
  gate.setTab(1, true);
  gate.markTabPreparing();
  check('a tab rebuild blocks seeking until its buffer is ready',
    !gate.begin() && !gate.seek(2));

  gate.setMode('original');
  check('Original remains seekable while the tab renders', gate.begin() && gate.scrubbing);
  gate.cancel();
  check('cancelling a scrub clears its pause intent', !gate.scrubbing && !gate.end());

  gate.setMode('tab');
  gate.setTab(0, false, 0);
  check('an empty tab cannot play or seek', !gate.canPlay() && !gate.begin());
  gate.setMode('original');
  gate.setOriginal(4, false);
  check('Original still plays with an empty tab', gate.canPlay());
  check('Original still seeks with an empty tab',
    gate.begin() && gate.seek(5) && gate.time === 5);
  gate.end();
}

console.log('\nPlayer prepare handoff');
{
  const player = prepareGate();
  await player.prepare('full', 'mix-1', async () => 'full-audio');
  check('a prepared buffer belongs to its document',
    player.isPrepared('mix-1') && !player.isPrepared('mix-2'));
  player.playAt(3.5);
  let finishMelody;
  const melody = player.prepare('melody', 'melody', () => new Promise((resolve) => { finishMelody = resolve; }));
  check('a voice change stops playback at zero', !player.playing && player.playhead === 0);
  await player.prepare('full', 'mix-2', async () => 'full-audio-2');
  check('returning to cached audio clears the spinner', player.preparing === false);
  check('a cached buffer updates its document',
    player.isPrepared('mix-2') && !player.isPrepared('mix-1'));
  finishMelody('melody-audio');
  await melody;
  check('a stale render cannot replace the cached voice', player.audio === 'full-audio', player.audio);
  check('a stale render leaves the spinner clear', player.preparing === false);
  check('a stale render cannot claim the document',
    player.isPrepared('mix-2') && !player.isPrepared('melody'));
  check('a stale render does not resume playback', !player.playing && player.playhead === 0);

  const racing = prepareGate();
  await racing.prepare('full', 'mix', async () => 'full-audio');
  let finishOlder;
  let finishNewer;
  const older = racing.prepare('melody', 'melody-1', () => new Promise((resolve) => { finishOlder = resolve; }));
  const newer = racing.prepare('melody', 'melody-2', () => new Promise((resolve) => { finishNewer = resolve; }));
  finishOlder('older-audio');
  await older;
  check('an older render resolving first leaves the newer spinner on', racing.preparing);
  check('an older render resolving first keeps the current audio', racing.audio === 'full-audio', racing.audio);
  finishNewer('newer-audio');
  await newer;
  check('the newer render commits its audio', racing.audio === 'newer-audio', racing.audio);
  check('the newer render clears the spinner', !racing.preparing);
}

console.log('\n' + (failures.length === 0
  ? `All checks passed.`
  : `${failures.length} check(s) failed:\n  - ${failures.join('\n  - ')}`));
process.exit(failures.length === 0 ? 0 : 1);
