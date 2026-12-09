import Foundation

/// The library's hard limits. Kept outside the actor so the UI can show them
/// without hopping onto the storage actor.
enum TabLibraryLimits {
    static let maxTabs = 30
    static let maxBytes: Int64 = 500 * 1024 * 1024
    static var maxMegabytes: Int { Int(maxBytes / 1_048_576) }
}

/// A Recent-list read. Valid tabs stay visible even when one record was written
/// by a newer app version; the unsupported versions are reported separately.
struct TabLibraryListing: Sendable {
    let tabs: [SavedTabSummary]
    let unsupportedVersions: [Int]
    let corruptCount: Int
    /// Bytes in folders this app cannot currently decode. They still count
    /// toward the storage cap so damaged records cannot grow without bound.
    let unmanagedBytes: Int64
}

/// The result of a save. `warning` means the new tab was written but the
/// library could not evict an old one to stay under its cap.
struct TabLibrarySaveResult: Sendable {
    let tab: LoadedTab
    let listing: TabLibraryListing
    let warning: String?
}

/// The result of an export. `skippedCount` counts tabs whose record or audio
/// could not be read; they are left out rather than written half-complete.
struct TabBackupExport: Sendable {
    let url: URL
    let tabCount: Int
    let skippedCount: Int
    let byteCount: Int64
}

/// The result of an import. Tabs that already exist, do not fit the cap, or
/// cannot be read are counted separately.
struct TabBackupImport: Sendable {
    let imported: Int
    let skippedExisting: Int
    let skippedFull: Int
    let failed: Int
    let listing: TabLibraryListing
}

