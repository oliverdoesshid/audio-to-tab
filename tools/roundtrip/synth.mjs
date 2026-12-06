// JavaScript transliteration of AudioToTab/Playback/TabAudioRenderer.swift.
//
// The bench has to render the same instrument the app plays, so the voice
// allocation, tuning, excitation noise, allpass fractional delay, feedback
// filter and soft clip are mirrored from the Swift source. This file is not
// shipped in the app; it exists so known tabs can be turned into audio and sent
// through the model without a Mac in the loop.
//
// Swift does its arithmetic in `Float`; this uses doubles and stores samples in
// a Float32Array. The difference is around 1e-7 per sample and is far below the
// 16-bit resolution of the model input.
//
// The second job here is the decode step the app gets from AVAssetReader:
// 44.1 kHz render -> anti-aliased 2:1 decimation -> 22.05 kHz mono. A windowed
// sinc keeps the harmonics that matter while removing everything above 11 kHz,
// where a naive every-other-sample decimation would fold aliases back down.

export const SAMPLE_RATE = 44100;
export const MODEL_SAMPLE_RATE = 22050;

const VOICE_COUNT = 12;
const DELAY_CAPACITY = 2048;
const LONGEST_RING = 8.0;
const MAXIMUM_DURATION = 320;

/**
 * Render plucked notes exactly as TabAudioRenderer.render(notes:duration:) does.
 * @param {{start:number,end:number,midi:number,velocity:number}[]} notes seconds
 * @param {number} duration seconds
 * @returns {Float32Array} 44.1 kHz mono samples
 */
export function renderNotes(notes, duration) {
  const totalFrames = Math.max(1, Math.trunc(Math.min(duration, MAXIMUM_DURATION) * SAMPLE_RATE));
  const output = new Float32Array(totalFrames);
  if (notes.length === 0) return output;

  const delays = new Float32Array(VOICE_COUNT * DELAY_CAPACITY);
  const voices = Array.from({ length: VOICE_COUNT }, (_, index) => ({
    active: false,
    base: index * DELAY_CAPACITY,
    length: 0,
    writePosition: 0,
    allpassCoefficient: 0,
    allpassInput: 0,
    allpassOutput: 0,
    previous: 0,
    gain: 0,
    decay: 0.9965,
    endsAt: 0,
    startedAt: 0,
  }));

  // Stable sort, matching Swift's `sorted { $0.start < $1.start }`.
  const ordered = [...notes].sort((a, b) => a.start - b.start);
  const onsets = ordered.map((note) => Math.max(0, Math.trunc(note.start * SAMPLE_RATE)));
  const offsets = ordered.map((note) => Math.max(0, Math.trunc(note.end * SAMPLE_RATE)));
  let nextNote = 0;
  let seed = 0x9e3779b9 >>> 0;

  for (let frame = 0; frame < totalFrames; frame += 1) {
    while (nextNote < ordered.length && onsets[nextNote] <= frame) {
      const note = ordered[nextNote];
      const slot = freeVoice(voices);
      seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
      start(
        voices[slot],
        delays,
        note.midi,
        note.velocity,
        frame,
        Math.max(frame + 64, Math.min(totalFrames, offsets[nextNote])),
        seed,
      );
      nextNote += 1;
    }

    let mix = 0;
    for (let index = 0; index < VOICE_COUNT; index += 1) {
      if (voices[index].active) mix += advance(voices[index], delays, frame);
    }

    // Same rational soft clip as the app: overlapping notes can't clip.
    output[frame] = (mix / (1 + Math.abs(mix))) * 0.9;
  }

  return output;
}

function freeVoice(voices) {
  const free = voices.findIndex((voice) => !voice.active);
  if (free >= 0) return free;
  let quietest = 0;
  let lowest = Number.POSITIVE_INFINITY;
  voices.forEach((voice, index) => {
    if (voice.gain < lowest) {
      lowest = voice.gain;
      quietest = index;
    }
  });
  return quietest;
}

function start(voice, delays, midi, velocity, startsAt, endsAt, seed) {
  const frequency = 440.0 * Math.pow(2.0, (midi - 69) / 12.0);
  // Two-point averaging in the feedback path adds half a sample, so tune to period - 0.5.
  const target = Math.max(3.0, SAMPLE_RATE / frequency - 0.5);
  const whole = Math.max(4, Math.trunc(target));
  const clamped = Math.min(whole, DELAY_CAPACITY - 2);
  const fraction = Math.max(0, Math.min(0.999, target - clamped));

  voice.length = clamped;
  voice.allpassCoefficient = (1 - fraction) / (1 + fraction);
  voice.allpassInput = 0;
  voice.allpassOutput = 0;
  voice.writePosition = 0;
  voice.previous = 0;
  voice.gain = Math.max(0.06, Math.min(1, velocity)) * 0.17;
  voice.endsAt = endsAt;
  voice.startedAt = startsAt;
  voice.active = true;

  let state = (seed | 1) >>> 0;
  for (let index = 0; index < clamped; index += 1) {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    delays[voice.base + index] = (state | 0) / 2147483647;
  }
}

