import Foundation

/// How much of the transcription a tab should show.
enum TabVoice: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    /// The whole transcription, after arrangement.
    case fullMix
    /// One line picked out of the mix: the strongest top voice per attack.
    case melody

    var id: Self { self }
}

enum TabArrangementLimits {
    /// A capo beyond the twelfth fret leaves too little neck to be useful.
    static let maximumCapo = 12
    /// The controls transpose upward only, up to one octave.
    static let maximumTranspose = 12
}

/// One printed row of tab: a few bars of six lines plus the chord names above them.
struct TabSystem: Identifiable, Sendable {
    let id: Int
    var lines: [String]
    var chordLine: String
    var startTime: Double
    var endTime: Double
}

/// The finished product: a playable tab plus the metadata the UI shows.
struct TabDocument: Identifiable, Sendable {
    let id = UUID()
    var title: String
    var engine: TranscriptionEngineInfo
    /// Whether this tab is the full transcription or its melody line.
    var voice: TabVoice
    var fretboard: Fretboard
    /// Semitones added to every sounding note before arrangement.
    var transpose: Int
    var duration: Double
    /// Length of one bar on the tab grid, derived from the song's note spacing.
    var barDuration: Double
    var notes: [ArrangedNote]
    var chords: [String]
    var systems: [TabSystem]
    var ascii: String
    /// Every source note that was considered but not placed.
    var droppedNotes: [ArrangementDrop]
    /// Number of notes in this voice's source set, including capo/neck misses
    /// that the melody selector removed before arrangement.
    var sourceNoteCount: Int

    var noteCount: Int { notes.count }
    var capo: Int { fretboard.capo }
    var droppedCount: Int { droppedNotes.count }

    var tuningLine: String {
        var line = "Standard tuning · \(fretboard.tuningDescription)"
        if capo > 0 { line += " · capo \(capo)" }
        return line
    }

    var fretRangeLabel: String {
        let suffix = capo > 0 ? " from capo" : ""
        return "frets 0–\(fretboard.relativeMaxFret)\(suffix)"
    }

    var settingsLine: String {
        var parts: [String] = []
        if capo > 0 { parts.append("Capo \(capo)") }
        if transpose > 0 { parts.append("Transpose +\(transpose)") }
        return parts.isEmpty ? "No capo · no transpose" : parts.joined(separator: " · ")
    }

    /// A short, explicit account of what happened to the source notes.
    var arrangementSummary: String {
        let kept = "\(noteCount) of \(sourceNoteCount) notes kept"
        guard droppedCount > 0 else { return "\(kept) · \(settingsLine)" }
        return "\(kept) · \(droppedCount) dropped · \(settingsLine)"
    }

    /// The specific reasons behind `droppedNotes`, in a stable order.
    var droppedSummary: String? {
        guard droppedCount > 0 else { return nil }
        let parts = ArrangementDrop.reasonSummary(
            droppedNotes,
            capo: capo,
            maxFret: fretboard.maxFret
        )
        return "\(droppedCount) dropped: " + parts.joined(separator: ", ")
    }

    /// A short per-note audit trail for the disclosure in the result header.
    var droppedDetails: [String] {
        ArrangementDrop.detailLines(
            droppedNotes,
            capo: capo,
            maxFret: fretboard.maxFret
        )
    }

    var chordDiagrams: [ChordDiagram] {
        ChordDiagramBuilder.diagrams(for: chords, capo: capo, maxFret: fretboard.maxFret)
    }

    /// Index of the system that is sounding at `time`, for the playback highlight.
    /// Exact endpoints belong to the first/last system so seeking to 0:00 or the
    /// final sample never loses the highlight.
    func systemIndex(at time: Double) -> Int? {
        guard !systems.isEmpty else { return nil }
        if time <= 0 { return 0 }
        if let index = systems.firstIndex(where: { time >= $0.startTime && time < $0.endTime }) {
            return index
        }
        if let last = systems.indices.last,
           time >= systems[last].endTime {
            return last
        }
        return nil
    }

    func chord(at time: Double) -> String? {
        let bar = barDuration > 0 ? Int(time / barDuration) : 0
        guard chords.indices.contains(bar), !chords[bar].isEmpty else { return nil }
        return chords[bar]
    }

    /// Renames the tab in place. The id, notes, systems and playhead are
    /// untouched, so naming a song after the result appears cannot stop
    /// playback or send the highlight back to the first bar.
    func retitled(_ newTitle: String) -> TabDocument {
        guard newTitle != title else { return self }
        var copy = self
        copy.title = newTitle
        var lines = ascii.components(separatedBy: "\n")
        if lines.isEmpty {
            copy.ascii = newTitle
        } else {
            lines[0] = newTitle
            copy.ascii = lines.joined(separator: "\n")
        }
        return copy
    }

}

/// Shared wording so the UI, the share text, and the report cannot disagree.
extension ArrangementDrop {
    static func reasonSummary(
        _ drops: [ArrangementDrop],
        capo: Int,
        maxFret: Int
    ) -> [String] {
        ArrangementDrop.Reason.allCases.compactMap { reason -> String? in
            let count = drops.filter { $0.reason == reason }.count
            guard count > 0 else { return nil }
            return "\(count) \(reason.label(capo: capo, maxFret: maxFret))"
        }
    }

    static func detailLines(
        _ drops: [ArrangementDrop],
        capo: Int,
        maxFret: Int,
        limit: Int = 20
    ) -> [String] {
        var lines = drops.prefix(limit).map { drop in
            let time = String(format: "%.2fs", drop.start)
            return "\(drop.reason.label(capo: capo, maxFret: maxFret)) · MIDI \(drop.midi) · \(time)"
        }
        if drops.count > limit {
            lines.append("and \(drops.count - limit) more")
        }
        return lines
    }
}

