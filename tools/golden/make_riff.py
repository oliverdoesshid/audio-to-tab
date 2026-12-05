"""Generate a deterministic synthetic guitar riff for decoder parity testing.

Karplus-Strong plucked strings, standard library only, so it runs under any
Python without numpy. The note list is printed and also written next to the
WAV so the comparison script can report which expected pitches were missed.

    python tools/golden/make_riff.py
"""

import json
import math
import os
import random
import struct
import wave

SR = 22050
DURATION = 4.6

# (start seconds, midi, ring-out seconds)
EVENTS = [
    (0.00, 40, 0.55),   # E2 open low E
    (0.60, 45, 0.55),   # A2
    (1.20, 50, 0.55),   # D3
    (1.80, 55, 0.55),   # G3
    (2.40, 59, 0.90),   # B3  ) dyad, starts together
    (2.40, 64, 0.90),   # E4  )
    (3.40, 45, 1.00),   # A2 held to test sustain
]
PEAK = 0.75


def pluck(midi, seconds, seed):
    """One Karplus-Strong string."""
    frequency = 440.0 * 2.0 ** ((midi - 69) / 12.0)
    length = max(8, int(round(SR / frequency)))       # delay line length
    rng = random.Random(seed)
    line = [rng.uniform(-1.0, 1.0) for _ in range(length)]

    count = int(seconds * SR)
    out = [0.0] * count
    previous = 0.0
    index = 0
    decay = 0.9965
    for n in range(count):
        raw = line[index]
        filtered = 0.5 * (raw + previous) * decay
        previous = raw
        line[index] = filtered
        index = (index + 1) % length
        out[n] = raw
    return out


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    total = int(DURATION * SR)
    master = [0.0] * total

    for event_index, (start, midi, length) in enumerate(EVENTS):
        voice = pluck(midi, length, seed=1000 + event_index)
        offset = int(start * SR)
        # Short attack/release so the model sees a clean onset, not a click.
        for i, value in enumerate(voice):
            position = offset + i
            if position >= total:
                break
            attack = min(1.0, i / (0.004 * SR))
            release = min(1.0, (len(voice) - i) / (0.03 * SR))
            master[position] += value * attack * release * 0.5

    peak = max(abs(v) for v in master) or 1.0
    scale = PEAK / peak
    frames = bytearray()
    for value in master:
        frames += struct.pack("<h", int(max(-1.0, min(1.0, value * scale)) * 32767))

    wav_path = os.path.join(here, "riff.wav")
    with wave.open(wav_path, "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(SR)
        handle.writeframes(bytes(frames))

    expected = {
        "sampleRate": SR,
        "duration": DURATION,
        "notes": [{"start": s, "midi": m, "length": d} for s, m, d in EVENTS],
    }
    with open(os.path.join(here, "riff.expected.json"), "w") as handle:
        json.dump(expected, handle, indent=2)

    print(f"wrote {wav_path} ({DURATION}s, {len(EVENTS)} events)")
    for start, midi, length in EVENTS:
        print(f"  {start:5.2f}s  midi {midi:3d}  {length:.2f}s")


if __name__ == "__main__":
    main()
