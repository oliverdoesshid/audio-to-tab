import Foundation

// Tuning knobs for the arranger. The chord window is an instance setting so the
// melody voice can tighten it; the rest are fixed.
private let maximumChordNotes = 6      // more than a hand can hold
private let preferredSpan = 4          // widest fret stretch inside one chord
private let optionLimit = 96           // candidate voicings kept per onset

/// Turns transcribed pitches into a playable tab.
///
/// Each onset group becomes a set of candidate (string, fret) placements; a
/// Viterbi pass then picks the path through those candidates that keeps the hand
/// near one position, avoids string jumps and open-string reaches.
struct TabArranger {
    /// Default chord window, shared with the renderer. Melody mode passes a
    /// tighter tolerance so a fast line is not re-grouped into chords after the
    /// extractor has picked it.
    static let defaultOnsetTolerance = TabRenderer.onsetMergeTolerance

    var fretboard: Fretboard
    var onsetTolerance: Double

    init(fretboard: Fretboard, onsetTolerance: Double = TabArranger.defaultOnsetTolerance) {
        self.fretboard = fretboard
        self.onsetTolerance = onsetTolerance
    }

    private struct Group {
        var start: Double
        var end: Double
        var notes: [NoteEvent]
    }

    private struct Option {
        var positions: [Placement]
        var meanFret: Double
        var strings: Set<Int>
        var cost: Double
    }

    /// One onset group that has at least one legal voicing. Pairing them up front
    /// keeps the two covered by the same index through the path search.
    private struct Candidate {
        var chord: Group
        var options: [Option]
    }

    func arrange(_ notes: [NoteEvent]) -> [ArrangedNote] {
        let playable = notes.filter { fretboard.isPlayable($0.midi) }
        guard !playable.isEmpty else { return [] }

        // Groups with no legal placement are dropped so the path stays continuous.
        let candidatesByChord = group(playable).compactMap { chord -> Candidate? in
            let options = candidates(for: chord)
            return options.isEmpty ? nil : Candidate(chord: chord, options: options)
        }
        guard !candidatesByChord.isEmpty else { return [] }

        let path = bestPath(candidatesByChord)

        var arranged: [ArrangedNote] = []
        arranged.reserveCapacity(path.count)
        var identifier = 0
        for (index, entry) in candidatesByChord.enumerated() {
            let option = entry.options[path[index]]
            for (positionIndex, position) in option.positions.enumerated() {
                guard positionIndex < entry.chord.notes.count else { continue }
                let note = entry.chord.notes[positionIndex]
                arranged.append(ArrangedNote(
                    id: identifier,
                    start: note.start,
                    end: note.end,
                    midi: note.midi,
                    string: position.string,
                    fret: position.fret,
                    velocity: note.velocity
                ))
                identifier += 1
            }
        }
        return arranged
    }

    // MARK: - Grouping

    private func group(_ notes: [NoteEvent]) -> [Group] {
        let sorted = notes.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.midi < rhs.midi : lhs.start < rhs.start
        }

        var groups: [Group] = []
        for note in sorted {
            if let index = groups.indices.last, note.start - groups[index].start <= onsetTolerance {
                groups[index].notes.append(note)
                groups[index].end = max(groups[index].end, note.end)
            } else {
                groups.append(Group(start: note.start, end: note.end, notes: [note]))
            }
        }

