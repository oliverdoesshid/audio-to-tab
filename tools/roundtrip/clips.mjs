// The known tabs the bench renders. Every note is written as (string, fret,
// onset), so the ground truth is the tab itself: no transcription, no
// arrangement, no matching heuristic can change what was played.
//
// `string` follows Fretboard.swift: 0 = low E, 1 = A, 2 = D, 3 = G, 4 = B,
// 5 = high e. All clips stay inside the app's standard tuning and 17-fret neck
// (MIDI 40..81), and inside Basic Pitch's decoded range (MIDI 40..88).

const LOW_E = 0;
const A = 1;
const D = 2;
const G = 3;
const B = 4;
const HIGH_E = 5;

const OPEN = [40, 45, 50, 55, 59, 64];

export const CLIP_TYPES = [
  { id: "single-line", label: "Single-note lines" },
  { id: "fast-line", label: "Fast single-note lines" },
  { id: "repeated-notes", label: "Repeated notes" },
  { id: "open-chords", label: "Open chords" },
  { id: "power-chords", label: "Power chords" },
  { id: "arpeggios", label: "Arpeggios" },
  { id: "high-register", label: "High-register leads" },
  { id: "mixed", label: "Bass plus chords or melody" },
  { id: "dense-mix", label: "Dense mixes with a melody" },
  { id: "full-chords", label: "Barre/full chords" },
];

const TYPE = Object.fromEntries(CLIP_TYPES.map((type) => [type.id, type]));

function note(string, fret, start, duration, velocity = 0.8) {
  const midi = OPEN[string] + fret;
  return { string, fret, midi, start, end: start + duration, velocity };
}

/** A run on one string: frets in order, fixed spacing. */
function run(string, frets, start, step, duration, velocity = 0.8) {
  return frets.map((fret, index) => note(string, fret, start + index * step, duration, velocity));
}

/** A strummed chord. `frets` is low E to high e; null means the string is muted. */
function strum(start, frets, { duration = 1.5, spread = 0.02, velocity = 0.8 } = {}) {
  return frets
    .map((fret, string) => (fret === null ? null : note(string, fret, start + string * spread, duration, velocity)))
    .filter(Boolean);
}

function clip(type, id, summary, notes, tail = 1.0) {
  if (!TYPE[type]) throw new Error(`unknown clip type ${type}`);
  return { type, id, summary, notes, duration: Math.max(...notes.map((n) => n.end)) + tail };
}

/** A dense mix with an explicit top-line melody and the rest marked accompaniment. */
function denseClip(id, summary, melody, accompaniment, tail = 1.3) {
  return {
    ...clip("dense-mix", id, summary, [...melody, ...accompaniment], tail),
    melody,
    accompaniment,
  };
}

// ------------------------------------------------------------------- clips

const singleLine = [
  clip("single-line", "low-riff", "E minor riff on the low strings", [
    note(LOW_E, 0, 0.4, 0.48),   // E2
    note(LOW_E, 3, 0.85, 0.48),  // G2
    note(A, 0, 1.3, 0.48),       // A2
    note(A, 2, 1.75, 0.48),      // B2
    note(D, 0, 2.2, 0.48),       // D3
    note(D, 2, 2.65, 0.48),      // E3
    note(G, 0, 3.1, 0.48),       // G3
    note(G, 2, 3.55, 0.48),      // A3
  ]),
  clip("single-line", "high-melody", "A minor melody up the high e string", [
    ...run(HIGH_E, [0, 3, 5, 7, 8, 10, 12], 0.4, 0.3, 0.5), // E4 to E5
    ...run(HIGH_E, [10, 8, 7, 5], 2.6, 0.3, 0.5),          // back down
  ]),
];

const fastLine = [
  clip("fast-line", "e-pentatonic", "E minor pentatonic up and down the high e string", [
    ...run(HIGH_E, [0, 3, 5, 7, 10, 12, 10, 7, 5, 3, 0], 0.4, 0.11, 0.35),
  ], 1.2),
  clip("fast-line", "a-minor-run", "Three-notes-per-string A minor run", [
    ...run(G, [7, 9, 10], 0.4, 0.09, 0.3),
    ...run(B, [8, 10, 12], 0.67, 0.09, 0.3),
    ...run(HIGH_E, [7, 8, 10, 12, 15, 17], 0.94, 0.09, 0.3),
    ...run(HIGH_E, [15, 12, 10, 8, 7], 1.48, 0.09, 0.3),
    ...run(B, [12, 10, 8], 1.93, 0.09, 0.3),
    ...run(G, [10, 9, 7], 2.2, 0.09, 0.3),
  ], 1.2),
];

const repeatedNotes = [
  clip("repeated-notes", "open-a", "Open A at 0.32 s intervals", [
    ...run(A, Array(12).fill(0), 0.4, 0.32, 0.2),
  ]),
  clip("repeated-notes", "b3", "B3 at 0.24 s intervals", [
    ...run(B, Array(12).fill(0), 0.4, 0.24, 0.16),
  ]),
];

