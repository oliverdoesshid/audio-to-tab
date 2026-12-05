"""Capture basic-pitch's own output as a golden fixture.

Runs the reference implementation end to end on riff.wav and writes:
  riff.activations.bin  float32, the note matrix then the onset matrix,
                        frameCount x 88 each, exactly as the model emitted it
  riff.reference.json   parameters, frame count and basic-pitch's note list

    python tools/golden/run_reference.py
"""

import json
import os

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
WAV = os.path.join(HERE, "riff.wav")

# Mirrors the app's settings: 0.5 / 0.3 thresholds, 11-frame minimum
# (127.70 ms at 86 fps), the melodia pass on.
ONSET_THRESHOLD = 0.5
FRAME_THRESHOLD = 0.3
MINIMUM_NOTE_LENGTH_MS = 127.70

# The app restricts bins to MIDI 40..88 (bins 19..67). basic_pitch expresses the
# same cut in Hz, so these frequencies land on the identical bin indices:
# midi 40 = 82.41 Hz keeps bin 19 upward, midi 89 = 1396.91 Hz zeroes bin 68 up.
MIN_FREQ = 82.41
MAX_FREQ = 1396.91


def note_fields(event):
    """Note events are tuples before 0.3 and dataclasses after; accept both."""
    if hasattr(event, "start_time_s"):
        return event.start_time_s, event.end_time_s, event.pitch_midi, getattr(event, "amplitude", 0.0)
    start, end, midi, amplitude = event[0], event[1], event[2], event[3]
    return start, end, midi, amplitude


def main():
    import librosa

    from basic_pitch import ICASSP_2022_MODEL_PATH
    from basic_pitch.inference import predict

    model_output, _midi, note_events = predict(
        WAV,
        ICASSP_2022_MODEL_PATH,
        onset_threshold=ONSET_THRESHOLD,
        frame_threshold=FRAME_THRESHOLD,
        minimum_note_length=MINIMUM_NOTE_LENGTH_MS,
        minimum_frequency=MIN_FREQ,
        maximum_frequency=MAX_FREQ,
        multiple_pitch_bends=False,
        melodia_trick=True,
        midi_tempo=120,
    )

    note = np.asarray(model_output["note"], dtype=np.float32)
    onset = np.asarray(model_output["onset"], dtype=np.float32)
    if note.ndim != 2 or note.shape[1] != 88:
        raise SystemExit(f"unexpected note matrix shape {note.shape}")

    frame_count = int(note.shape[0])
    with open(os.path.join(HERE, "riff.activations.bin"), "wb") as handle:
        handle.write(note.tobytes(order="C"))
        handle.write(onset.tobytes(order="C"))

    notes = []
    for event in note_events:
        start, end, midi, amplitude = note_fields(event)
        notes.append({
            "start": float(start),
            "end": float(end),
            "midi": int(round(float(midi))),
            "amplitude": float(amplitude),
        })

    audio_samples = int(librosa.load(WAV, sr=22050, mono=True)[0].shape[0])

    reference = {
        "sampleRate": 22050,
        "audioSamples": audio_samples,
        "fftHop": 256,
        "bins": 88,
        "frameCount": frame_count,
        "onsetThreshold": ONSET_THRESHOLD,
        "frameThreshold": FRAME_THRESHOLD,
        "minimumNoteLengthMs": MINIMUM_NOTE_LENGTH_MS,
        "minimumFrequency": MIN_FREQ,
        "maximumFrequency": MAX_FREQ,
        "noteEvents": notes,
    }
    with open(os.path.join(HERE, "riff.reference.json"), "w") as handle:
        json.dump(reference, handle, indent=2)

    print(f"frames: {frame_count}")
    print(f"basic-pitch notes: {len(notes)}")
    for item in notes:
        print(f"  {item['start']:7.3f} - {item['end']:7.3f}  midi {item['midi']:3d}")


if __name__ == "__main__":
    main()