extension ArrangementDrop.Reason {
    func label(capo: Int, maxFret: Int) -> String {
        switch self {
        case .belowCapo:
            return "below capo \(capo)"
        case .belowNeck:
            return "below the neck"
        case .aboveNeck:
            return "above physical fret \(maxFret)"
        case .noVoicing:
            return "no playable grip"
        case .chordLimit:
            return "over six notes at one onset"
        case .duplicatePitch:
            return "duplicate pitch"
        case .melodyFilter:
            return "not chosen for melody"
        }
    }
}

enum TabDocumentBuilder {
    static func build(
        result: TranscriptionResult,
        title: String,
        maxFret: Int,
        capo: Int = 0,
        transpose: Int = 0,
        voice: TabVoice = .fullMix
    ) -> TabDocument {
        let appliedCapo = min(max(capo, 0), TabArrangementLimits.maximumCapo)
        let appliedTranspose = min(max(transpose, 0), TabArrangementLimits.maximumTranspose)
        let fretboard = Fretboard.standard(maxFret: maxFret, capo: appliedCapo)
        var arrangement: ArrangementResult
        let voiceNote: String
        switch voice {
        case .fullMix:
            arrangement = TabArranger(
                fretboard: fretboard,
                transpose: appliedTranspose
            ).arrangement(result.notes)
            voiceNote = ""
        case .melody:
            let melody = MelodyExtractor.melody(
                from: result.notes,
                on: fretboard,
                transpose: appliedTranspose
            )
            arrangement = TabArranger(
                fretboard: fretboard,
                transpose: appliedTranspose,
                onsetTolerance: MelodyExtractor.onsetGap
            ).arrangement(melody)
            // The extractor removes both unreachable notes and accompaniment
            // before the arranger sees them. Account for every source note so
            // melody mode cannot hide a capo miss or a voice-filtered note.
            let selectedIDs = Set(melody.map(\.id))
            let selectionDrops = result.notes.compactMap { note -> ArrangementDrop? in
                guard !selectedIDs.contains(note.id) else { return nil }
                let sounding = note.midi + appliedTranspose
                let reason: ArrangementDrop.Reason
                if let range = TabArranger.rangeReason(for: sounding, on: fretboard) {
                    reason = range
                } else if !fretboard.isPlayable(sounding) {
                    reason = .noVoicing
                } else {
                    reason = .melodyFilter
                }
                return ArrangementDrop(
                    id: note.id,
                    start: note.start,
                    end: note.end,
                    midi: note.midi,
                    reason: reason
                )
            }
            arrangement = ArrangementResult(
                notes: arrangement.notes,
                dropped: arrangement.dropped + selectionDrops,
                sourceNoteCount: result.notes.count
            )
            voiceNote = " · melody line"
        }

        let arranged = arrangement.notes
        let duration = max(result.duration, arranged.map(\.end).max() ?? 0, 1)
        let columnDuration = TabRenderer.columnDuration(for: arranged)
        let barDuration = columnDuration * Double(TabRenderer.columnsPerBar)
        let barCount = max(1, Int(ceil(duration / barDuration)))

        let chords = (0..<barCount).map { bar in
            ChordEstimator.label(
                for: arranged,
                from: Double(bar) * barDuration,
                to: Double(bar + 1) * barDuration
            )
        }

        let systems = TabRenderer.render(
            notes: arranged,
            chords: chords,
            fretboard: fretboard,
            barCount: barCount,
            columnDuration: columnDuration
        )

        var settingParts: [String] = []
        if appliedCapo > 0 { settingParts.append("Capo \(appliedCapo)") }
        if appliedTranspose > 0 { settingParts.append("Transpose +\(appliedTranspose)") }
        let settingsLine = settingParts.isEmpty
            ? "No capo · no transpose"
            : settingParts.joined(separator: " · ")
        let droppedLine: String
        if arrangement.dropped.isEmpty {
            droppedLine = "All \(arrangement.sourceNoteCount) notes kept"
        } else {
            let reasons = ArrangementDrop.reasonSummary(
                arrangement.dropped,
                capo: appliedCapo,
                maxFret: fretboard.maxFret
            )
            droppedLine = "\(arrangement.dropped.count) of \(arrangement.sourceNoteCount) notes dropped: "
                + reasons.joined(separator: ", ")
        }

        let header = """
        \(title)
        \(fretboard.tuningDescription) · \(arranged.count) notes\(voiceNote)
        \(settingsLine)
        \(droppedLine)
        Transcribed on-device with \(result.engine.name)

        """
        let body = systems
            .map { ([$0.chordLine] + $0.lines).joined(separator: "\n") }
            .joined(separator: "\n\n")
        let detailLines = ArrangementDrop.detailLines(
            arrangement.dropped,
            capo: appliedCapo,
            maxFret: fretboard.maxFret
        )
        let droppedDetails = detailLines.isEmpty
            ? ""
            : "Dropped notes:\n" + detailLines.joined(separator: "\n") + "\n\n"

        return TabDocument(
            title: title,
            engine: result.engine,
            voice: voice,
            fretboard: fretboard,
            transpose: appliedTranspose,
            duration: duration,
            barDuration: barDuration,
            notes: arranged,
            chords: chords,
            systems: systems,
            ascii: header + droppedDetails + body,
            droppedNotes: arrangement.dropped,
            sourceNoteCount: arrangement.sourceNoteCount
        )
    }
}