const openChords = [
  clip("open-chords", "g-c-d-g", "G, C, D, G", [
    ...strum(0.4, [3, 2, 0, 0, 0, 3]),       // G
    ...strum(2.2, [null, 3, 2, 0, 1, 0]),    // C
    ...strum(4.0, [null, null, 0, 2, 3, 2]), // D
    ...strum(5.8, [3, 2, 0, 0, 0, 3]),       // G
  ], 1.5),
  clip("open-chords", "em-c-g-d-am", "Em, C, G, D, Am", [
    ...strum(0.4, [0, 2, 2, 0, 0, 0]),       // Em
    ...strum(2.3, [null, 3, 2, 0, 1, 0]),    // C
    ...strum(4.2, [3, 2, 0, 0, 0, 3]),       // G
    ...strum(6.1, [null, null, 0, 2, 3, 2]), // D
    ...strum(8.0, [null, 0, 2, 2, 1, 0]),    // Am
  ], 1.5),
];

const powerChords = [
  clip("power-chords", "e-a-d-g", "E5, A5, D5, G5", [
    ...strum(0.4, [0, 2, null, null, null, null], { duration: 0.9 }),       // E5
    ...strum(1.7, [null, 0, 2, null, null, null], { duration: 0.9 }),       // A5
    ...strum(3.0, [null, null, 0, 2, null, null], { duration: 0.9 }),       // D5
    ...strum(4.3, [null, null, null, 0, 3, null], { duration: 0.9 }),       // G5
  ], 1.2),
  clip("power-chords", "chromatic", "E5 shape up the low E string", [
    ...strum(0.4, [0, 2, null, null, null, null], { duration: 0.6 }),       // E5
    ...strum(1.2, [1, 3, null, null, null, null], { duration: 0.6 }),       // F5
    ...strum(2.0, [2, 4, null, null, null, null], { duration: 0.6 }),       // F#5
    ...strum(2.8, [3, 5, null, null, null, null], { duration: 0.6 }),       // G5
    ...strum(3.6, [4, 6, null, null, null, null], { duration: 0.6 }),       // G#5
    ...strum(4.4, [5, 7, null, null, null, null], { duration: 0.6 }),       // A5
  ], 1.2),
];

const arpeggios = [
  clip("arpeggios", "em", "E minor arpeggio, every note left ringing", [
    ...[[LOW_E, 0], [A, 2], [D, 2], [G, 0], [B, 0], [HIGH_E, 0], [HIGH_E, 3], [HIGH_E, 0]]
      .map(([string, fret], index) => note(string, fret, 0.4 + index * 0.18, 1.4)),
  ], 1.5),
  clip("arpeggios", "c-to-g", "C then G arpeggios", [
    ...[[A, 3], [D, 5], [G, 5], [B, 5], [HIGH_E, 3], [HIGH_E, 8]]
      .map(([string, fret], index) => note(string, fret, 0.4 + index * 0.16, 1.2)),
    ...[[LOW_E, 3], [D, 0], [G, 0], [B, 0], [B, 3], [HIGH_E, 3]]
      .map(([string, fret], index) => note(string, fret, 1.4 + index * 0.16, 1.2)),
  ], 1.5),
];

const highRegister = [
  clip("high-register", "e-string-12th", "E5 to A5 on the high e string", [
    ...run(HIGH_E, [12, 14, 15, 17, 15, 14, 12], 0.4, 0.3, 0.45),
  ]),
  clip("high-register", "b-and-e", "B and high e around the 12th fret", [
    ...run(B, [12, 14, 15, 17], 0.4, 0.22, 0.4),
    ...run(HIGH_E, [12, 14, 15, 17], 1.28, 0.22, 0.4),
  ]),
];

const mixed = [
  clip("mixed", "bass-and-chords", "Low roots under three-note stabs", [
    note(LOW_E, 0, 0.4, 0.9),
    ...strum(1.0, [null, null, null, 0, 0, 0], { duration: 0.5, spread: 0.015 }),
    note(A, 0, 1.6, 0.9),
    ...strum(2.2, [null, null, null, 2, 1, 0], { duration: 0.5, spread: 0.015 }),
    note(LOW_E, 3, 2.8, 0.9),
    ...strum(3.4, [null, null, null, 0, 0, 3], { duration: 0.5, spread: 0.015 }),
    note(LOW_E, 0, 4.0, 0.9),
  ], 1.2),
  clip("mixed", "bass-and-melody", "A walking bass with a top-line melody", [
    note(LOW_E, 0, 0.4, 1.0),   // E2
    note(B, 0, 0.9, 0.25),      // B3
    note(G, 0, 1.2, 0.25),      // G3
    note(A, 0, 1.6, 1.0),       // A2
    note(B, 1, 2.1, 0.25),      // C4
    note(B, 0, 2.4, 0.25),      // B3
    note(LOW_E, 3, 2.8, 1.0),   // G2
    note(B, 3, 3.3, 0.25),      // D4
    note(B, 0, 3.6, 0.25),      // B3
    note(D, 0, 4.0, 1.0),       // D3
    note(G, 2, 4.5, 0.25),      // A3
    note(G, 0, 4.8, 0.25),      // G3
  ], 1.2),
];

