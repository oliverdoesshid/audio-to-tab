import Foundation

/// Pure harmonic reference-tone generation, kept separate from AVAudioEngine so
/// the sample shape can be exercised in CI without a speaker or microphone.
enum ReferenceTone {
    static let duration: TimeInterval = 2.0
    static let sampleRate: Double = 44_100

    /// A two-second tone with a short fade at each end. The fundamental is
    /// strongest, but the upper partials let a phone speaker reproduce the
    /// pitch of the low strings, whose fundamentals it cannot play usefully.
    static func samples(
        for frequency: Double,
        sampleRate rate: Double = ReferenceTone.sampleRate,
        duration length: TimeInterval = ReferenceTone.duration
    ) -> [Float] {
        guard frequency.isFinite, frequency > 0,
              rate.isFinite, rate > 0,
              length.isFinite, length > 0 else {
            return []
        }

        let frameCount = Int(length * rate)
        guard frameCount > 0 else { return [] }

        let harmonics: [(multiple: Double, weight: Double)] = [
            (1, 0.55),
            (2, 0.30),
            (3, 0.12),
            (4, 0.03)
        ]
        let fadeDuration = 0.02
        let nyquist = rate / 2
        var samples = [Float](repeating: 0, count: frameCount)

        for frame in 0..<frameCount {
            let time = Double(frame) / rate
            var sample = 0.0
            for harmonic in harmonics {
                let harmonicFrequency = frequency * harmonic.multiple
                guard harmonicFrequency < nyquist else { continue }
                sample += sin(2 * .pi * harmonicFrequency * time) * harmonic.weight
            }

            // A short fade at both ends prevents a click without softening the
            // steady middle that the player uses as a reference.
            let fadeIn = min(1, time / fadeDuration)
            let fadeOut = min(1, (length - time) / fadeDuration)
            samples[frame] = Float(sample * 0.22 * max(0, min(fadeIn, fadeOut)))
        }
        return samples
    }
}