/// On-device storage for finished tabs and their source audio.
///
/// Each tab is a folder under Application Support/Tabs containing a versioned
/// `tab.json` (metadata plus the raw note events) and a copy of the source
/// audio. The library is capped so a long-lived install cannot grow without
/// bound.
actor TabLibrary {
    private static let tabFileName = "tab.json"

    private let root: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(root: URL = TabLibrary.defaultRoot) {
        self.root = root

        let encoder = JSONEncoder()
        // Seconds keep the sub-second part of `createdAt`, so two tabs finished in
        // the same second still have a stable age order for eviction.
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        self.decoder = decoder
    }

    /// Application Support is backed up and survives relaunch; it is not a cache.
    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Tabs", isDirectory: true)
    }

    // MARK: - Saving

    func save(
        result: TranscriptionResult,
        song: SongMetadata,
        maxFret: Int,
        capo: Int,
        transpose: Int,
        voice: TabVoice,
        noteCount: Int,
        sourceURL: URL
    ) throws -> TabLibrarySaveResult {
        try ensureRoot()

        let cleanSong = try song.validated()
        let id = UUID()
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let suffix = sourceURL.pathExtension.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .joined()
            let audioFile = suffix.isEmpty ? "audio" : "audio.\(suffix)"
            let audioURL = folder.appendingPathComponent(audioFile)
            try FileManager.default.copyItem(at: sourceURL, to: audioURL)

            // A matching cover arrives later through `updateSong`, once the
            // song has been named; the tab itself never waits on the network.
            let saved = SavedTab(
                id: id,
                song: cleanSong,
                createdAt: Date(),
                maxFret: maxFret,
                capo: capo,
                transpose: transpose,
                voice: voice,
                audioFile: audioFile,
                noteCount: noteCount,
                result: result
            )
            let data = try encoder.encode(saved)
            try data.write(to: folder.appendingPathComponent(Self.tabFileName), options: .atomic)

            let newSummary = SavedTabSummary(
                saved: saved,
                byteCount: directorySize(folder),
                artworkURL: artworkURL(in: folder, song: saved.song)
            )
            // A single tab that cannot fit must fail before any old tab is
            // deleted, or a huge import could wipe the library on its way out.
            guard newSummary.byteCount <= TabLibraryLimits.maxBytes else {
                throw TabLibraryError.tabTooLarge
            }

            let current = try list()
            var summaries = current.tabs
            if let index = summaries.firstIndex(where: { $0.id == id }) {
                summaries[index] = newSummary
            } else {
                summaries.insert(newSummary, at: 0)
            }
            var warning: String?
            do {
                try prune(&summaries, unmanagedBytes: current.unmanagedBytes, protecting: id)
            } catch {
                // The new tab is already written. Keep it and report the
                // eviction problem instead of deleting the user's fresh work.
                warning = error.localizedDescription
            }

            let listing = TabLibraryListing(
                tabs: summaries.sorted { $0.createdAt > $1.createdAt },
                unsupportedVersions: current.unsupportedVersions,
                corruptCount: current.corruptCount,
                unmanagedBytes: current.unmanagedBytes
            )
            return TabLibrarySaveResult(
                tab: LoadedTab(
                    saved: saved,
                    audioURL: audioURL,
                    artworkURL: artworkURL(in: folder, song: saved.song)
                ),
                listing: listing,
                warning: warning
            )
        } catch let error as TabLibraryError {
            try? FileManager.default.removeItem(at: folder)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw TabLibraryError.saveFailed(error.localizedDescription)
        }
    }

    // MARK: - Reading

    /// Enforces the cap for an existing library. Called before the Recent list
    /// loads, so a save interrupted between writing and eviction is repaired.
    func pruneToLimits(protecting protectedID: UUID? = nil) throws -> TabLibraryListing {
        try ensureRoot()
        let listing = try list()
        var tabs = listing.tabs
        try prune(&tabs, unmanagedBytes: listing.unmanagedBytes, protecting: protectedID)
        return TabLibraryListing(
            tabs: tabs,
            unsupportedVersions: listing.unsupportedVersions,
            corruptCount: listing.corruptCount,
            unmanagedBytes: listing.unmanagedBytes
        )
    }

    func list() throws -> TabLibraryListing {
        try ensureRoot()

        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw TabLibraryError.unreadable
        }

        var unsupportedVersions = Set<Int>()
        var corruptCount = 0
        var unmanagedBytes: Int64 = 0
        let summaries = folders.compactMap { folder -> SavedTabSummary? in
            let values = try? folder.resourceValues(forKeys: [.isDirectoryKey])
            guard let values, values.isDirectory == true else { return nil }

            let tabURL = folder.appendingPathComponent(Self.tabFileName)
            guard FileManager.default.fileExists(atPath: tabURL.path) else {
                // A folder without its manifest is an interrupted save, not a tab.
                do {
                    try FileManager.default.removeItem(at: folder)
                } catch {
                    unmanagedBytes += directorySize(folder)
                }
                return nil
            }

            let saved: SavedTab
            do {
                saved = try readSavedTab(at: tabURL)
            } catch let error as SavedTabError {
                if case .unsupportedSchema(let version) = error {
                    unsupportedVersions.insert(version)
                }
                unmanagedBytes += directorySize(folder)
                return nil
            } catch {
                corruptCount += 1
                unmanagedBytes += directorySize(folder)
                return nil
            }

            return SavedTabSummary(
                saved: saved,
                byteCount: directorySize(folder),
                artworkURL: artworkURL(in: folder, song: saved.song)
            )
        }
        return TabLibraryListing(
            tabs: summaries.sorted { $0.createdAt > $1.createdAt },
            unsupportedVersions: unsupportedVersions.sorted(),
            corruptCount: corruptCount,
            unmanagedBytes: unmanagedBytes
        )
    }

    func load(_ id: UUID) throws -> LoadedTab {
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let tabURL = folder.appendingPathComponent(Self.tabFileName)
        guard FileManager.default.fileExists(atPath: tabURL.path) else {
            throw TabLibraryError.missingTab
        }

        let saved: SavedTab
        do {
            saved = try readSavedTab(at: tabURL)
        } catch let error as SavedTabError {
            throw error
        } catch {
            throw TabLibraryError.unreadable
        }

        let audioURL = folder.appendingPathComponent(saved.audioFile)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw TabLibraryError.missingAudio
        }
        return LoadedTab(
            saved: saved,
            audioURL: audioURL,
            artworkURL: artworkURL(in: folder, song: saved.song)
        )
    }

    // MARK: - Editing song details

    /// Updates only the user-editable song details and cover, leaving the source
    /// audio and raw transcription untouched. A new cover gets a unique name and
    /// the manifest is committed first, so an interrupted write cannot point at a
    /// half-written image.
    ///
    /// An automatic match passes `replacingUserEdit: false`: the check runs on
    /// the actor, so a lookup that was already queued when the user saved cannot
    /// land on top of the correction.
    func updateSong(
        _ id: UUID,
        song: SongMetadata,
        artworkData: Data?,
        replacingUserEdit: Bool = true
    ) throws -> LoadedTab {
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let tabURL = folder.appendingPathComponent(Self.tabFileName)
        guard FileManager.default.fileExists(atPath: tabURL.path) else {
            throw TabLibraryError.missingTab
        }

        let saved: SavedTab
        do {
            saved = try readSavedTab(at: tabURL)
        } catch let error as SavedTabError {
            throw error
        } catch {
            throw TabLibraryError.unreadable
        }

        guard replacingUserEdit || !saved.song.isUserEdited else {
            throw TabLibraryError.songWasEdited
        }

        let audioURL = folder.appendingPathComponent(saved.audioFile)
        guard FileManager.default.fileExists(atPath: audioURL.path) else {
            throw TabLibraryError.missingAudio
        }

        var cleanSong = try song.validated()
        let oldArtworkURL = artworkURL(in: folder, song: saved.song)
        var newArtworkURL: URL?

        if let artworkData {
            guard artworkData.count <= SongArtworkLimits.maxBytes else {
                throw TabLibraryError.artworkTooLarge
            }
            let fileName = "artwork-\(UUID().uuidString).jpg"
            let url = folder.appendingPathComponent(fileName)
            do {
                try artworkData.write(to: url, options: .atomic)
            } catch {
                throw TabLibraryError.saveFailed(error.localizedDescription)
            }
            cleanSong.artworkFile = fileName
            newArtworkURL = url
        } else {
            cleanSong.artworkFile = nil
        }

        let updated = saved.replacingSong(cleanSong)
        do {
            let data = try encoder.encode(updated)
            try data.write(to: tabURL, options: .atomic)
        } catch {
            if let newArtworkURL { try? FileManager.default.removeItem(at: newArtworkURL) }
            throw TabLibraryError.saveFailed(error.localizedDescription)
        }

        if let oldArtworkURL, oldArtworkURL != newArtworkURL {
            try? FileManager.default.removeItem(at: oldArtworkURL)
        }

        return LoadedTab(
            saved: updated,
            audioURL: audioURL,
            artworkURL: newArtworkURL
        )
    }

    /// One decode path for listing and opening, so schema policy cannot drift
    /// between the Recent list and an actual open.
    private func readSavedTab(at tabURL: URL) throws -> SavedTab {
        let data = try Data(contentsOf: tabURL)
        return try decoder.decode(SavedTab.self, from: data)
    }

    // MARK: - Deleting

    /// Evicts oldest tabs until both limits are met. `protectedID` keeps the
    /// just-saved tab even if a clock tie or skew puts it at the end of the sort.
    /// A failed delete is reported, rather than silently leaving the library
    /// over its cap.
    private func prune(
        _ summaries: inout [SavedTabSummary],
        unmanagedBytes: Int64,
        protecting protectedID: UUID?
    ) throws {
        // Unreadable folders cannot be evicted safely here. If they alone exceed
        // the cap, leave the readable tabs intact and report the condition.
        guard unmanagedBytes <= TabLibraryLimits.maxBytes else {
            throw TabLibraryError.capNotEnforced
        }
        var total = summaries.reduce(Int64(0)) { $0 + $1.byteCount } + unmanagedBytes
        while summaries.count > TabLibraryLimits.maxTabs || total > TabLibraryLimits.maxBytes {
            guard let oldest = summaries.last(where: { $0.id != protectedID }) else {
                throw TabLibraryError.capNotEnforced
            }
            try delete(oldest.id)
            total -= oldest.byteCount
            summaries.removeAll { $0.id == oldest.id }
        }
    }

    func delete(_ id: UUID) throws {
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            throw TabLibraryError.deleteFailed(error.localizedDescription)
        }
    }

    // MARK: - Backup

    /// Writes every readable tab and its audio into one file. A tab whose
    /// record or audio cannot be read is skipped and counted, never written
    /// half-complete.
    func exportBackup(to directory: URL) throws -> TabBackupExport {
        try ensureRoot()
        let listing = try list()
        var files: [TabBackupFile] = []
        var exported = 0
        var skipped = 0

        for summary in listing.tabs {
            let folder = root.appendingPathComponent(summary.id.uuidString, isDirectory: true)
            let tabURL = folder.appendingPathComponent(Self.tabFileName)
            guard let saved = try? readSavedTab(at: tabURL),
                  isBareFileName(saved.audioFile),
                  saved.audioFile != Self.tabFileName
            else {
                skipped += 1
                continue
            }
            let audioURL = folder.appendingPathComponent(saved.audioFile)
            guard FileManager.default.fileExists(atPath: audioURL.path) else {
                skipped += 1
                continue
            }

            let prefix = "tabs/\(saved.id.uuidString)"
            files.append(TabBackupFile(
                path: "\(prefix)/\(Self.tabFileName)",
                sourceURL: tabURL
            ))
            files.append(TabBackupFile(
                path: "\(prefix)/\(saved.audioFile)",
                sourceURL: audioURL
            ))
            if let artwork = saved.song.artworkFile,
               isBareFileName(artwork),
               artwork != Self.tabFileName,
               artwork != saved.audioFile {
                let artworkURL = folder.appendingPathComponent(artwork)
                if FileManager.default.fileExists(atPath: artworkURL.path) {
                    files.append(TabBackupFile(
                        path: "\(prefix)/\(artwork)",
                        sourceURL: artworkURL
                    ))
                }
            }
            exported += 1
        }

        guard exported > 0 else { throw TabLibraryError.nothingToExport }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let name = "AudioToTab-Backup-\(formatter.string(from: Date())).audiotab"
        let url = directory.appendingPathComponent(name, isDirectory: false)
        try TabBackupArchive.write(files: files, to: url)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? 0
        return TabBackupExport(
            url: url,
            tabCount: exported,
            skippedCount: skipped,
            byteCount: size
        )
    }

    /// Adds the tabs in a backup that are not already here. Existing tabs are
    /// never replaced, and a tab that would break the cap is skipped rather
    /// than evicting something the user already has.
    func importBackup(from url: URL) throws -> TabBackupImport {
        try ensureRoot()
        let members = try TabBackupArchive.members(in: url)

        // A crash during an earlier import leaves a hidden folder. It is not a
        // tab, so remove it before adding more.
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ) {
            for entry in entries where entry.lastPathComponent.hasPrefix(".import-") {
                try? FileManager.default.removeItem(at: entry)
            }
        }

        var groups: [UUID: [String: TabBackupMember]] = [:]
        for member in members {
            let parts = member.path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  parts[0] == "tabs",
                  let id = UUID(uuidString: String(parts[1]))
            else {
                throw TabBackupError.corrupt("The backup has an unexpected file path.")
            }
            groups[id, default: [:]][String(parts[2])] = member
        }

        let current = try list()
        var count = current.tabs.count
        var totalBytes = current.tabs.reduce(Int64(0)) { $0 + $1.byteCount } + current.unmanagedBytes
        var imported = 0
        var skippedExisting = 0
        var skippedFull = 0
        var failed = 0

        for (id, files) in groups.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) {
                skippedExisting += 1
                continue
            }
            guard let tabMember = files[Self.tabFileName] else {
                failed += 1
                continue
            }

            let saved: SavedTab
            do {
                let data = try TabBackupArchive.data(for: tabMember, in: url)
                saved = try decoder.decode(SavedTab.self, from: data)
            } catch {
                failed += 1
                continue
            }
            guard saved.id == id,
                  isBareFileName(saved.audioFile),
                  saved.audioFile != Self.tabFileName,
                  let audioMember = files[saved.audioFile]
            else {
                failed += 1
                continue
            }

            var selected: [String: TabBackupMember] = [
                Self.tabFileName: tabMember,
                saved.audioFile: audioMember,
            ]
            if let artwork = saved.song.artworkFile {
                guard isBareFileName(artwork),
                      artwork != Self.tabFileName,
                      artwork != saved.audioFile
                else {
                    failed += 1
                    continue
                }
                if let artworkMember = files[artwork] {
                    selected[artwork] = artworkMember
                }
            }
            let bytes = selected.values.reduce(Int64(0)) { $0 + Int64($1.length) }
            guard count < TabLibraryLimits.maxTabs,
                  totalBytes + bytes <= TabLibraryLimits.maxBytes
            else {
                skippedFull += 1
                continue
            }

            let temporary = root.appendingPathComponent(".import-\(id.uuidString)", isDirectory: true)
            do {
                try? FileManager.default.removeItem(at: temporary)
                try FileManager.default.createDirectory(
                    at: temporary,
                    withIntermediateDirectories: true
                )
                for (name, member) in selected {
                    try TabBackupArchive.copy(
                        member,
                        from: url,
                        to: temporary.appendingPathComponent(name)
                    )
                }
                try FileManager.default.moveItem(at: temporary, to: folder)
                imported += 1
                count += 1
                totalBytes += bytes
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                failed += 1
            }
        }

        return TabBackupImport(
            imported: imported,
            skippedExisting: skippedExisting,
            skippedFull: skippedFull,
            failed: failed,
            listing: try list()
        )
    }

    private func isBareFileName(_ name: String) -> Bool {
        !name.isEmpty
            && name != "."
            && name != ".."
            && !name.hasPrefix(".")
            && !name.contains("/")
            && !name.contains("\\")
    }

    // MARK: - Helpers

    /// The artwork filename comes from JSON, so it is treated as a bare file name
    /// and never as a path. A malformed record simply loses its cover thumbnail.
    private func artworkURL(in folder: URL, song: SongMetadata) -> URL? {
        guard let name = song.artworkFile,
              !name.isEmpty,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\")) == nil,
              !name.hasPrefix(".") else {
            return nil
        }
        let url = folder.appendingPathComponent(name, isDirectory: false)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func ensureRoot() throws {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { throw TabLibraryError.unreadable }
            return
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw TabLibraryError.saveFailed(error.localizedDescription)
        }
    }

    private func directorySize(_ folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            total += Int64(size)
        }
        return total
    }
}

enum TabLibraryError: LocalizedError {
    case saveFailed(String)
    case deleteFailed(String)
    case missingTab
    case missingAudio
    case unreadable
    case tabTooLarge
    case artworkTooLarge
    case capNotEnforced
    case songWasEdited
    case nothingToExport

    var errorDescription: String? {
        switch self {
        case .saveFailed(let message):
            return "The tab couldn't be saved. \(message)"
        case .deleteFailed(let message):
            return "The saved tab couldn't be deleted. \(message)"
        case .missingTab:
            return "That saved tab is no longer available."
        case .missingAudio:
            return "The saved tab's audio is missing."
        case .unreadable:
            return "The tab library couldn't be read."
        case .tabTooLarge:
            return "This tab is larger than the library's \(TabLibraryLimits.maxMegabytes) MB limit. Try a shorter clip."
        case .artworkTooLarge:
            return "That cover is too large to save."
        case .capNotEnforced:
            return "The tab library is over its limit, but an old tab couldn't be removed. Free some space and reopen the app."
        case .songWasEdited:
            return "These song details were edited by hand, so the match wasn't applied."
        case .nothingToExport:
            return "There are no saved tabs to export yet."
        }
    }
}
