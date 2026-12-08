import Foundation

/// Limits shared by the upload form, the CloudKit service and its tests.
enum CommunityLimits {
    static let maxTitleCharacters = 80
    static let maxAuthorCharacters = 40
    static let maxTabBytes = 64_000
    static let schemaVersion = 2
    static let maximumCapo = 12
    static let maximumTranspose = 12
    static let pageSize = 60

    /// Postgres `char_length` counts Unicode code points. Swift's `String.count`
    /// counts grapheme clusters, so a family emoji is one there but several in
    /// the database. Use the database's rule before sending or accepting a row.
    static func characterCount(_ value: String) -> Int {
        value.unicodeScalars.count
    }
}

/// The sort key of the last row on a free-feed page. The feed is ordered by
/// `created_at desc, id desc`; the id breaks ties between rows created in the
/// same microsecond, so a page boundary cannot skip or repeat a row.
///
/// The timestamp stays in its PostgREST text form. Converting it to a `Date`
/// and formatting it again can drop a fractional digit and move the boundary.
struct CommunityFeedCursor: Equatable, Sendable {
    let createdAt: String
    let id: String
}

/// A public sheet as it is shown in the community. Only the printable tab text
/// and its arrangement metadata are stored; source audio and raw note events
/// stay on the device that made the tab.
struct CommunityTab: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let author: String
    let tabText: String
    let createdAt: Date
    let capo: Int
    let transpose: Int
    let maxFret: Int
    let voice: String
    let noteCount: Int

    var settingsLine: String {
        var parts: [String] = []
        if capo > 0 { parts.append("Capo \(capo)") }
        if transpose > 0 { parts.append("Transpose +\(transpose)") }
        if maxFret > 0 { parts.append("\(maxFret) frets") }
        return parts.isEmpty ? "No capo · no transpose" : parts.joined(separator: " · ")
    }

    var voiceLabel: String {
        voice == "melody" ? "Melody" : "Full mix"
    }

    var noteSummary: String {
        "\(noteCount) notes · \(settingsLine)"
    }
}

/// One validation path shared by the upload form and the submission model, so
/// the visible reason and the rejected wire payload cannot drift.
enum CommunityValidation {
    static func error(title: String, author: String, noteCount: Int) -> CommunityError? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty { return .emptyTitle }
        if CommunityLimits.characterCount(cleanTitle) > CommunityLimits.maxTitleCharacters {
            return .titleTooLong
        }

        let cleanAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if CommunityLimits.characterCount(cleanAuthor) > CommunityLimits.maxAuthorCharacters {
            return .authorTooLong
        }

        if noteCount <= 0 { return .emptyTab }
        return nil
    }
}

/// Builds the only text that leaves the device. It deliberately takes rendered
/// systems instead of `TabDocument.ascii`, which also carries the local title and
/// the dropped-note audit trail (including MIDI numbers and timestamps).
enum CommunityPayload {
    static func text(
        title: String,
        tuning: String,
        settings: String,
        voice: String,
        noteCount: Int,
        systems: [String]
    ) -> String {
        let header = """
        \(title)
        \(tuning) · \(noteCount) notes · \(voice)
        \(settings)

        """
        return header + systems.joined(separator: "\n\n")
    }
}

/// Validated public content built from a finished `TabDocument`.
struct CommunitySubmission: Sendable {
    let title: String
    let author: String
    let tabText: String
    let capo: Int
    let transpose: Int
    let maxFret: Int
    let voice: String
    let noteCount: Int

    init(
        title: String,
        author: String,
        tabText: String,
        capo: Int,
        transpose: Int,
        maxFret: Int,
        voice: String,
        noteCount: Int
    ) throws {
        if let error = CommunityValidation.error(title: title, author: author, noteCount: noteCount) {
            throw error
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !tabText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommunityError.emptyTab
        }
        guard tabText.utf8.count <= CommunityLimits.maxTabBytes else {
            throw CommunityError.tabTooLarge
        }
        guard (0...CommunityLimits.maximumCapo).contains(capo),
              (0...CommunityLimits.maximumTranspose).contains(transpose),
              (12...24).contains(maxFret)
        else {
            throw CommunityError.invalidSettings
        }

        self.title = cleanTitle
        self.author = cleanAuthor.isEmpty ? "Anonymous" : cleanAuthor
        self.tabText = tabText
        self.capo = capo
        self.transpose = transpose
        self.maxFret = maxFret
        self.voice = voice
        self.noteCount = noteCount
    }
}

enum CommunityError: LocalizedError, Equatable {
    case emptyTitle
    case titleTooLong
    case authorTooLong
    case emptyTab
    case tabTooLarge
    case invalidSettings
    case accountRequired
    case restricted
    case unavailable
    case configuration
    case network
    case fetchFailed
    case uploadFailed
    case rateLimited

    var errorDescription: String? {
        switch self {
        case .emptyTitle:
            return "Give the sheet a title before sharing it."
        case .titleTooLong:
            return "The title must be \(CommunityLimits.maxTitleCharacters) characters or fewer."
        case .authorTooLong:
            return "The display name must be \(CommunityLimits.maxAuthorCharacters) characters or fewer."
        case .emptyTab:
            return "This tab has no notes to share."
        case .tabTooLarge:
            return "This tab is too large to share. Try a shorter clip or the melody voice."
        case .invalidSettings:
            return "This tab's capo, transpose or fret setting can't be shared."
        case .accountRequired:
            return "Sign in to iCloud to share a tab with the community."
        case .restricted:
            return "iCloud is restricted on this device, so community sharing is unavailable."
        case .unavailable:
            return "Community sharing is unavailable right now. Try again later."
        case .configuration:
            return "Community storage is not configured correctly. Check the backend settings and try again."
        case .network:
            return "The community couldn't be reached. Check your connection and try again."
        case .fetchFailed:
            return "Community tabs couldn't be loaded. Try again."
        case .uploadFailed:
            return "The tab couldn't be shared. Try again."
        case .rateLimited:
            return "Too many tabs were shared recently. Try again later."
        }
    }
}
