"""Boundary cases for the decoder, answered by the reference implementation.

The riff fixture exercises normal notes. These cases build tiny activation
matrices by hand and let basic_pitch's own decoder say what the right answer is,
so every branch our port could get wrong is checked against the real algorithm
rather than against my reading of it.

    python tools/golden/edge_cases.py
"""

import json
import os

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
FRAMES = 40
BINS = 88

MIN_FREQ = 82.41     # MIDI 40, bin 19 — the app's low bound
MAX_FREQ = 1396.91   # MIDI 89, bin 68 — the app's high bound


def matrices():
    return np.zeros((FRAMES, BINS)), np.zeros((FRAMES, BINS))


def build():
    cases = []

    # 1. Onset on the very first frame. argrelmax excludes edges, so this has to
    #    arrive through the melodia pass instead.
    frames, onsets = matrices()
    frames[0:20, 30] = 0.9
    onsets[0, 30] = 0.9
    cases.append(("onset on frame 0", frames, onsets))

    # 2. Onset on the final frame: explicitly skipped by both implementations.
    frames, onsets = matrices()
    frames[20:FRAMES, 30] = 0.9
    onsets[FRAMES - 1, 30] = 0.9
    cases.append(("onset on the last frame", frames, onsets))

    # 3. A note 12 frames long clears min_note_len = 11.
    frames, onsets = matrices()
    frames[5:17, 30] = 0.9
    onsets[5, 30] = 0.9
    cases.append(("12-frame note is kept", frames, onsets))

    # 4. Exactly 11 frames does not: the reference compares with <=.
    frames, onsets = matrices()
    frames[5:16, 30] = 0.9
    onsets[5, 30] = 0.9
    cases.append(("11-frame note is dropped", frames, onsets))

    # 5. Onset exactly on the 0.5 threshold: the test is >=.
    frames, onsets = matrices()
    frames[5:25, 34] = 0.6
    onsets[5, 34] = 0.5
    cases.append(("onset exactly at threshold", frames, onsets))

    # 6. Eleven quiet frames leave the walk running: the tail of the note must
    #    still be recovered by the melodia pass, not swallowed.
    frames, onsets = matrices()
    frames[5:FRAMES, 30] = 0.9
    frames[15:26, 30] = 0.0
    onsets[5, 30] = 0.9
    cases.append(("eleven quiet frames leave the tail recoverable", frames, onsets))

    # 7. Twelve quiet frames end the walk at the same frame as eleven do, because
    #    the loop stops at energy_tol — the tail is again recovered separately.
    frames, onsets = matrices()
    frames[5:FRAMES, 30] = 0.9
    frames[15:27, 30] = 0.0
    onsets[5, 30] = 0.9
    cases.append(("twelve quiet frames end the walk", frames, onsets))

    # 8. Two peaks in one frame, adjacent bins: order and suppression matter.
    frames, onsets = matrices()
    frames[5:22, 40] = 0.9
    frames[5:22, 41] = 0.8
    onsets[5, 40] = 0.9
    onsets[5, 41] = 0.8
    cases.append(("adjacent bins in one frame", frames, onsets))

    # 9. Melodia-only note long enough to keep, running into the final frame.
    frames, onsets = matrices()
    frames[25:FRAMES, 25] = 0.8
    cases.append(("melodia note ends on the last frame", frames, onsets))

    # 10. The lowest kept bin, and one just below it that must be masked away.
    frames, onsets = matrices()
    frames[5:25, 19] = 0.9
    frames[5:25, 18] = 0.9
    onsets[5, 19] = 0.9
    onsets[5, 18] = 0.9
    cases.append(("only the in-range bin survives", frames, onsets))

    # 11. A sustained note with no onset, shorter than min_note_len.
    frames, onsets = matrices()
    frames[10:18, 50] = 0.9
    cases.append(("short melodia blip is dropped", frames, onsets))

    # 12. Two separate notes in the same bin.
    frames, onsets = matrices()
    frames[2:14, 45] = 0.9
    frames[25:37, 45] = 0.9
    onsets[2, 45] = 0.9
    onsets[25, 45] = 0.9
    cases.append(("two notes in one bin", frames, onsets))

    return cases


def main():
    from basic_pitch.note_creation import output_to_notes_polyphonic

    out = []
    for name, frames, onsets in build():
        notes = output_to_notes_polyphonic(
            frames.copy(),
            onsets.copy(),
            onset_thresh=0.5,
            frame_thresh=0.3,
            min_note_len=11,
            infer_onsets=True,
            max_freq=MAX_FREQ,
            min_freq=MIN_FREQ,
            melodia_trick=True,
            energy_tol=11,
        )
        out.append({
            "name": name,
            "frames": [round(float(v), 6) for v in frames.reshape(-1)],
            "onsets": [round(float(v), 6) for v in onsets.reshape(-1)],
            "notes": [
                {"startFrame": int(s), "endFrame": int(e), "midi": int(m), "amplitude": round(float(a), 6)}
                for s, e, m, a in notes
            ],
        })
        print(f"{name}: {len(notes)} note(s)")

    with open(os.path.join(HERE, "edge-cases.json"), "w") as handle:
        json.dump({"frames": FRAMES, "bins": BINS, "cases": out}, handle)


if __name__ == "__main__":
    main()
