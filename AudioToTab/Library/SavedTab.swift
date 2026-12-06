import Foundation

/// A finished tab persisted in the on-device library.
///
/// The raw transcription is stored rather than the rendered `TabDocument`, so
/// reopening can rebuild the tab at the saved voice and fret range without
/// running the model again.
struct SavedTab: Codable, Sendable {
    /// Bump this when a stored field changes shape. The decoder accepts older
    /// records (and the pre-version records that had no key) but refuses a
    /// record written by a newer build rather than guessing at its fields.
    /// Version 2 added capo and upward transpose; version 3 added recognized
    /// song details and a cover file while keeping the version 1/2 title as the
    /// song name during migration.
    static let currentSchemaVersion = 3

    let schemaVersion: Int
    let id: UUID
    let song: SongMetadata
    let createdAt: Date
    let maxFret: Int
    let capo: Int
    let transpose: Int
    let voice: TabVoice
    /// File name inside the tab's folder, e.g. `audio.m4a`.
    let audioFile: String
    let noteCount: Int
    let result: TranscriptionResult

    var title: String { song.title }

    init(
        id: UUID,
        song: SongMetadata,
        createdAt: Date,
        maxFret: Int,
        capo: Int,
        transpose: Int,
        voice: TabVoice,
        audioFile: String,
        noteCount: Int,
        result: TranscriptionResult
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.song = song
        self.createdAt = createdAt
        self.maxFret = maxFret
        self.capo = capo
        self.transpose = transpose
        self.voice = voice
        self.audioFile = audioFile
        self.noteCount = noteCount
        self.result = result
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, title, song, createdAt, maxFret, capo, transpose, voice, audioFile, noteCount, result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Records written before the schema key existed are version 1.
        let version = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard version >= 1, version <= Self.currentSchemaVersion else {
            throw SavedTabError.unsupportedSchema(version)
        }
        self.schemaVersion = version
        self.id = try container.decode(UUID.self, forKey: .id)

        if let storedSong = try container.decodeIfPresent(SongMetadata.self, forKey: .song) {
            self.song = storedSong
        } else {
            // Version 1 and 2 only had a filename-derived title, and a partially
            // written version 3 must still be readable rather than lose the tab.
            let legacyTitle = try container.decode(String.self, forKey: .title)
            self.song = SongMetadata(title: legacyTitle, source: .filename)
        }

        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.maxFret = try container.decode(Int.self, forKey: .maxFret)
        self.capo = try container.decodeIfPresent(Int.self, forKey: .capo) ?? 0
        self.transpose = try container.decodeIfPresent(Int.self, forKey: .transpose) ?? 0
        self.voice = try container.decode(TabVoice.self, forKey: .voice)
        self.audioFile = try container.decode(String.self, forKey: .audioFile)
        self.noteCount = try container.decode(Int.self, forKey: .noteCount)
        self.result = try container.decode(TranscriptionResult.self, forKey: .result)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        // `title` is retained as a readable fallback for diagnostics and for any
        // version-2 reader that inspects the file without understanding the song.
        try container.encode(title, forKey: .title)
        try container.encode(song, forKey: .song)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(maxFret, forKey: .maxFret)
        try container.encode(capo, forKey: .capo)
        try container.encode(transpose, forKey: .transpose)
        try container.encode(voice, forKey: .voice)
        try container.encode(audioFile, forKey: .audioFile)
        try container.encode(noteCount, forKey: .noteCount)
        try container.encode(result, forKey: .result)
    }

    /// Used when only the user-editable song details or cover changed. The raw
    /// transcription, arrangement and source audio stay byte-for-byte the same.
    func replacingSong(_ song: SongMetadata) -> SavedTab {
        SavedTab(
            id: id,
            song: song,
            createdAt: createdAt,
            maxFret: maxFret,
            capo: capo,
            transpose: transpose,
            voice: voice,
            audioFile: audioFile,
            noteCount: noteCount,
            result: result
        )
    }
}

enum SavedTabError: LocalizedError {
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version):
            return "That saved tab uses format version \(version), which this build cannot open. Update the app to open it."
        }
    }
}

/// Metadata for the Recent list. Loading the audio is deferred until a row is opened.
struct SavedTabSummary: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let artist: String?
    let artworkURL: URL?
    let createdAt: Date
    let noteCount: Int
    let duration: Double
    let voice: TabVoice
    let capo: Int
    let transpose: Int
    let byteCount: Int64

    init(saved: SavedTab, byteCount: Int64, artworkURL: URL? = nil) {
        self.id = saved.id
        self.title = saved.song.title
        self.artist = saved.song.artist
        self.artworkURL = artworkURL
        self.createdAt = saved.createdAt
        self.noteCount = saved.noteCount
        self.duration = saved.result.duration
        self.voice = saved.voice
        self.capo = saved.capo
        self.transpose = saved.transpose
        self.byteCount = byteCount
    }

    var settingsSuffix: String {
        var parts: [String] = []
        if capo > 0 { parts.append("capo \(capo)") }
        if transpose > 0 { parts.append("+\(transpose)") }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }
}

/// A saved tab and the source audio that belongs to it.
struct LoadedTab: Sendable {
    let saved: SavedTab
    let audioURL: URL
    let artworkURL: URL?
}
