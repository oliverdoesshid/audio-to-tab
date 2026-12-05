import Foundation

/// Guesses a chord symbol per bar from the transcribed pitches.
///
/// A template match over a duration-weighted pitch-class histogram — cheap,
/// deterministic, and enough to label a cover sheet.
enum ChordEstimator {
    private struct Template {
        var suffix: String
        var intervals: [Int]
    }

    private static let roots = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]

    private static let templates = [
        Template(suffix: "", intervals: [0, 4, 7]),
        Template(suffix: "m", intervals: [0, 3, 7]),
        Template(suffix: "7", intervals: [0, 4, 7, 10]),
        Template(suffix: "m7", intervals: [0, 3, 7, 10]),
        Template(suffix: "maj7", intervals: [0, 4, 7, 11])
    ]

    static func label(for notes: [ArrangedNote], from start: Double, to end: Double) -> String {
        var histogram = [Double](repeating: 0, count: 12)
        var bassPitchClass: Int?
        var bassMidi = Int.max

        for note in notes where note.end > start && note.start < end {
            let overlap = min(note.end, end) - max(note.start, start)
            guard overlap > 0 else { continue }
            histogram[NoteName.pitchClass(note.midi)] += overlap * (0.4 + note.velocity)
            if note.midi < bassMidi {
                bassMidi = note.midi
                bassPitchClass = NoteName.pitchClass(note.midi)
            }
        }

        let total = histogram.reduce(0, +)
        guard total > 0.05 else { return "" }

        var bestLabel = ""
        var bestScore = 0.0

        for root in 0..<12 {
            for template in templates {
                var inside = 0.0
                for interval in template.intervals {
                    inside += histogram[(root + interval) % 12]
                }
                // Reward explaining the notes played, punish the ones left over.
                var score = inside / total - 0.7 * (1 - inside / total)
                if bassPitchClass == root { score += 0.1 }

                if score > bestScore {
                    bestScore = score
                    bestLabel = roots[root] + template.suffix
                }
            }
        }

        return bestScore >= 0.45 ? bestLabel : ""
    }
}