const denseMixes = [
  denseClip(
    "bass-chord-tune",
    "Open E-minor, A-minor, C and G shapes under a high melody",
    [
      note(HIGH_E, 0, 0.58, 0.30), // E4
      note(HIGH_E, 3, 0.93, 0.30), // G4
      note(HIGH_E, 5, 1.28, 0.30), // A4
      note(HIGH_E, 7, 1.63, 0.30), // B4
      note(HIGH_E, 5, 1.98, 0.30), // A4
      note(HIGH_E, 3, 2.33, 0.30), // G4
      note(HIGH_E, 0, 2.68, 0.30), // E4
      note(HIGH_E, 3, 3.03, 0.35), // G4
    ],
    [
      ...strum(0.40, [0, 2, 2, 0, 0, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(0.75, [null, 0, 2, 2, 1, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(1.10, [null, 3, 2, 0, 1, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(1.45, [3, 2, 0, 0, 0, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(1.80, [null, 0, 2, 2, 1, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(2.15, [null, 3, 2, 0, 1, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(2.50, [3, 2, 0, 0, 0, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
      ...strum(2.85, [0, 2, 2, 0, 0, null], { duration: 0.5, spread: 0.01, velocity: 0.65 }),
    ],
  ),
  denseClip(
    "pedal-chord-tune",
    "Pedal E chord shapes with a moving top line",
    [
      note(HIGH_E, 7, 0.60, 0.24), // B4
      note(HIGH_E, 8, 0.92, 0.24), // C5
      note(HIGH_E, 10, 1.24, 0.24), // D5
      note(HIGH_E, 8, 1.56, 0.24), // C5
      note(HIGH_E, 7, 1.88, 0.24), // B4
      note(HIGH_E, 5, 2.20, 0.24), // A4
      note(HIGH_E, 3, 2.52, 0.24), // G4
      note(HIGH_E, 0, 2.84, 0.3),  // E4
    ],
    [
      ...strum(0.40, [0, 2, 2, 1, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(0.72, [0, 2, 2, 0, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(1.04, [0, 2, 2, 1, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(1.36, [0, 2, 2, 0, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(1.68, [0, 2, 2, 1, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(2.00, [0, 2, 2, 0, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(2.32, [0, 2, 2, 1, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
      ...strum(2.64, [0, 2, 2, 0, 0, null], { duration: 0.45, spread: 0.01, velocity: 0.6 }),
    ],
  ),
  denseClip(
    "strummed-tune",
    "Open G-C-D shapes with a melody on the unwound e string",
    [
      note(HIGH_E, 0, 0.58, 0.28), // E4
      note(HIGH_E, 3, 0.93, 0.28), // G4
      note(HIGH_E, 5, 1.28, 0.28), // A4
      note(HIGH_E, 7, 1.63, 0.28), // B4
      note(HIGH_E, 5, 1.98, 0.28), // A4
      note(HIGH_E, 3, 2.33, 0.34), // G4
    ],
    [
      ...strum(0.40, [3, 2, 0, 0, 0, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
      ...strum(0.75, [null, 3, 2, 0, 1, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
      ...strum(1.10, [null, null, 0, 2, 3, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
      ...strum(1.45, [3, 2, 0, 0, 0, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
      ...strum(1.80, [null, 3, 2, 0, 1, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
      ...strum(2.15, [null, null, 0, 2, 3, null], { duration: 0.6, spread: 0.01, velocity: 0.6 }),
    ],
  ),
];

const fullChords = [
  clip("full-chords", "f-bm-g", "F, Bm and G barre chords", [
    ...strum(0.4, [1, 3, 3, 2, 1, 1], { duration: 1.8 }),    // F
    ...strum(2.7, [null, 2, 4, 4, 3, 2], { duration: 1.8 }), // Bm
    ...strum(5.0, [3, 5, 5, 4, 3, 3], { duration: 1.8 }),    // G
  ], 1.5),
  clip("full-chords", "g-c-d-barre", "G, C and D barre chords", [
    ...strum(0.4, [3, 5, 5, 4, 3, 3], { duration: 1.8 }),    // G
    ...strum(2.7, [null, 3, 5, 5, 5, 3], { duration: 1.8 }), // C
    ...strum(5.0, [null, 5, 7, 7, 7, 5], { duration: 1.8 }), // D
  ], 1.5),
];

export const CLIPS = [
  ...singleLine,
  ...fastLine,
  ...repeatedNotes,
  ...openChords,
  ...powerChords,
  ...arpeggios,
  ...highRegister,
  ...mixed,
  ...denseMixes,
  ...fullChords,
];

export { OPEN };