function advance(voice, delays, frame) {
  const { base, length } = voice;
  if (length <= 4) {
    voice.active = false;
    return 0;
  }

  const raw = delays[base + voice.writePosition];
  const allpassed = voice.allpassCoefficient * (raw - voice.allpassOutput) + voice.allpassInput;
  voice.allpassInput = raw;
  voice.allpassOutput = allpassed;

  const filtered = (allpassed + voice.previous) * 0.5 * voice.decay;
  voice.previous = allpassed;
  delays[base + voice.writePosition] = filtered;

  voice.writePosition += 1;
  if (voice.writePosition >= length) voice.writePosition = 0;

  if (frame > voice.endsAt) {
    voice.gain *= 0.9992;
    if (voice.gain < 0.0008) voice.active = false;
  }
  if (frame - voice.startedAt > Math.trunc(LONGEST_RING * SAMPLE_RATE)) {
    voice.active = false;
  }

  return allpassed * voice.gain;
}

// ------------------------------------------------------------------ resampling

const KERNEL_HALF = 31;
const CUTOFF = 10000 / SAMPLE_RATE; // passband edge, well under the 11.025 kHz target Nyquist
const KAISER_BETA = 8.5;

const KERNEL = (() => {
  const taps = new Float64Array(KERNEL_HALF * 2 + 1);
  let total = 0;
  for (let offset = -KERNEL_HALF; offset <= KERNEL_HALF; offset += 1) {
    const sinc = offset === 0
      ? 2 * CUTOFF
      : Math.sin(2 * Math.PI * CUTOFF * offset) / (Math.PI * offset);
    const ratio = offset / KERNEL_HALF;
    const window = besselI0(KAISER_BETA * Math.sqrt(Math.max(0, 1 - ratio * ratio)))
      / besselI0(KAISER_BETA);
    taps[offset + KERNEL_HALF] = sinc * window;
    total += sinc * window;
  }
  for (let index = 0; index < taps.length; index += 1) taps[index] /= total;
  return taps;
})();

function besselI0(x) {
  let sum = 1;
  let term = 1;
  for (let k = 1; k < 40; k += 1) {
    term *= (x / (2 * k)) ** 2;
    sum += term;
    if (term < sum * 1e-12) break;
  }
  return sum;
}

/**
 * 44.1 kHz -> 22.05 kHz with a Kaiser-windowed low-pass. Monophonic, like the
 * app's AVAssetReader output.
 * @param {Float32Array} input
 * @returns {Float32Array}
 */
export function toModelRate(input) {
  const length = Math.floor(input.length / 2);
  const output = new Float32Array(length);
  for (let index = 0; index < length; index += 1) {
    const center = index * 2;
    let sum = 0;
    for (let offset = -KERNEL_HALF; offset <= KERNEL_HALF; offset += 1) {
      const source = center + offset;
      if (source < 0 || source >= input.length) continue;
      sum += input[source] * KERNEL[offset + KERNEL_HALF];
    }
    output[index] = sum;
  }
  return output;
}

// ---------------------------------------------------------------------- WAV

/** 16-bit mono PCM WAV, the format the bundled sample and the fixture use. */
export function toWav(samples, sampleRate = MODEL_SAMPLE_RATE) {
  const dataSize = samples.length * 2;
  const buffer = Buffer.alloc(44 + dataSize);
  buffer.write("RIFF", 0, "latin1");
  buffer.writeUInt32LE(36 + dataSize, 4);
  buffer.write("WAVE", 8, "latin1");
  buffer.write("fmt ", 12, "latin1");
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20);
  buffer.writeUInt16LE(1, 22);
  buffer.writeUInt32LE(sampleRate, 24);
  buffer.writeUInt32LE(sampleRate * 2, 28);
  buffer.writeUInt16LE(2, 32);
  buffer.writeUInt16LE(16, 34);
  buffer.write("data", 36, "latin1");
  buffer.writeUInt32LE(dataSize, 40);
  for (let index = 0; index < samples.length; index += 1) {
    const clamped = Math.max(-1, Math.min(1, samples[index]));
    buffer.writeInt16LE(Math.round(clamped * 32767), 44 + index * 2);
  }
  return buffer;
}

// ------------------------------------------------------------ measurements

/**
 * Fundamental of a plucked note, by scanning a Hann-windowed DFT around the
 * expected pitch. Precise enough to catch the detuning the allpass delay fixes.
 */
export function measureFrequency(samples, sampleRate, center) {
  const window = Math.min(8192, samples.length);
  const start = Math.max(0, Math.floor(samples.length * 0.25));
  const size = Math.min(window, samples.length - start);
  const weights = new Float64Array(size);
  for (let n = 0; n < size; n += 1) {
    weights[n] = 0.5 - 0.5 * Math.cos((2 * Math.PI * n) / Math.max(1, size - 1));
  }

  let best = center;
  let bestMagnitude = -1;
  for (let frequency = center * 0.98; frequency <= center * 1.02; frequency += 0.02) {
    let real = 0;
    let imaginary = 0;
    for (let n = 0; n < size; n += 1) {
      const value = samples[start + n] * weights[n];
      const phase = (2 * Math.PI * frequency * n) / sampleRate;
      real += value * Math.cos(phase);
      imaginary -= value * Math.sin(phase);
    }
    const magnitude = Math.hypot(real, imaginary);
    if (magnitude > bestMagnitude) {
      bestMagnitude = magnitude;
      best = frequency;
    }
  }
  return best;
}
