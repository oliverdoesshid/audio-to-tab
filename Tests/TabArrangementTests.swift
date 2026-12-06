import Foundation

@main
struct TabArrangementTests {
    static func main() {
        do {
            try run()
            print("PASS  capo, upward transpose, dropped-note reporting and chord diagrams")
        } catch {
            fatalError("Tab arrangement failed: \(error)")
        }
    }

    private static func run() throws {
        let fullNeckAtTwelve = Fretboard.standard(maxFret: 17, capo: 12)
        try expect(fullNeckAtTwelve.highestSoundingMidi == 81, "a 17-fret neck must end at high E fret 17")
        try expect(
            fullNeckAtTwelve.placements(for: 81).contains { $0.string == 5 && $0.fret == 5 },
            "capo 12 should leave five physical frets above it"
        )
        try expect(!fullNeckAtTwelve.isPlayable(82), "capo 12 on a 17-fret neck must reject fret 18")

        let shortNeckAtTwelve = Fretboard.standard(maxFret: 12, capo: 12)
        try expect(shortNeckAtTwelve.relativeMaxFret == 0, "a capo at the last fret leaves only the capo")
        try expect(
            shortNeckAtTwelve.placements(for: 76).contains { $0.string == 5 && $0.fret == 0 },
            "the capo itself should be fret 0 on the high E string"
        )
        try expect(!shortNeckAtTwelve.isPlayable(77), "nothing exists above a capo at the last fret")

        let capoTwo = Fretboard.standard(maxFret: 17, capo: 2)
        try expect(
            capoTwo.placements(for: 42).contains { $0.string == 0 && $0.fret == 0 },
            "a capo at 2 should make F#2 a low-E fret 0"
        )
        try expect(!capoTwo.isPlayable(40), "the low E below a capo at 2 must be unplayable")
        try expect(
            capoTwo.placements(for: 52).contains { placement in
                capoTwo.strings[placement.string].midi + capoTwo.capo + placement.fret == 52
            },
            "capo-relative placement must reproduce the sounding pitch"
        )

        let raised = TabArranger(fretboard: capoTwo, transpose: 2)
            .arrangement([note(40, id: 0)])
        try expect(raised.notes.count == 1, "upward transpose should make E2 playable at capo 2")
        if let arranged = raised.notes.first {
            try expect(arranged.midi == 42, "transpose should raise the sounding pitch")
            try expect(
                capoTwo.strings[arranged.string].midi + capoTwo.capo + arranged.fret == arranged.midi,
                "arranged string, capo and fret must agree with the transposed pitch"
            )
        }

        let dropped = TabArranger(fretboard: capoTwo)
            .arrangement([note(40, id: 1), note(100, id: 2)])
        try expect(dropped.notes.isEmpty, "notes outside the capo/neck range should not be arranged")
        try expect(dropped.sourceNoteCount == 2, "the report should count both source notes")
        try expect(dropped.droppedCount == 2, "both out-of-range notes should be reported")
        try expect(dropped.dropped.contains { $0.reason == .belowCapo }, "E2 should be below capo 2")
        try expect(dropped.dropped.contains { $0.reason == .aboveNeck }, "MIDI 100 should be above the neck")
        try expect(
            dropped.notes.count + dropped.droppedCount == dropped.sourceNoteCount,
            "every source note should be either kept or explicitly dropped"
        )

        let crowded = [40, 47, 52, 56, 59, 64, 67, 71]
            .enumerated()
            .map { entry in note(entry.element, id: entry.offset) }
        let crowdedReport = TabArranger(fretboard: Fretboard.standard(maxFret: 17))
            .arrangement(crowded)
        try expect(
            crowdedReport.dropped.contains { $0.reason == .chordLimit },
            "a chord above the six-note limit should report the overflow"
        )
        try expect(crowdedReport.notes.count <= 6, "the hand limit must still be enforced")

        let duplicate = TabArranger(fretboard: Fretboard.standard(maxFret: 17))
            .arrangement([note(64, id: 10, velocity: 0.4), note(64, id: 11, velocity: 0.9)])
        try expect(duplicate.notes.count == 1, "duplicate pitches should collapse to one note")
        try expect(
            duplicate.dropped.contains { $0.reason == .duplicatePitch },
            "the omitted duplicate should be reported"
        )

        let result = TranscriptionResult(
            notes: [note(42, id: 20)],
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let document = TabDocumentBuilder.build(
            result: result,
            title: "Capo test",
            maxFret: 17,
            capo: 2,
            voice: .fullMix
        )
        try expect(document.capo == 2, "the document should keep its capo")
        try expect(document.noteCount == 1, "a capo-relative note should survive arrangement")
        try expect(document.ascii.contains("Capo 2"), "the shared tab should print the capo")

        // Naming a song after the result appears must not rebuild the tab, or
        // playback would stop and the playhead would jump back to the start.
        let renamed = document.retitled("Renamed from the match")
        try expect(renamed.id == document.id, "a rename must keep the tab's identity")
        try expect(renamed.title == "Renamed from the match", "a rename should update the title")
        try expect(renamed.ascii.hasPrefix("Renamed from the match\n"),
                   "a rename should update the first line of the shared text")
        try expect(renamed.notes.count == document.notes.count,
                   "a rename must not re-arrange the notes")
        try expect(renamed.ascii.contains("Capo 2"),
                   "a rename should keep the arrangement header")
        try expect(document.retitled(document.title).title == document.title,
                   "renaming to the same name should be a no-op")

        let communityPayload = CommunityPayload.text(
            title: "Edited community title",
            tuning: "Standard tuning · \(document.fretboard.tuningDescription)",
            settings: document.settingsLine,
            voice: document.voice == .melody ? "Melody line" : "Full mix",
            noteCount: document.noteCount,
            systems: document.systems.map { ([$0.chordLine] + $0.lines).joined(separator: "\n") }
        )
        try expect(
            communityPayload.contains("Edited community title"),
            "the community payload should use the edited title"
        )
        try expect(
            !communityPayload.contains("Capo test"),
            "the local document title must not leak into the public payload"
        )
        try expect(
            !communityPayload.contains("Dropped notes:") && !communityPayload.contains("MIDI"),
            "the dropped-note audit must not leak into the public payload"
        )

        let allDroppedResult = TranscriptionResult(
            notes: [note(40, id: 21)],
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let allDropped = TabDocumentBuilder.build(
            result: allDroppedResult,
            title: "Dropped test",
            maxFret: 17,
            capo: 2,
            voice: .fullMix
        )
        try expect(allDropped.noteCount == 0, "the document should show an all-dropped arrangement")
        try expect(allDropped.droppedCount == 1, "the document should carry the drop")
        try expect(
            allDropped.droppedNotes.first?.reason == .belowCapo,
            "the drop should explain the capo"
        )
        try expect(
            allDropped.ascii.contains("1 of 1 notes dropped"),
            "the shared tab should state the dropped count"
        )

        let manyDropped = TranscriptionResult(
            notes: (0..<21).map { note(30, id: 100 + $0) },
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let manyDroppedDocument = TabDocumentBuilder.build(
            result: manyDropped,
            title: "Many dropped test",
            maxFret: 17
        )
        try expect(manyDroppedDocument.droppedCount == 21, "all 21 low notes should be reported")
        try expect(
            manyDroppedDocument.ascii.contains("and 1 more"),
            "the shared report must not silently truncate per-note details"
        )

        let sparseNeck = TranscriptionResult(
            notes: [note(53, id: 50)],
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let sparseDocument = TabDocumentBuilder.build(
            result: sparseNeck,
            title: "Sparse neck test",
            maxFret: 12,
            capo: 12
        )
        try expect(
            sparseDocument.droppedNotes.first?.reason == .noVoicing,
            "a pitch between open strings on a capo-only neck should be reported as no voicing"
        )

        let melodyMix = TranscriptionResult(
            notes: [
                note(64, id: 30, start: 0), note(60, id: 31, start: 0),
                note(55, id: 32, start: 0), note(52, id: 33, start: 0),
                note(65, id: 34, start: 0.5), note(62, id: 35, start: 0.5),
                note(57, id: 36, start: 0.5),
                note(67, id: 37, start: 1), note(64, id: 38, start: 1),
                note(59, id: 39, start: 1),
            ],
            duration: 2,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let melodyMixDocument = TabDocumentBuilder.build(
            result: melodyMix,
            title: "Melody accounting test",
            maxFret: 17,
            voice: .melody
        )
        try expect(melodyMixDocument.sourceNoteCount == 10, "melody mode should count every source note")
        try expect(melodyMixDocument.noteCount == 3, "melody mode should choose one note per onset")
        try expect(melodyMixDocument.droppedCount == 7, "melody mode should report the seven filtered notes")
        try expect(
            melodyMixDocument.droppedNotes.allSatisfy { $0.reason == .melodyFilter },
            "playable accompaniment should be reported as a melody filter, not a capo miss"
        )

        let melodyResult = TranscriptionResult(
            notes: [note(40, id: 23), note(42, id: 24)],
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let melodyDocument = TabDocumentBuilder.build(
            result: melodyResult,
            title: "Melody capo test",
            maxFret: 17,
            capo: 2,
            voice: .melody
        )
        try expect(
            melodyDocument.sourceNoteCount == 2 && melodyDocument.droppedCount == 1,
            "melody mode should report the source note the capo removed"
        )
        try expect(
            melodyDocument.droppedNotes.first?.reason == .belowCapo,
            "the melody drop should identify the capo"
        )

        let transposedResult = TranscriptionResult(
            notes: [note(40, id: 22)],
            duration: 1,
            engine: TranscriptionEngineInfo(name: "Test", detail: "synthetic")
        )
        let transposed = TabDocumentBuilder.build(
            result: transposedResult,
            title: "Transpose test",
            maxFret: 17,
            transpose: 12
        )
        try expect(transposed.notes.first?.midi == 52, "an octave transpose should raise E2 to E3")
        try expect(transposed.ascii.contains("Transpose +12"), "the shared tab should print the transpose")

        guard let openC = ChordDiagramBuilder.diagram(for: "C", capo: 0, maxFret: 17) else {
            throw TestFailure("C should have a chord diagram")
        }
        try expect(openC.frets.count == 6, "a chord diagram should cover six strings")
        try expect(openC.frets[1] == 3, "open C should place its root on the A string at fret 3")

        guard let capoFSharp = ChordDiagramBuilder.diagram(for: "F#", capo: 2, maxFret: 17) else {
            throw TestFailure("F# should have a chord diagram")
        }
        try expect(capoFSharp.capo == 2, "the diagram should keep the capo")
        try expect(capoFSharp.showsCapoBar == true, "an F# grip at capo 2 should show the capo")
        try expect(capoFSharp.frets[0] == 0, "the low E string should start at the capo")

        guard let capoG = ChordDiagramBuilder.diagram(for: "G", capo: 2, maxFret: 17) else {
            throw TestFailure("G should have a chord diagram")
        }
        try expect(capoG.showsCapoBar == false, "a G grip one fret above the capo must not draw a capo bar")
        try expect(capoG.barre?.fret == 1, "a moveable G shape should keep its barre at relative fret 1")

        guard let openG = ChordDiagramBuilder.diagram(for: "G", capo: 0, maxFret: 17) else {
            throw TestFailure("open G should have a chord diagram")
        }
        try expect(openG.barre == nil, "repeated fret numbers in open G are not a barre")
        try expect(openC.barre == nil, "open C is not a barre chord")

        let deduped = ChordDiagramBuilder.diagrams(
            for: ["C", "Am", "C"],
            capo: 0,
            maxFret: 17
        )
        try expect(deduped.count == 2, "the diagram strip should de-duplicate chord names")

        let legacy = LegacySavedTab(
            schemaVersion: 1,
            id: UUID(),
            title: "Legacy",
            createdAt: Date(timeIntervalSince1970: 0),
            maxFret: 17,
            voice: .fullMix,
            audioFile: "audio.m4a",
            noteCount: 1,
            result: result
        )
        let legacyData = try JSONEncoder().encode(legacy)
        let migrated = try JSONDecoder().decode(SavedTab.self, from: legacyData)
        try expect(migrated.capo == 0, "a version 1 saved tab should open with no capo")
        try expect(migrated.transpose == 0, "a version 1 saved tab should open with no transpose")
        try expect(migrated.song.title == "Legacy", "a version 1 title should become the song name")
        try expect(migrated.song.source == .filename, "a migrated title is not a recognition match")
        try expect(migrated.song.artist == nil, "a version 1 record has no artist")
        try expect(migrated.schemaVersion == 1, "decoding should keep the version it read")

        let song = SongMetadata(
            title: "Smells Like Teen Spirit",
            artist: "Nirvana",
            album: "Nevermind",
            releaseDate: "1991-09-10",
            artworkFile: "artwork.jpg",
            source: .shazam
        )
        let current = SavedTab(
            id: migrated.id,
            song: song,
            createdAt: migrated.createdAt,
            maxFret: migrated.maxFret,
            capo: 2,
            transpose: 3,
            voice: migrated.voice,
            audioFile: migrated.audioFile,
            noteCount: migrated.noteCount,
            result: migrated.result
        )
        let currentData = try JSONEncoder().encode(current)
        let roundTripped = try JSONDecoder().decode(SavedTab.self, from: currentData)
        try expect(roundTripped.capo == 2 && roundTripped.transpose == 3,
                   "a version 2 saved tab should preserve capo and transpose")
        try expect(roundTripped.schemaVersion == SavedTab.currentSchemaVersion,
                   "a fresh record should be written at the current schema")
        try expect(roundTripped.song == song,
                   "a version 3 record should keep artist, album, cover and date")
        try expect(roundTripped.title == song.title,
                   "the tab title should be the song name")

        let edited = roundTripped.replacingSong(
            SongMetadata(title: "Smells Like Teen Spirit (Remastered)", source: .manual, isUserEdited: true)
        )
        try expect(edited.id == roundTripped.id, "editing details must keep the tab identity")
        try expect(edited.result.notes.count == roundTripped.result.notes.count,
                   "a song correction must not touch the transcription")
        try expect(edited.song.isUserEdited && edited.song.artist == nil,
                   "a correction should carry only the fields it was given")

        // A record written by a newer build is refused rather than guessed at.
        let futureText = String(decoding: currentData, as: UTF8.self)
            .replacingOccurrences(of: "\"schemaVersion\":3", with: "\"schemaVersion\":4")
        try expect(futureText != String(decoding: currentData, as: UTF8.self),
                   "the encoded record should print its schema version for this test")
        try expect((try? JSONDecoder().decode(SavedTab.self, from: Data(futureText.utf8))) == nil,
                   "a newer schema version should be refused")

        let messy = try SongMetadata(
            title: "  Smells   Like Teen Spirit ",
            artist: "  Nirvana  ",
            album: "   ",
            releaseDate: "1991-9-10"
        ).validated()
        try expect(messy.title == "Smells Like Teen Spirit", "validation should collapse whitespace")
        try expect(messy.artist == "Nirvana", "validation should trim the artist")
        try expect(messy.album == nil, "a blank album should stay empty")
        try expect(messy.releaseDate == "1991-09-10", "a partial date should normalize")
        try expect((try? SongMetadata(title: "   ").validated()) == nil,
                   "a blank song name should be refused")
        try expect((try? SongMetadata(title: "Song", releaseDate: "1991-13").validated()) == nil,
                   "an impossible month should be refused")
        try expect((try? SongMetadata(title: "Song", releaseDate: "1991-02-30").validated()) == nil,
                   "an impossible day should be refused")
        try expect(SongReleaseDate.normalized("1991") == "1991",
                   "a year-only date should keep its precision")
        try expect(SongReleaseDate.normalized("91-09") == nil,
                   "a two-digit year should be refused")
        try expect(SongReleaseDate.display("1991") == "1991",
                   "a year-only date should display as that year")

        // A filename or a catalog credit can be far longer than the stored
        // limit, which must not stop the tab itself from saving.
        let longName = String(repeating: "A", count: 400)
        let clamped = SongMetadata(title: "  \(longName)  ", artist: longName).clamped()
        try expect(clamped.title.count == SongMetadata.maxTitleLength,
                   "a long title should be clamped to the stored limit")
        try expect(clamped.artist?.count == SongMetadata.maxCreditLength,
                   "a long credit should be clamped to the stored limit")
        try expect((try? clamped.validated()) != nil,
                   "a clamped song should pass validation")
        try expect(SongMetadata(title: "   ").clamped().title == "Untitled",
                   "an empty title should not be stored empty")
    }

    private struct LegacySavedTab: Codable {
        let schemaVersion: Int
        let id: UUID
        let title: String
        let createdAt: Date
        let maxFret: Int
        let voice: TabVoice
        let audioFile: String
        let noteCount: Int
        let result: TranscriptionResult
    }

    private static func note(
        _ midi: Int,
        id: Int,
        start: Double = 0,
        velocity: Double = 0.8
    ) -> NoteEvent {
        NoteEvent(id: id, start: start, end: start + 0.5, midi: midi, velocity: velocity)
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw TestFailure(message) }
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }
}
