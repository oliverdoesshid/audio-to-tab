// Note matching and scoring for the round-trip bench.
//
// The scoring rules are deliberately simple and documented in the generated
// report: a detection matches a scripted note when the MIDI number is identical
// and the onset is inside the window. Each side is used once, nearest onset
// first, so a single detection can never count for two scripted notes.

/** Absolute timing error, plus the signed median (positive = detection late). */
export function statistics(values) {
  if (values.length === 0) {
    return { median: null, meanAbs: null, p90: null, signedMedian: null };
  }
  const signed = [...values].sort((a, b) => a - b);
  const absolute = values.map(Math.abs).sort((a, b) => a - b);
  return {
    median: absolute[Math.floor(absolute.length / 2)],
    meanAbs: absolute.reduce((sum, value) => sum + value, 0) / absolute.length,
    p90: absolute[Math.min(absolute.length - 1, Math.ceil(absolute.length * 0.9) - 1)],
    signedMedian: signed[Math.floor(signed.length / 2)],
  };
}

export function rates(truePositives, falsePositives, falseNegatives) {
  const precision = truePositives + falsePositives === 0
    ? 0
    : truePositives / (truePositives + falsePositives);
  const recall = truePositives + falseNegatives === 0
    ? 0
    : truePositives / (truePositives + falseNegatives);
  return {
    precision,
    recall,
    f1: precision + recall === 0 ? 0 : (2 * precision * recall) / (precision + recall),
  };
}

/** One-to-one matching at a fixed onset tolerance. */
export function match(truth, detected, tolerance) {
  const used = new Uint8Array(detected.length);
  const pairs = [];
  const missed = [];

  for (const expected of [...truth].sort((a, b) => a.start - b.start)) {
    let best = -1;
    let bestDistance = Number.POSITIVE_INFINITY;
    for (let index = 0; index < detected.length; index += 1) {
      if (used[index] || detected[index].midi !== expected.midi) continue;
      const distance = Math.abs(detected[index].start - expected.start);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = index;
      }
    }
    if (best >= 0 && bestDistance <= tolerance) {
      used[best] = 1;
      pairs.push({
        truth: expected,
        detection: detected[best],
        error: detected[best].start - expected.start,
      });
    } else {
      missed.push(expected);
    }
  }

  return { pairs, missed, extra: detected.filter((_, index) => !used[index]) };
}

/**
 * Partition the extra detections relative to the tab:
 *  - same pitch: a pitch the tab plays within 150 ms
 *  - octave: exactly 12 semitones from a nearby scripted note
 *  - no nearby: no scripted note of any pitch within 150 ms
 *  - other interval: a nearby note at some other interval
 */
export function classifyExtras(extra, truth) {
  let samePitch = 0;
  let octave = 0;
  let noNearby = 0;
  let otherPitch = 0;

  for (const detection of extra) {
    const nearby = truth.filter((note) => Math.abs(note.start - detection.start) <= 0.15);
    if (nearby.some((note) => note.midi === detection.midi)) {
      samePitch += 1;
    } else if (nearby.some((note) => Math.abs(note.midi - detection.midi) === 12)) {
      octave += 1;
    } else if (nearby.length === 0) {
      noNearby += 1;
    } else {
      otherPitch += 1;
    }
  }

  return { samePitch, octave, noNearby, otherPitch };
}

/**
 * Score at the strict window and again at the timing-tolerant one. The second
 * pass exists because a strummed chord is often reported as one onset: the
 * pitches are there, but 50-80 ms after the scripted string attack.
 */
