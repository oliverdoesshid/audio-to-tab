// Line-for-line mirror of BasicPitchPipeline.decodeNotes in Swift.
//
// The point of this file is *not* to be right in isolation: it exists so that
// activations captured from the real basic-pitch model can be run through the
// same decoder the app uses and compared against basic-pitch's own note list.
// Anywhere these two disagree is a bug in the Swift port.

// Exported so the bench cannot drift from the decoder's window geometry.
export const BINS = 88;
const MIDI_OFFSET = 21;
const ONSET_THRESHOLD = 0.5;
const FRAME_THRESHOLD = 0.3;
const MIN_NOTE_LENGTH_FRAMES = 11;
const ENERGY_TOLERANCE = 11;
const LOWEST_MIDI = 40;
const HIGHEST_MIDI = 88;

export const SAMPLE_RATE = 22050;
export const FFT_HOP = 256;
export const AUDIO_N_SAMPLES = 43844;
export const FRAMES_PER_WINDOW = 172;
export const OVERLAP = 30;
export const KEPT = FRAMES_PER_WINDOW - OVERLAP;
export const HOP = AUDIO_N_SAMPLES - OVERLAP * FFT_HOP;
export const PAD_FRONT = (OVERLAP * FFT_HOP) / 2;
const ANNOTATIONS_FPS = 86;
const WINDOW_OFFSET =
  (FFT_HOP / SAMPLE_RATE) * (FRAMES_PER_WINDOW - AUDIO_N_SAMPLES / FFT_HOP) + 0.0018;

/** Frames basic_pitch keeps for this many samples: floor(samples * 86 / sr). */
export function modelFrameCount(sampleCount) {
  const windows = Math.ceil((sampleCount + PAD_FRONT) / HOP);
  return Math.min(windows * KEPT, Math.floor((sampleCount * ANNOTATIONS_FPS) / SAMPLE_RATE));
}

export function frameTime(frame) {
  const original = (frame * FFT_HOP) / SAMPLE_RATE;
  const windowNumber = Math.floor(frame / FRAMES_PER_WINDOW);
  return original - WINDOW_OFFSET * windowNumber;
}

