// Shared JavaScript mirror of AudioToTab/Tab/MelodyExtractor.swift.
//
// The bench needs the same melody selection as the validator: one tracked note
// per attack, scored against an explicit melody line. Keeping the mirror here
// means the app's test mirror and the round-trip measurement cannot drift apart.

export const STANDARD = [
  { name: "E", midi: 40 }, { name: "A", midi: 45 }, { name: "D", midi: 50 },
  { name: "G", midi: 55 }, { name: "B", midi: 59 }, { name: "e", midi: 64 },
];

export function placements(midi, maxFret, capo = 0) {
  const out = [];
  const relativeMaxFret = Math.max(0, maxFret - capo);
  STANDARD.forEach((string, index) => {
    const fret = midi - (string.midi + capo);
    if (fret >= 0 && fret <= relativeMaxFret) out.push({ string: index, fret });
  });
  return out;
}

export function isPlayable(midi, maxFret = 17, capo = 0) {
  return placements(midi, maxFret, capo).length > 0;
}

export const MELODY_ONSET_GAP = 0.025;

export function extractMelody(notes, maxFret = 17, capo = 0, transpose = 0) {
  const playable = notes.filter((note) => isPlayable(note.midi + transpose, maxFret, capo));
  if (playable.length <= 1) return playable;

  const ordered = [...playable].sort((a, b) => (a.start === b.start ? b.midi - a.midi : a.start - b.start));
  const groups = [];
  for (const note of ordered) {
    const last = groups[groups.length - 1];
    if (last && note.start - last[last.length - 1].start <= MELODY_ONSET_GAP) last.push(note);
    else groups.push([note]);
  }

  const salience = (note) => {
    const velocity = Math.min(1, Math.max(0, note.velocity));
    const register = Math.min(1, Math.max(0, (note.midi - 40) / 48));
    const sustain = Math.min(1.2, Math.max(0, note.end - note.start)) / 1.2;
    return 0.8 * velocity + 0.9 * register + 0.1 * sustain;
  };
  const scores = groups.map((group) => group.map(salience));
  let accumulated = scores[0];
  const back = [];

  for (let group = 1; group < groups.length; group += 1) {
    const previous = groups[group - 1];
    const current = groups[group];
    const next = new Array(current.length).fill(-Infinity);
    const pointers = new Array(current.length).fill(0);
    for (let candidate = 0; candidate < current.length; candidate += 1) {
      for (let predecessor = 0; predecessor < previous.length; predecessor += 1) {
        const step = Math.abs(current[candidate].midi - previous[predecessor].midi);
        const transition = 0.015 * Math.min(step, 12) + (step > 12 ? 0.1 : 0);
        const value = accumulated[predecessor] + scores[group][candidate] - transition;
        if (value > next[candidate]) {
          next[candidate] = value;
          pointers[candidate] = predecessor;
        }
      }
    }
    accumulated = next;
    back.push(pointers);
  }

  let chosen = 0;
  for (let index = 1; index < accumulated.length; index += 1) {
    if (accumulated[index] > accumulated[chosen]) chosen = index;
  }
  const picks = new Array(groups.length).fill(0);
  picks[groups.length - 1] = chosen;
  for (let group = groups.length - 1; group > 0; group -= 1) {
    chosen = back[group - 1][chosen];
    picks[group - 1] = chosen;
  }

  const line = [];
  for (let group = 0; group < groups.length; group += 1) {
    const note = { ...groups[group][picks[group]] };
    if (group + 1 < groups.length) {
      const nextOnset = groups[group + 1][0].start;
      note.end = Math.min(note.end, Math.max(note.start + 0.01, nextOnset));
    }
    if (note.end > note.start) line.push(note);
  }
  return line;
}