export function score(truth, detected, tolerance, looseTolerance) {
  const strict = match(truth, detected, tolerance);
  const loose = match(truth, detected, looseTolerance);
  const extras = classifyExtras(strict.extra, truth);
  const lateSamePitch = strict.missed.filter((note) => strict.extra.some(
    (detection) => detection.midi === note.midi
      && Math.abs(detection.start - note.start) <= looseTolerance,
  )).length;
  const strictRates = rates(strict.pairs.length, strict.extra.length, strict.missed.length);
  const looseRates = rates(loose.pairs.length, loose.extra.length, loose.missed.length);

  return {
    truth: truth.length,
    detected: detected.length,
    truePositives: strict.pairs.length,
    falsePositives: strict.extra.length,
    falseNegatives: strict.missed.length,
    precision: strictRates.precision,
    recall: strictRates.recall,
    f1: strictRates.f1,
    looseTruePositives: loose.pairs.length,
    looseFalsePositives: loose.extra.length,
    looseFalseNegatives: loose.missed.length,
    loosePrecision: looseRates.precision,
    looseRecall: looseRates.recall,
    looseF1: looseRates.f1,
    onset: statistics(strict.pairs.map((pair) => pair.error)),
    extras,
    lateSamePitch,
    absent: strict.missed.length - lateSamePitch,
    pairs: strict.pairs,
    missed: strict.missed,
    extra: strict.extra,
  };
}

/**
 * Score melody mode against an explicit melody line. The extractor returns one
 * selected note per attack; any selected note that is not the annotated melody
 * counts against tune precision, while accompaniment kept is the separate
 * "did it drop the accompaniment" signal. `detected` is the full detector output,
 * used only to separate upstream misses from notes this extractor left behind.
 */
export function scoreMelody(melody, accompaniment, selected, tolerance, looseTolerance, detected) {
  const strict = match(melody, selected, tolerance);
  const loose = match(melody, selected, looseTolerance);
  const available = match(melody, detected, tolerance);
  const availableTruth = new Set(available.pairs.map((pair) => pair.truth));
  const accompanimentStrict = match(accompaniment, selected, tolerance);
  const accompanimentAvailable = match(accompaniment, detected, tolerance);
  const strictRates = rates(strict.pairs.length, strict.extra.length, strict.missed.length);
  const looseRates = rates(loose.pairs.length, loose.extra.length, loose.missed.length);

  return {
    truth: melody.length,
    selected: selected.length,
    available: available.pairs.length,
    selectionRecall: available.pairs.length === 0 ? null : strict.pairs.length / available.pairs.length,
    missedUpstream: melody.length - available.pairs.length,
    truePositives: strict.pairs.length,
    falsePositives: strict.extra.length,
    falseNegatives: strict.missed.length,
    precision: strictRates.precision,
    recall: strictRates.recall,
    f1: strictRates.f1,
    looseTruePositives: loose.pairs.length,
    looseFalsePositives: loose.extra.length,
    looseFalseNegatives: loose.missed.length,
    loosePrecision: looseRates.precision,
    looseRecall: looseRates.recall,
    looseF1: looseRates.f1,
    accompanimentTruth: accompaniment.length,
    accompanimentAvailable: accompanimentAvailable.pairs.length,
    accompanimentKept: accompanimentStrict.pairs.length,
    accompanimentDropped: accompaniment.length === 0
      ? 0
      : 1 - accompanimentStrict.pairs.length / accompaniment.length,
    accompanimentDroppedOfDetected: accompanimentAvailable.pairs.length === 0
      ? null
      : 1 - accompanimentStrict.pairs.length / accompanimentAvailable.pairs.length,
    onset: statistics(strict.pairs.map((pair) => pair.error)),
    pairs: strict.pairs,
    missed: strict.missed,
    missedUpstreamNotes: strict.missed.filter((note) => !availableTruth.has(note)),
    missedSelectionNotes: strict.missed.filter((note) => availableTruth.has(note)),
    extra: strict.extra,
  };
}

/** 95% Wilson score interval lower bound, for small-sample caveats. */
export function wilsonLower(successes, total) {
  if (total === 0) return 0;
  const z = 1.959963984540054;
  const proportion = successes / total;
  const denominator = 1 + (z * z) / total;
  const center = proportion + (z * z) / (2 * total);
  const margin = z * Math.sqrt(
    (proportion * (1 - proportion)) / total + (z * z) / (4 * total * total),
  );
  return Math.max(0, (center - margin) / denominator);
}
