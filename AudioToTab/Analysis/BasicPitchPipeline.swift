import Foundation

/// Port of Basic Pitch's inference and note-decoding pipeline.
///
/// The model consumes ~2 s windows with a 30-frame overlap and emits frame-level
/// note and onset activations at 86 frames per second. This type stitches the
/// windows back together and decodes the activations into note events, following
/// `basic_pitch/inference.py` and `basic_pitch/note_creation.py`.
enum BasicPitchPipeline {
    // Model geometry: 2 s of 22.05 kHz audio, 172 frames per window.
    private static let sampleRate: Double = 22_050
    private static let fftHop = 256
    private static let audioNSamples = 43_844                     // 2 s × 22050 − 256
    private static let framesPerWindow = 172                      // 86 fps × 2 s
    private static let overlappingFrames = 30
    private static let keptFramesPerWindow = framesPerWindow - overlappingFrames
    /// Samples each window advances: 142 frames of 256 samples each.
    private static let windowHop = audioNSamples - overlappingFrames * fftHop   // 36164
    /// The frame rate Basic Pitch declares (ANNOTATIONS_FPS). It is slightly below
    /// the 142-per-36164-samples the windows actually produce (86.13 fps), and the
    /// reference trims to this rate, so long files keep a little less than they could.
    private static let annotationsFPS = 86
    private static let noteBins = 88
    private static let midiOffset = 21                            // model key 0 = A0 = MIDI 21

    /// Drift correction used by Basic Pitch when mapping frames to seconds.
    private static let windowOffset = (Double(fftHop) / sampleRate)
        * (Double(framesPerWindow) - Double(audioNSamples) / Double(fftHop))
        + 0.0018

    // Decoding thresholds, straight from Basic Pitch's defaults.
    private static let onsetThreshold: Float = 0.5
    private static let frameThreshold: Float = 0.3
    private static let minimumNoteLengthFrames = 11               // ~128 ms at 86 fps
    private static let energyTolerance = 11
    private static let lowestMIDI = 40                            // low E on a guitar
    private static let highestMIDI = 88                           // high E, 24th fret

    static let engineInfo = TranscriptionEngineInfo(
        name: "Basic Pitch · Neural Engine",
        detail: "Spotify's NMP model, running fully on this device"
    )

    static func transcribe(_ audio: MonoAudio) throws -> TranscriptionResult {
        let model = try BasicPitchModel.load()

        var padded = [Float](repeating: 0, count: overlappingFrames * fftHop / 2)
        padded.append(contentsOf: audio.samples)

        // Each window reads `audioNSamples` from its start, so the last one overhangs
        // the audio. Pad once here instead of patching every window inside the loop.
        let windowCount = (padded.count + windowHop - 1) / windowHop
        let required = (windowCount - 1) * windowHop + audioNSamples
        if padded.count < required {
            padded.append(contentsOf: [Float](repeating: 0, count: required - padded.count))
        }

        let firstKeptFrame = overlappingFrames / 2                          // 15
        let sliceLength = keptFramesPerWindow * noteBins
        let lower = firstKeptFrame * noteBins
        let upper = lower + sliceLength

        var noteRows: [Float] = []
        var onsetRows: [Float] = []
        noteRows.reserveCapacity(windowCount * sliceLength)
        onsetRows.reserveCapacity(windowCount * sliceLength)

        for windowIndex in 0..<windowCount {
            // Cancel stops the run at the next window boundary rather than
            // decoding a file nobody is waiting for.
            try Task.checkCancellation()
            let start = windowIndex * windowHop
            let window = Array(padded[start..<(start + audioNSamples)])

            let output = try model.predict(window: window)
            guard output.note.count >= upper, output.onset.count >= upper else {
                throw TranscriptionError.unexpectedModelSignature(
                    "It returned \(output.note.count) note values for a \(framesPerWindow)-frame window."
                )
            }
            noteRows.append(contentsOf: output.note[lower..<upper])
            onsetRows.append(contentsOf: output.onset[lower..<upper])
        }

        // Trim the zero-padded tail exactly as the reference does: basic_pitch keeps
        // floor(samples × 86 / 22050) frames, not the 142-per-window rate. Getting this
        // wrong stretches the tail — 0.7% of the file, i.e. two seconds on a five-minute
        // recording — and the last notes end past where they should.
        let referenceFrames = Int(
            (Double(audio.samples.count) * Double(annotationsFPS) / sampleRate).rounded(.down)
        )
        let frameCount = min(windowCount * keptFramesPerWindow, referenceFrames, noteRows.count / noteBins)
        guard frameCount > 2 else { throw TranscriptionError.emptyResult }

        let usableFloats = frameCount * noteBins
        if noteRows.count > usableFloats { noteRows.removeLast(noteRows.count - usableFloats) }
        if onsetRows.count > usableFloats { onsetRows.removeLast(onsetRows.count - usableFloats) }

        let decoded = decodeNotes(frames: noteRows, onsets: onsetRows, frameCount: frameCount)
        guard !decoded.isEmpty else { throw TranscriptionError.emptyResult }

        let sorted = decoded.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.midi > rhs.midi : lhs.start < rhs.start
        }
        var notes: [NoteEvent] = []
        notes.reserveCapacity(sorted.count)
        for (index, note) in sorted.enumerated() {
            notes.append(NoteEvent(
                id: index,
                start: note.start,
                end: note.end,
                midi: note.midi,
                velocity: note.velocity
            ))
        }

