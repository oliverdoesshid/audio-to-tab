import Foundation

@main
struct TabLibraryBackupTests {
    static func main() async {
        do {
            try await run()
            print("PASS  tab library backup: round trip, merge and name collisions")
        } catch {
            fatalError("Tab library backup tests failed: \(error)")
        }
    }

    private static func run() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabLibraryBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let audioSource = base.appendingPathComponent("source.m4a")
        let audioBytes = Data((0..<4096).map { UInt8($0 % 251) })
        try audioBytes.write(to: audioSource)

        let transcription = TranscriptionResult(
            notes: [],
            duration: 1.5,
            engine: TranscriptionEngineInfo(name: "test", detail: "test")
        )
        let song = SongMetadata(title: "Backup Test")

        let libraryA = TabLibrary(root: base.appendingPathComponent("library-a", isDirectory: true))
        let saved = try await libraryA.save(
            result: transcription,
            song: song,
            maxFret: 12,
            capo: 0,
            transpose: 0,
            voice: .fullMix,
            noteCount: 0,
            sourceURL: audioSource
        )

        let export = try await libraryA.exportBackup(to: base)
        try expect(export.tabCount == 1, "the export must include the saved tab")
        try expect(export.skippedCount == 0, "the export must not skip a readable tab")
        try expect(export.byteCount > 0, "the export must report its size")
        try expect(FileManager.default.fileExists(atPath: export.url.path), "the export file must exist")

        let libraryB = TabLibrary(root: base.appendingPathComponent("library-b", isDirectory: true))
        let imported = try await libraryB.importBackup(from: export.url)
        try expect(imported.imported == 1, "a fresh library must import the tab")
        try expect(imported.skippedExisting == 0, "nothing exists in the fresh library")
        try expect(imported.skippedFull == 0, "one tab fits the cap")
        try expect(imported.failed == 0, "a valid backup must not fail")
        try expect(imported.listing.tabs.count == 1, "the imported tab must be listed")

        let loaded = try await libraryB.load(saved.tab.saved.id)
        let copiedAudio = try Data(contentsOf: loaded.audioURL)
        try expect(copiedAudio == audioBytes, "the audio must survive the round trip")
        try expect(loaded.saved.song.title == "Backup Test", "the song details must survive")

        let again = try await libraryA.importBackup(from: export.url)
        try expect(again.imported == 0, "an existing tab must not be imported twice")
        try expect(again.skippedExisting == 1, "the existing id must be skipped")

        // A crafted backup can name its audio `tab.json`. The old dictionary
        // literal crashed on the duplicate key; the import must reject it.
        let badID = UUID()
        let badSaved = SavedTab(
            id: badID,
            song: SongMetadata(title: "Bad audio name"),
            createdAt: Date(),
            maxFret: 12,
            capo: 0,
            transpose: 0,
            voice: .fullMix,
            audioFile: "tab.json",
            noteCount: 0,
            result: transcription
        )
        let badArchive = try makeArchive(
            saved: badSaved,
            audio: nil,
            artwork: nil,
            in: base,
            name: "bad-audio-name"
        )
        let rootC = base.appendingPathComponent("library-c", isDirectory: true)
        let rejected = try await TabLibrary(root: rootC).importBackup(from: badArchive)
        try expect(rejected.imported == 0, "a tab whose audio is tab.json must not import")
        try expect(rejected.failed == 1, "the bad record must be counted as a failure")
        try expect(
            !FileManager.default.fileExists(atPath: rootC.appendingPathComponent(badID.uuidString).path),
            "a failed tab must leave no folder"
        )

        // The cover may not point at the metadata or the audio either.
        let artID = UUID()
        let artSaved = SavedTab(
            id: artID,
            song: SongMetadata(title: "Bad artwork name", artworkFile: "audio.m4a"),
            createdAt: Date(),
            maxFret: 12,
            capo: 0,
            transpose: 0,
            voice: .fullMix,
            audioFile: "audio.m4a",
            noteCount: 0,
            result: transcription
        )
        let artArchive = try makeArchive(
            saved: artSaved,
            audio: audioBytes,
            artwork: nil,
            in: base,
            name: "bad-artwork-name"
        )
        let rootD = base.appendingPathComponent("library-d", isDirectory: true)
        let artRejected = try await TabLibrary(root: rootD).importBackup(from: artArchive)
        try expect(artRejected.imported == 0, "a cover named like the audio must not import")
        try expect(artRejected.failed == 1, "the colliding cover must be counted as a failure")
    }

    private static func makeArchive(
        saved: SavedTab,
        audio: Data?,
        artwork: Data?,
        in base: URL,
        name: String
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let tabURL = base.appendingPathComponent("\(name)-tab.json")
        try encoder.encode(saved).write(to: tabURL)

        var files = [
            TabBackupFile(
                path: "tabs/\(saved.id.uuidString)/tab.json",
                sourceURL: tabURL
            ),
        ]
        if let audio {
            let audioURL = base.appendingPathComponent("\(name)-audio.m4a")
            try audio.write(to: audioURL)
            files.append(TabBackupFile(
                path: "tabs/\(saved.id.uuidString)/audio.m4a",
                sourceURL: audioURL
            ))
        }
        if let artwork {
            let artworkURL = base.appendingPathComponent("\(name)-artwork.jpg")
            try artwork.write(to: artworkURL)
            files.append(TabBackupFile(
                path: "tabs/\(saved.id.uuidString)/artwork.jpg",
                sourceURL: artworkURL
            ))
        }

        let archive = base.appendingPathComponent("\(name).audiotab")
        try TabBackupArchive.write(files: files, to: archive)
        return archive
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() {
            throw TestFailure(message: message)
        }
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }
}
