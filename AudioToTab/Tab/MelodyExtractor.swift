import Foundation

/// How much of the transcription a tab should show.
enum TabVoice: String, CaseIterable, Identifiable, Sendable {
    /// The whole transcription, after arrangement.
    case fullMix
    /// One line picked out of the mix: the strongest top voice per attack.
    case melody

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fullMix: return "Full mix"
        case .melody: return "Melody"
        }
    }

    var detail: String {
        switch self {
        case .fullMix: return "The whole transcription, as arranged."
        case .melody: return "Strongest top line per onset; accompaniment dropped."
        }
    }
}

/// Reduces a polyphonic transcription to a single melodic line.
///
/// Dense mixes give the decoder several notes at the same instant: bass, chord
/// and melody. The extractor groups those attacks, chooses one note per group,
/// and follows a path that balances model strength with a preference for the top
/// voice and stepwise motion. Notes the neck cannot reach are never candidates,
/// so an unplayable harmonic cannot hide a playable line underneath it.
///
/// The chosen notes are cut at the next onset. That keeps the old accompaniment
/// from ringing through the melody, and makes the result monophonic without
/// inventing notes or moving their starts; selected notes are shortened at the
/// next onset.
enum MelodyExtractor {
    /// Two decoder frames. This is deliberately tighter than the tab's layout
    /// window (60 ms): a 30 ms melodic run is still a run, not a chord, and must
    /// not be collapsed before the arranger sees it.
    static let onsetGap = 0.025

    static func melody(from notes: [NoteEvent], on fretboard: Fretboard) -> [NoteEvent] {
        let candidates = notes.filter { fretboard.isPlayable($0.midi) }
        guard candidates.count > 1 else { return candidates }

        let ordered = candidates.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.midi > rhs.midi : lhs.start < rhs.start
        }

        // Group consecutive attacks. Chaining by the gap, rather than measuring
        // from the group's first note, keeps a rolled chord together even when
        // its outer notes are more than the tolerance apart.
        var groups: [[NoteEvent]] = []
        for note in ordered {
            if let last = groups.last, let previous = last.last,
               note.start - previous.start <= onsetGap {
                groups[groups.count - 1].append(note)
            } else {
                groups.append([note])
            }
        }

        let scores = groups.map { group in group.map { salience($0) } }
        var accumulated = scores[0]
        var back = [[Int]](repeating: [], count: groups.count)
        back[0] = Array(repeating: 0, count: groups[0].count)

        if groups.count > 1 {
            for index in 1..<groups.count {
                let previousGroup = groups[index - 1]
                let currentGroup = groups[index]
                var next = [Double](repeating: -Double.greatestFiniteMagnitude,
                                    count: currentGroup.count)
                var pointers = [Int](repeating: 0, count: currentGroup.count)

                for current in currentGroup.indices {
                    for previous in previousGroup.indices {
                        let step = abs(currentGroup[current].midi - previousGroup[previous].midi)
                        // Stepwise motion is a little cheaper than a leap. A leap
                        // is allowed, just not preferred when the strength and
                        // register are otherwise close.
                        let transition = 0.015 * Double(min(step, 12)) + (step > 12 ? 0.1 : 0)
                        let value = accumulated[previous] + scores[index][current] - transition
                        if value > next[current] {
                            next[current] = value
                            pointers[current] = previous
                        }
                    }
                }

                accumulated = next
                back[index] = pointers
            }
        }

        var chosen = 0
        for index in accumulated.indices where accumulated[index] > accumulated[chosen] {
            chosen = index
        }

        var picks = [Int](repeating: 0, count: groups.count)
        picks[groups.count - 1] = chosen
        if groups.count > 1 {
            for index in stride(from: groups.count - 1, through: 1, by: -1) {
                chosen = back[index][chosen]
                picks[index - 1] = chosen
            }
        }

        var line: [NoteEvent] = []
        line.reserveCapacity(groups.count)
        for index in groups.indices {
            var note = groups[index][picks[index]]
            if index + 1 < groups.count, let nextOnset = groups[index + 1].first?.start {
                note.end = min(note.end, max(note.start + 0.01, nextOnset))
            }
            if note.end > note.start {
                line.append(note)
            }
        }
        return line
    }

    /// Model activation, with a bias towards the upper register and a small
    /// reward for notes that last long enough to read as a line rather than a
    /// click.
    private static func salience(_ note: NoteEvent) -> Double {
        let velocity = min(1, max(0, note.velocity))
        let register = min(1, max(0, Double(note.midi - 40) / 48))
        let sustain = min(1.2, max(0, note.end - note.start)) / 1.2
        return 0.8 * velocity + 0.9 * register + 0.1 * sustain
    }
}
