import Foundation

struct RenderedAudio: Sendable {
    var samples: [Float]
    var sampleRate: Double
    var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
}

/// Renders the tab to audio with Karplus-Strong plucked strings, so the "cover"
/// can be heard without shipping samples or a sampler.
///
/// Two details matter for it to sound in tune:
///  - the two-point average in the feedback path adds half a sample of delay,
///    so the delay line is tuned to `period − 0.5`;
///  - the remaining fraction of a sample is handled by a first-order allpass,
///    which has an exact phase delay (linear interpolation does not: it detunes
///    the upper frets by tens of cents).
enum TabAudioRenderer {
    static let sampleRate: Double = 44_100
    static let maximumDuration: Double = 320

    private static let voiceCount = 12
    private static let delayCapacity = 2_048
    private static let longestRing = 8.0

    private struct Voice {
        var active = false
        var base = 0
        var length = 0
        var writePosition = 0
        var allpassCoefficient: Float = 0
        var allpassInput: Float = 0
        var allpassOutput: Float = 0
        var previous: Float = 0
        var gain: Float = 0
        var decay: Float = 0.9965
        var endsAt = 0
        var startedAt = 0
    }

    static func render(notes: [ArrangedNote], duration: Double) -> RenderedAudio {
        let totalFrames = max(1, Int(min(duration, maximumDuration) * sampleRate))
        guard !notes.isEmpty else {
            return RenderedAudio(samples: [Float](repeating: 0, count: totalFrames), sampleRate: sampleRate)
        }

        var output = [Float](repeating: 0, count: totalFrames)
        let delays = UnsafeMutablePointer<Float>.allocate(capacity: voiceCount * delayCapacity)
        delays.initialize(repeating: 0, count: voiceCount * delayCapacity)
        defer {
            delays.deinitialize(count: voiceCount * delayCapacity)
            delays.deallocate()
        }

        var voices = [Voice](repeating: Voice(), count: voiceCount)
        for index in 0..<voiceCount {
            voices[index].base = index * delayCapacity
        }

        let ordered = notes.sorted { $0.start < $1.start }
        let onsets = ordered.map { max(0, Int($0.start * sampleRate)) }
        let offsets = ordered.map { max(0, Int($0.end * sampleRate)) }
        var nextNote = 0
        var seed: UInt32 = 0x9E37_79B9

        for frame in 0..<totalFrames {
            while nextNote < ordered.count, onsets[nextNote] <= frame {
                let note = ordered[nextNote]
                let slot = freeVoice(in: voices)
                seed = seed &* 1_664_525 &+ 1_013_904_223
                start(
                    &voices[slot],
                    delays: delays,
                    midi: note.midi,
                    velocity: Float(note.velocity),
                    startsAt: frame,
                    endsAt: max(frame + 64, min(totalFrames, offsets[nextNote])),
                    seed: seed
                )
                nextNote += 1
            }

            var mix: Float = 0
            for index in 0..<voiceCount where voices[index].active {
                mix += advance(&voices[index], delays: delays, frame: frame)
            }

            // Plucked strings stack up quickly. This rational soft clip keeps a
            // few overlapping notes from clipping without a libm call per sample.
            output[frame] = mix / (1 + abs(mix)) * 0.9
        }

        return RenderedAudio(samples: output, sampleRate: sampleRate)
    }

    private static func freeVoice(in voices: [Voice]) -> Int {
        if let free = voices.firstIndex(where: { !$0.active }) { return free }
        var quietest = 0
        var lowest = Float.greatestFiniteMagnitude
        for (index, voice) in voices.enumerated() where voice.gain < lowest {
            lowest = voice.gain
            quietest = index
        }
        return quietest
    }

    private static func start(
        _ voice: inout Voice,
        delays: UnsafeMutablePointer<Float>,
        midi: Int,
        velocity: Float,
        startsAt: Int,
        endsAt: Int,
        seed: UInt32
    ) {
        let frequency = 440.0 * pow(2.0, Double(midi - 69) / 12.0)
        let target = max(3.0, sampleRate / frequency - 0.5)
        let whole = max(4, Int(target))
        let clamped = min(whole, delayCapacity - 2)
        let fraction = max(0, min(0.999, target - Double(clamped)))

        voice.length = clamped
        voice.allpassCoefficient = Float((1 - fraction) / (1 + fraction))
        voice.allpassInput = 0
        voice.allpassOutput = 0
        voice.writePosition = 0
        voice.previous = 0
        voice.gain = max(0.06, min(1, velocity)) * 0.17
        voice.endsAt = endsAt
        voice.startedAt = startsAt
        voice.active = true

        // Excite the string with a short burst of noise.
        var state = seed | 1
        // `advance` only ever reads back the `clamped` positions written here, so the
        // stale tail of a recycled voice is never heard.
        for index in 0..<clamped {
            state = state &* 1_664_525 &+ 1_013_904_223
            delays[voice.base + index] = Float(Int32(bitPattern: state)) / Float(Int32.max)
        }
    }

    private static func advance(_ voice: inout Voice, delays: UnsafeMutablePointer<Float>, frame: Int) -> Float {
        let base = voice.base
        let length = voice.length
        guard length > 4 else {
            voice.active = false
            return 0
        }

        let raw = delays[base + voice.writePosition]
        let allpassed = voice.allpassCoefficient * (raw - voice.allpassOutput) + voice.allpassInput
        voice.allpassInput = raw
        voice.allpassOutput = allpassed

        let filtered = (allpassed + voice.previous) * 0.5 * voice.decay
        voice.previous = allpassed
        delays[base + voice.writePosition] = filtered

        voice.writePosition += 1
        if voice.writePosition >= length { voice.writePosition = 0 }

        if frame > voice.endsAt {
            voice.gain *= 0.9992
            if voice.gain < 0.0008 { voice.active = false }
        }
        if frame - voice.startedAt > Int(longestRing * sampleRate) {
            voice.active = false
        }

        return allpassed * voice.gain
    }
}