        return groups.map { chord in
            var trimmed = chord
            if trimmed.notes.count > maximumChordNotes {
                trimmed.notes = Array(trimmed.notes
                    .sorted { $0.velocity > $1.velocity }
                    .prefix(maximumChordNotes))
            }
            var seen = Set<Int>()
            trimmed.notes = trimmed.notes
                .sorted { $0.midi < $1.midi }
                .filter { seen.insert($0.midi).inserted }
            return trimmed
        }
    }

    // MARK: - Candidate placements

    private func candidates(for chord: Group) -> [Option] {
        for span in [preferredSpan, preferredSpan + 3, fretboard.maxFret] {
            let found = placements(for: chord, maximumSpan: span)
            if !found.isEmpty { return found }
        }
        return []
    }

    /// Enumerates voicings for one onset group. Pitches ascending, strings
    /// ascending with them, so a chord stays a normal grip.
    private func placements(for chord: Group, maximumSpan: Int) -> [Option] {
        var results: [Option] = []
        var current: [Placement] = []

        func search(_ index: Int, minString: Int, lowFret: Int, highFret: Int) {
            if results.count >= optionLimit { return }
            if index == chord.notes.count {
                results.append(makeOption(current))
                return
            }
            let midi = chord.notes[index].midi
            for candidate in fretboard.placements(for: midi) where candidate.string >= minString {
                let newLow = current.isEmpty ? candidate.fret : min(lowFret, candidate.fret)
                let newHigh = current.isEmpty ? candidate.fret : max(highFret, candidate.fret)
                if !current.isEmpty, newHigh - newLow > maximumSpan { continue }
                current.append(candidate)
                search(index + 1, minString: candidate.string + 1, lowFret: newLow, highFret: newHigh)
                current.removeLast()
            }
        }

        search(0, minString: 0, lowFret: 0, highFret: 0)
        return results
    }

    private func makeOption(_ positions: [Placement]) -> Option {
        let frets = positions.map(\.fret)
        let mean = Double(frets.reduce(0, +)) / Double(max(1, frets.count))
        let low = frets.min() ?? 0
        let high = frets.max() ?? 0
        let openStrings = frets.filter { $0 == 0 }.count

        var cost = 0.55 * mean
        cost -= 0.9 * Double(openStrings)
        cost += 2.5 * Double(max(0, high - low - 2))
        if mean > 12 { cost += 1.5 }

        return Option(
            positions: positions,
            meanFret: mean,
            strings: Set(positions.map(\.string)),
            cost: cost
        )
    }

    // MARK: - Path

    private func bestPath(_ groups: [Candidate]) -> [Int] {
        var costs = groups[0].options.map(\.cost)
        var backpointers = [[Int]](repeating: [], count: groups.count)
        backpointers[0] = Array(repeating: -1, count: groups[0].options.count)

        for index in groups.indices.dropFirst() {
            let previousChord = groups[index - 1].chord
            let previousOptions = groups[index - 1].options
            let options = groups[index].options
            var next = [Double](repeating: .greatestFiniteMagnitude, count: options.count)
            var pointers = [Int](repeating: -1, count: options.count)
            let overlap = groups[index].chord.start < previousChord.end - 0.03

            for current in options.indices {
                for previous in previousOptions.indices {
                    let candidate = costs[previous]
                        + transition(from: previousOptions[previous], to: options[current], overlapping: overlap)
                    if candidate < next[current] {
                        next[current] = candidate
                        pointers[current] = previous
                    }
                }
            }
            costs = next
            backpointers[index] = pointers
        }

        var best = 0
        for (index, cost) in costs.enumerated() where cost < costs[best] {
            best = index
        }

        var path = [Int](repeating: 0, count: groups.count)
        path[groups.count - 1] = best
        var cursor = best
        var index = groups.count - 1
        while index > 0 {
            cursor = max(0, backpointers[index][cursor])
            index -= 1
            path[index] = cursor
        }
        return path
    }

    private func transition(from previous: Option, to current: Option, overlapping: Bool) -> Double {
        let shift = abs(current.meanFret - previous.meanFret)
        var cost = 0.8 * shift
        if shift > 4 { cost += 3 }
        if current.strings.isDisjoint(with: previous.strings) { cost += 1.2 }
        // Re-fretting while a note still rings on the same string means a muted note.
        if overlapping, !current.strings.isDisjoint(with: previous.strings) { cost += 4 }
        return cost
    }
}
