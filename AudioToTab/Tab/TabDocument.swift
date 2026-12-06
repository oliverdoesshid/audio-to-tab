import Foundation

/// How much of the transcription a tab should show.
enum TabVoice: CaseIterable, Identifiable, Hashable, Sendable {
    /// The whole transcription, after arrangement.
    case fullMix
    /// One line picked out of the mix: the strongest top voice per attack.
    case melody

    var id: Self { self }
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
    var duration: Double
    /// Length of one bar on the tab grid, derived from the song's note spacing.
    var barDuration: Double
    var notes: [ArrangedNote]
    var chords: [String]
    var systems: [TabSystem]
    var ascii: String

    var noteCount: Int { notes.count }

    var tuningLine: String { "Standard tuning · \(fretboard.tuningDescription)" }

    var fretRangeLabel: String { "frets 0–\(fretboard.maxFret)" }

    /// Index of the system that is sounding at `time`, for the playback highlight.
    func systemIndex(at time: Double) -> Int? {
        systems.firstIndex { time >= $0.startTime && time < $0.endTime }
    }

    func chord(at time: Double) -> String? {
        let bar = barDuration > 0 ? Int(time / barDuration) : 0
        guard chords.indices.contains(bar), !chords[bar].isEmpty else { return nil }
        return chords[bar]
    }
}

enum TabDocumentBuilder {
    static func build(
        result: TranscriptionResult,
        title: String,
        maxFret: Int,
        voice: TabVoice = .fullMix
    ) -> TabDocument {
        let fretboard = Fretboard.standard(maxFret: maxFret)
        let arranged: [ArrangedNote]
        let voiceNote: String
        switch voice {
        case .fullMix:
            arranged = TabArranger(fretboard: fretboard).arrange(result.notes)
            voiceNote = ""
        case .melody:
            let melody = MelodyExtractor.melody(from: result.notes, on: fretboard)
            arranged = TabArranger(
                fretboard: fretboard,
                onsetTolerance: MelodyExtractor.onsetGap
            ).arrange(melody)
            voiceNote = " · melody line"
        }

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

        let header = """
        \(title)
        \(fretboard.tuningDescription) · \(arranged.count) notes\(voiceNote)
        Transcribed on-device with \(result.engine.name)

        """
        let body = systems
            .map { ([$0.chordLine] + $0.lines).joined(separator: "\n") }
            .joined(separator: "\n\n")

        return TabDocument(
            title: title,
            engine: result.engine,
            voice: voice,
            fretboard: fretboard,
            duration: duration,
            barDuration: barDuration,
            notes: arranged,
            chords: chords,
            systems: systems,
            ascii: header + body
        )
    }
}