        return TranscriptionResult(notes: notes, duration: audio.duration, engine: engineInfo)
    }

    // MARK: - Decoding

    /// Frame index → seconds, including Basic Pitch's window-drift correction.
    private static func time(forFrame frame: Int) -> Double {
        let original = Double(frame) * Double(fftHop) / sampleRate
        let windowNumber = (Double(frame) / Double(framesPerWindow)).rounded(.down)
        return original - windowOffset * windowNumber
    }

    private struct RawNote {
        var startFrame: Int
        var endFrame: Int
        var midi: Int
        var velocity: Double

        var start: Double { BasicPitchPipeline.time(forFrame: startFrame) }
        var end: Double { BasicPitchPipeline.time(forFrame: endFrame) }
    }

    private static func decodeNotes(
        frames sourceFrames: [Float],
        onsets sourceOnsets: [Float],
        frameCount: Int
    ) -> [RawNote] {
        let bins = noteBins
        guard frameCount > 1 else { return [] }

        var onsets = sourceOnsets
        var frames = sourceFrames

        // 1. Restrict to the playable range instead of Basic Pitch's Hz-based bounds.
        let firstBin = max(0, lowestMIDI - midiOffset)
        let lastBin = min(bins, highestMIDI - midiOffset + 1)
        for frame in 0..<frameCount {
            let base = frame * bins
            for bin in 0..<firstBin {
                onsets[base + bin] = 0
                frames[base + bin] = 0
            }
            for bin in lastBin..<bins {
                onsets[base + bin] = 0
                frames[base + bin] = 0
            }
        }

        // 2. Add onsets inferred from sharp rises in frame activity.
        let maxOnset = onsets.max() ?? 0
        var differences = [Float](repeating: 0, count: frameCount * bins)
        var maxDifference: Float = 0
        for frame in 0..<frameCount {
            for bin in 0..<bins {
                let current = frames[frame * bins + bin]
                var smallest = Float.greatestFiniteMagnitude
                for step in 1...2 {
                    let previous = frame - step >= 0 ? frames[(frame - step) * bins + bin] : 0
                    smallest = min(smallest, current - previous)
                }
                if frame < 2 || smallest < 0 { smallest = 0 }
                differences[frame * bins + bin] = smallest
                if smallest > maxDifference { maxDifference = smallest }
            }
        }
        if maxDifference > 0 {
            let scale = maxOnset / maxDifference
            for index in 0..<differences.count {
                differences[index] *= scale
                if differences[index] > onsets[index] { onsets[index] = differences[index] }
            }
        }

        // 3. Keep local maxima of the onset matrix that clear the threshold.
        var peaks: [(frame: Int, bin: Int)] = []
        for frame in 1..<(frameCount - 1) {
            for bin in 0..<bins {
                let value = onsets[frame * bins + bin]
                guard value >= onsetThreshold else { continue }
                if value > onsets[(frame - 1) * bins + bin], value > onsets[(frame + 1) * bins + bin] {
                    peaks.append((frame, bin))
                }
            }
        }
        peaks.sort { $0.frame == $1.frame ? $0.bin > $1.bin : $0.frame > $1.frame }

        // 4. Walk backwards through the onsets, growing each note until its energy drops.
        var remaining = frames
        var notes: [RawNote] = []
        notes.reserveCapacity(peaks.count)

        for peak in peaks {
            guard peak.frame < frameCount - 1 else { continue }
            let bin = peak.bin
            var frame = peak.frame + 1
            var quiet = 0
            while frame < frameCount - 1, quiet < energyTolerance {
                quiet = remaining[frame * bins + bin] < frameThreshold ? quiet + 1 : 0
                frame += 1
            }
            frame -= quiet
            guard frame - peak.frame > minimumNoteLengthFrames else { continue }

            for index in peak.frame..<frame {
                remaining[index * bins + bin] = 0
                if bin < bins - 1 { remaining[index * bins + bin + 1] = 0 }
                if bin > 0 { remaining[index * bins + bin - 1] = 0 }
            }
            notes.append(RawNote(
                startFrame: peak.frame,
                endFrame: frame,
                midi: bin + midiOffset,
                velocity: Double(mean(frames, from: peak.frame, to: frame, bin: bin))
            ))
        }

        // 5. "Melodia" pass: pick up sustained notes the onset detector missed.
        while let loudest = remaining.indices.max(by: { remaining[$0] < remaining[$1] }) {
            guard remaining[loudest] > frameThreshold else { break }
            remaining[loudest] = 0
            let bin = loudest % bins
            let middle = loudest / bins

            var forward = middle + 1
            var quiet = 0
            while forward < frameCount - 1, quiet < energyTolerance {
                let offset = forward * bins + bin
                quiet = remaining[offset] < frameThreshold ? quiet + 1 : 0
                remaining[offset] = 0
                if bin < bins - 1 { remaining[offset + 1] = 0 }
                if bin > 0 { remaining[offset - 1] = 0 }
                forward += 1
            }
            let endFrame = forward - 1 - quiet

            var backward = middle - 1
            quiet = 0
            while backward > 0, quiet < energyTolerance {
                let offset = backward * bins + bin
                quiet = remaining[offset] < frameThreshold ? quiet + 1 : 0
                remaining[offset] = 0
                if bin < bins - 1 { remaining[offset + 1] = 0 }
                if bin > 0 { remaining[offset - 1] = 0 }
                backward -= 1
            }
            let startFrame = backward + 1 + quiet

            guard startFrame >= 0, endFrame < frameCount, startFrame < endFrame else { continue }
            guard endFrame - startFrame > minimumNoteLengthFrames else { continue }

            notes.append(RawNote(
                startFrame: startFrame,
                endFrame: endFrame,
                midi: bin + midiOffset,
                velocity: Double(mean(frames, from: startFrame, to: endFrame, bin: bin))
            ))
        }

        return notes
    }

    private static func mean(_ frames: [Float], from start: Int, to end: Int, bin: Int) -> Float {
        guard end > start else { return 0 }
        var sum: Float = 0
        for frame in start..<end {
            sum += frames[frame * noteBins + bin]
        }
        return sum / Float(end - start)
    }
}