/** @param {Float32Array} sourceFrames @param {Float32Array} sourceOnsets */
export function decodeNotes(sourceFrames, sourceOnsets, frameCount) {
  if (frameCount <= 1) return [];

  const onsets = Float32Array.from(sourceOnsets);
  const frames = Float32Array.from(sourceFrames);

  // 1. Restrict to the playable range.
  const firstBin = Math.max(0, LOWEST_MIDI - MIDI_OFFSET);
  const lastBin = Math.min(BINS, HIGHEST_MIDI - MIDI_OFFSET + 1);
  for (let frame = 0; frame < frameCount; frame++) {
    const base = frame * BINS;
    for (let bin = 0; bin < firstBin; bin++) {
      onsets[base + bin] = 0;
      frames[base + bin] = 0;
    }
    for (let bin = lastBin; bin < BINS; bin++) {
      onsets[base + bin] = 0;
      frames[base + bin] = 0;
    }
  }

  // 2. Add onsets inferred from sharp rises in frame activity.
  const maxOnset = max(onsets);
  const differences = new Float32Array(frameCount * BINS);
  let maxDifference = 0;
  for (let frame = 0; frame < frameCount; frame++) {
    for (let bin = 0; bin < BINS; bin++) {
      const current = frames[frame * BINS + bin];
      let smallest = Number.POSITIVE_INFINITY;
      for (let step = 1; step <= 2; step++) {
        const previous = frame - step >= 0 ? frames[(frame - step) * BINS + bin] : 0;
        smallest = Math.min(smallest, current - previous);
      }
      if (frame < 2 || smallest < 0) smallest = 0;
      differences[frame * BINS + bin] = smallest;
      if (smallest > maxDifference) maxDifference = smallest;
    }
  }
  if (maxDifference > 0) {
    const scale = maxOnset / maxDifference;
    for (let index = 0; index < differences.length; index++) {
      differences[index] *= scale;
      if (differences[index] > onsets[index]) onsets[index] = differences[index];
    }
  }

  // 3. Local maxima of the onset matrix above the threshold.
  const peaks = [];
  for (let frame = 1; frame < frameCount - 1; frame++) {
    for (let bin = 0; bin < BINS; bin++) {
      const value = onsets[frame * BINS + bin];
      if (value < ONSET_THRESHOLD) continue;
      if (value > onsets[(frame - 1) * BINS + bin] && value > onsets[(frame + 1) * BINS + bin]) {
        peaks.push({ frame, bin });
      }
    }
  }
  peaks.sort((a, b) => (a.frame === b.frame ? b.bin - a.bin : b.frame - a.frame));

  // 4. Walk backwards through the onsets, growing each note until energy drops.
  const remaining = Float32Array.from(frames);
  const notes = [];

  for (const peak of peaks) {
    if (peak.frame >= frameCount - 1) continue;
    const bin = peak.bin;
    let frame = peak.frame + 1;
    let quiet = 0;
    while (frame < frameCount - 1 && quiet < ENERGY_TOLERANCE) {
      quiet = remaining[frame * BINS + bin] < FRAME_THRESHOLD ? quiet + 1 : 0;
      frame += 1;
    }
    frame -= quiet;
    if (!(frame - peak.frame > MIN_NOTE_LENGTH_FRAMES)) continue;

    for (let index = peak.frame; index < frame; index++) {
      remaining[index * BINS + bin] = 0;
      if (bin < BINS - 1) remaining[index * BINS + bin + 1] = 0;
      if (bin > 0) remaining[index * BINS + bin - 1] = 0;
    }
    notes.push({
      startFrame: peak.frame,
      endFrame: frame,
      midi: bin + MIDI_OFFSET,
      velocity: mean(frames, peak.frame, frame, bin),
    });
  }

  // 5. "Melodia" pass: sustained notes the onset detector missed.
  for (;;) {
    let loudest = -1;
    let loudestValue = Number.NEGATIVE_INFINITY;
    for (let index = 0; index < remaining.length; index++) {
      if (remaining[index] > loudestValue) {
        loudestValue = remaining[index];
        loudest = index;
      }
    }
    if (loudest < 0 || !(loudestValue > FRAME_THRESHOLD)) break;
    remaining[loudest] = 0;
    const bin = loudest % BINS;
    const middle = Math.floor(loudest / BINS);

    let forward = middle + 1;
    let quiet = 0;
    while (forward < frameCount - 1 && quiet < ENERGY_TOLERANCE) {
      const offset = forward * BINS + bin;
      quiet = remaining[offset] < FRAME_THRESHOLD ? quiet + 1 : 0;
      remaining[offset] = 0;
      if (bin < BINS - 1) remaining[offset + 1] = 0;
      if (bin > 0) remaining[offset - 1] = 0;
      forward += 1;
    }
    const endFrame = forward - 1 - quiet;

    let backward = middle - 1;
    quiet = 0;
    while (backward > 0 && quiet < ENERGY_TOLERANCE) {
      const offset = backward * BINS + bin;
      quiet = remaining[offset] < FRAME_THRESHOLD ? quiet + 1 : 0;
      remaining[offset] = 0;
      if (bin < BINS - 1) remaining[offset + 1] = 0;
      if (bin > 0) remaining[offset - 1] = 0;
      backward -= 1;
    }
    const startFrame = backward + 1 + quiet;

    if (!(startFrame >= 0 && endFrame < frameCount && startFrame < endFrame)) continue;
    if (!(endFrame - startFrame > MIN_NOTE_LENGTH_FRAMES)) continue;

    notes.push({
      startFrame,
      endFrame,
      midi: bin + MIDI_OFFSET,
      velocity: mean(frames, startFrame, endFrame, bin),
    });
  }

  return notes.map((note) => ({
    ...note,
    start: frameTime(note.startFrame),
    end: frameTime(note.endFrame),
  }));
}

function mean(frames, from, to, bin) {
  if (to <= from) return 0;
  let sum = 0;
  for (let frame = from; frame < to; frame++) sum += frames[frame * BINS + bin];
  return sum / (to - from);
}

function max(array) {
  let best = Number.NEGATIVE_INFINITY;
  for (let i = 0; i < array.length; i++) if (array[i] > best) best = array[i];
  return best === Number.NEGATIVE_INFINITY ? 0 : best;
}
