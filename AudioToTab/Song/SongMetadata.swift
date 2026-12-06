import Foundation

/// The song details shown beside a tab and stored with it.
///
/// Recognition fills these in automatically when it can, but every field is
/// user-editable. The source records where the details came from so the UI can
/// be honest about a match, and `isUserEdited` means a later lookup must never
/// overwrite the correction.
struct SongMetadata: Codable, Hashable, Sendable {
    enum Source: String, Codable, Hashable, Sendable {
        /// The filename of an imported recording. This is a title, not a match.
        case filename
        /// ShazamKit matched the audio to a track in its catalog.
        case shazam
        /// The user typed or corrected the details.
        case manual
    }

    static let maxTitleLength = 160
    static let maxCreditLength = 120
    static let maxReleaseDateLength = 10

    var title: String
    var artist: String?
    var album: String?
    /// A normalized partial ISO date: `yyyy`, `yyyy-MM`, or `yyyy-MM-dd`.
    var releaseDate: String?
    /// File name inside the saved tab's folder. Managed by `TabLibrary`.
    var artworkFile: String?
    var source: Source
    var isUserEdited: Bool

    init(
        title: String,
        artist: String? = nil,
        album: String? = nil,
        releaseDate: String? = nil,
        artworkFile: String? = nil,
        source: Source = .manual,
        isUserEdited: Bool = false
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.releaseDate = releaseDate
        self.artworkFile = artworkFile
        self.source = source
        self.isUserEdited = isUserEdited
    }

    private enum CodingKeys: String, CodingKey {
        case title, artist, album, releaseDate, artworkFile, source, isUserEdited
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.artist = try container.decodeIfPresent(String.self, forKey: .artist)
        self.album = try container.decodeIfPresent(String.self, forKey: .album)
        self.releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        self.artworkFile = try container.decodeIfPresent(String.self, forKey: .artworkFile)
        self.source = try container.decodeIfPresent(Source.self, forKey: .source) ?? .manual
        self.isUserEdited = try container.decodeIfPresent(Bool.self, forKey: .isUserEdited) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(artist, forKey: .artist)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encodeIfPresent(releaseDate, forKey: .releaseDate)
        try container.encodeIfPresent(artworkFile, forKey: .artworkFile)
        try container.encode(source, forKey: .source)
        try container.encode(isUserEdited, forKey: .isUserEdited)
    }

    /// Fits machine-supplied details into the stored limits. A filename or a
    /// catalog credit can be arbitrarily long, and a tab must not fail to save
    /// because its title was one character over. User input is still validated
    /// instead of silently cut.
    func clamped() -> SongMetadata {
        let fields = cleanedFields()
        var copy = self
        copy.title = fields.title.isEmpty
            ? "Untitled"
            : String(fields.title.prefix(Self.maxTitleLength))
        copy.artist = fields.artist.map { String($0.prefix(Self.maxCreditLength)) }
        copy.album = fields.album.map { String($0.prefix(Self.maxCreditLength)) }
        return copy
    }

    /// Trims and collapses the editable fields, then validates them. The stored
    /// artwork filename is left alone; only `TabLibrary` may change it.
    func validated() throws -> SongMetadata {
        let fields = cleanedFields()
        var copy = self

        guard !fields.title.isEmpty else { throw SongMetadataError.missingTitle }
        guard fields.title.count <= Self.maxTitleLength else {
            throw SongMetadataError.fieldTooLong("song name")
        }
        guard (fields.artist?.count ?? 0) <= Self.maxCreditLength else {
            throw SongMetadataError.fieldTooLong("artist")
        }
        guard (fields.album?.count ?? 0) <= Self.maxCreditLength else {
            throw SongMetadataError.fieldTooLong("album")
        }
        copy.title = fields.title
        copy.artist = fields.artist
        copy.album = fields.album

        let date = releaseDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date, !date.isEmpty {
            guard let normalized = SongReleaseDate.normalized(date) else {
                throw SongMetadataError.invalidReleaseDate
            }
            copy.releaseDate = normalized
        } else {
            copy.releaseDate = nil
        }

        return copy
    }

    /// One trim-and-collapse pass shared by validation and clamping, so the two
    /// cannot disagree about what a cleaned field is.
    private func cleanedFields() -> (title: String, artist: String?, album: String?) {
        (
            Self.clean(title),
            Self.cleanOptional(artist),
            Self.cleanOptional(album)
        )
    }

    private static func cleanOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let cleaned = clean(value)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func clean(_ value: String) -> String {
        value
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SongMetadataError: LocalizedError, Equatable {
    case missingTitle
    case invalidReleaseDate
    case fieldTooLong(String)

    var errorDescription: String? {
        switch self {
        case .missingTitle:
            return "Add a song name before saving."
        case .invalidReleaseDate:
            return "Use a release date in the form YYYY, YYYY-MM or YYYY-MM-DD."
        case .fieldTooLong(let field):
            return "That \(field) is too long."
        }
    }
}

/// Partial release dates are common in MusicBrainz (a year, or a month), so the
/// app stores the original precision instead of pretending every date has a day.
enum SongReleaseDate {
    static func normalized(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        let pieces = value.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...3).contains(pieces.count),
              pieces.allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy { $0.isNumber }
              }),
              pieces[0].count == 4,
              let year = Int(pieces[0]),
              (1000...9999).contains(year)
        else { return nil }

        let month: Int?
        if pieces.count >= 2 {
            guard pieces[1].count <= 2, let parsed = Int(pieces[1]), (1...12).contains(parsed) else {
                return nil
            }
            month = parsed
        } else {
            month = nil
        }

        let day: Int?
        if pieces.count == 3 {
            guard pieces[2].count <= 2, let parsed = Int(pieces[2]), parsed > 0 else {
                return nil
            }
            day = parsed
        } else {
            day = nil
        }

        if let month, let day {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            let components = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: components) else { return nil }
            let check = calendar.dateComponents([.year, .month, .day], from: date)
            guard check.year == year, check.month == month, check.day == day else { return nil }
        }

        if let month, let day {
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        if let month {
            return String(format: "%04d-%02d", year, month)
        }
        return String(format: "%04d", year)
    }

    static func display(_ raw: String?) -> String? {
        guard let normalized = normalized(raw) else { return nil }
        let pieces = normalized.split(separator: "-")

        if pieces.count == 3 {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            parser.dateFormat = "yyyy-MM-dd"
            guard let date = parser.date(from: normalized) else { return normalized }
            let display = DateFormatter()
            display.locale = .current
            display.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            display.dateStyle = .long
            display.timeStyle = .none
            return display.string(from: date)
        }

        if pieces.count == 2 {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            parser.dateFormat = "yyyy-MM"
            guard let date = parser.date(from: normalized) else { return normalized }
            let display = DateFormatter()
            display.locale = .current
            display.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            display.setLocalizedDateFormatFromTemplate("yMMMM")
            return display.string(from: date)
        }

        return String(pieces[0])
    }
}
