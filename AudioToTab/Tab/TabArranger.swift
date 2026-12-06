import Foundation

// Tuning knobs for the arranger. The chord window is an instance setting so the
// melody voice can tighten it; the rest are fixed.
private let maximumChordNotes = 6      // more than a hand can hold
private let preferredSpan = 4          // widest fret stretch inside one chord
private let optionLimit = 96           // candidate voicings kept per onset

/// Why a source note did not make it into the arrangement.
struct ArrangementDrop: Identifiable, Hashable, Sendable {
    enum Reason: String, CaseIterable, Hashable, Sendable {
        /// The note is below the capo, so no finger can reach it.
        case belowCapo
        /// The note is below the lowest standard open string.
        case belowNeck
        /// The note is above the highest allowed fret.
        case aboveNeck
        /// The onset group has no legal grip on the neck.
        case noVoicing
        /// The onset had more simultaneous notes than a hand can hold.
        case chordLimit
        /// Another note at this onset had the same pitch.
        case duplicatePitch
        /// The note is playable, but the melody selector chose another note at
        /// this onset.
        case melodyFilter
    }

    let id: Int
    let start: Double
    let end: Double
    /// Original transcribed pitch, before the upward transpose.
    let midi: Int
    let reason: Reason
}

/// Arranged notes plus an auditable account of every source note that was not
/// placed. `notes.count + dropped.count` equals `sourceNoteCount` for a
/// well-formed input with unique note ids.
struct ArrangementResult: Sendable {
    let notes: [ArrangedNote]
    let dropped: [ArrangementDrop]
    let sourceNoteCount: Int

    var keptCount: Int { notes.count }
    var droppedCount: Int { dropped.count }
}

/// Turns transcribed pitches into a playable tab.
///
/// Each onset group becomes a set of candidate (string, fret) placements; a
/// Viterbi pass then picks the path through those candidates that keeps the hand
/// near one position, avoids string jumps and open-string reaches.
///
/// `transpose` raises the sounding pitch before placement. `fretboard.capo`
/// then raises every sounding open string, and the returned frets are measured
/// from that capo. A note that cannot be reached is never silently discarded;
/// it becomes an `ArrangementDrop` with a specific reason.
struct TabArranger {
    let fretboard: Fretboard
    let transpose: Int
    /// Default chord window, shared with the renderer. Melody mode passes a
    /// tighter tolerance so a fast line is not re-grouped into chords after the
    /// extractor has picked it.
    let onsetTolerance: Double

    init(
        fretboard: Fretboard,
        transpose: Int = 0,
        onsetTolerance: Double = TabRenderer.onsetMergeTolerance
    ) {
        self.fretboard = fretboard
        self.transpose = max(0, transpose)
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

    /// Convenience for callers that only need the playable notes.
    func arrange(_ notes: [NoteEvent]) -> [ArrangedNote] {
        arrangement(notes).notes
    }

    func arrangement(_ notes: [NoteEvent]) -> ArrangementResult {
        var dropped: [ArrangementDrop] = []
        var playable: [NoteEvent] = []
        playable.reserveCapacity(notes.count)

        for note in notes {
            if let reason = rangeReason(for: note.midi + transpose) {
                dropped.append(ArrangementDrop(
                    id: note.id,
                    start: note.start,
                    end: note.end,
                    midi: note.midi,
                    reason: reason
                ))
            } else {
                playable.append(note)
            }
        }

        var candidatesByChord: [Candidate] = []
        for group in group(playable) {
            let kept = prepare(group.notes, dropping: &dropped)
            guard !kept.isEmpty else { continue }

            var chord = group
            chord.notes = kept
            let options = candidates(for: chord)
            if options.isEmpty {
                for note in kept {
                    dropped.append(ArrangementDrop(
                        id: note.id,
                        start: note.start,
                        end: note.end,
                        midi: note.midi,
                        reason: .noVoicing
                    ))
                }
                continue
            }
            candidatesByChord.append(Candidate(chord: chord, options: options))
        }

        guard !candidatesByChord.isEmpty else {
            return ArrangementResult(
                notes: [],
                dropped: dropped,
                sourceNoteCount: notes.count
            )
        }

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
                    midi: note.midi + transpose,
                    string: position.string,
                    fret: position.fret,
                    velocity: note.velocity
                ))
                identifier += 1
            }
        }

        return ArrangementResult(
            notes: arranged,
            dropped: dropped,
            sourceNoteCount: notes.count
        )
    }

    // MARK: - Range

    /// Returns nil when a pitch has at least one placement, otherwise the most
    /// useful explanation of why it does not. Kept static so the melody builder
    /// can report notes that the extractor filters before arrangement.
    static func rangeReason(for midi: Int, on fretboard: Fretboard) -> ArrangementDrop.Reason? {
        if midi < fretboard.lowestSoundingMidi {
            let standardLow = fretboard.strings.first?.midi ?? 0
            return fretboard.capo > 0 && midi >= standardLow ? .belowCapo : .belowNeck
        }
        if midi > fretboard.highestSoundingMidi {
            return .aboveNeck
        }
        return nil
    }

    private func rangeReason(for midi: Int) -> ArrangementDrop.Reason? {
        Self.rangeReason(for: midi, on: fretboard)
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
        return groups
    }

    /// Applies the six-note hand limit and collapses duplicate pitches while
    /// recording exactly which source notes were omitted.
    private func prepare(
        _ notes: [NoteEvent],
        dropping: inout [ArrangementDrop]
    ) -> [NoteEvent] {
        var kept = notes
        if kept.count > maximumChordNotes {
            let ranked = kept.sorted { lhs, rhs in
                if lhs.velocity != rhs.velocity { return lhs.velocity > rhs.velocity }
                if lhs.id != rhs.id { return lhs.id < rhs.id }
                return lhs.start < rhs.start
            }
            let selected = Array(ranked.prefix(maximumChordNotes))
            let selectedIDs = Set(selected.map(\.id))
            for note in kept where !selectedIDs.contains(note.id) {
                dropping.append(ArrangementDrop(
                    id: note.id,
                    start: note.start,
                    end: note.end,
                    midi: note.midi,
                    reason: .chordLimit
                ))
            }
            kept = selected
        }

        var byPitch: [Int: NoteEvent] = [:]
        for note in kept {
            guard let existing = byPitch[note.midi] else {
                byPitch[note.midi] = note
                continue
            }
            if note.velocity > existing.velocity
                || (note.velocity == existing.velocity && note.id < existing.id) {
                byPitch[note.midi] = note
                dropping.append(ArrangementDrop(
                    id: existing.id,
                    start: existing.start,
                    end: existing.end,
                    midi: existing.midi,
                    reason: .duplicatePitch
                ))
            } else {
                dropping.append(ArrangementDrop(
                    id: note.id,
                    start: note.start,
                    end: note.end,
                    midi: note.midi,
                    reason: .duplicatePitch
                ))
            }
        }

        return byPitch.values.sorted { lhs, rhs in
            lhs.midi == rhs.midi ? lhs.id < rhs.id : lhs.midi < rhs.midi
        }
    }

    // MARK: - Candidate placements

    private func candidates(for chord: Group) -> [Option] {
        for span in [preferredSpan, preferredSpan + 3, fretboard.relativeMaxFret] {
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
            let midi = chord.notes[index].midi + transpose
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
