import Foundation

/// The hand-off point between the share extension and the app: a folder inside the
/// App Group container, which is the only place both targets can read and write.
///
/// The extension parks a copy of the file here and then asks iOS to open the app.
/// Opening is best effort — if iOS refuses, the file is still waiting, and the app
/// collects it the next time it becomes active. Either way a shared track is
/// transcribed exactly once, because taking it removes it from the inbox.
///
/// This file is compiled into both targets, so keep it free of UIKit.
enum ShareInbox {
    /// Must match `group.com.oliverdoesshid.audiototab` in Config/*.entitlements.
    static let appGroup = "group.com.oliverdoesshid.audiototab"
    private static let folderName = "Inbox"

    private static func directory(creating: Bool) -> URL? {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroup
        ) else { return nil }

        let folder = container.appendingPathComponent(folderName, isDirectory: true)
        if creating, !FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder
    }

    /// Extension side: copy `source` in under a unique name, because the URL a
    /// document provider hands out is only valid for the length of that call.
    @discardableResult
    static func deliver(_ source: URL) throws -> URL {
        guard let folder = directory(creating: true) else { throw ShareInboxError.noContainer }
        let suffix = source.pathExtension.isEmpty ? "audio" : source.pathExtension
        let destination = folder.appendingPathComponent("\(UUID().uuidString).\(suffix)")
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }

    /// App side: move the newest hand-off into the app's own temporary directory
    /// and clear the inbox, so nothing is transcribed twice.
    static func takePendingFile() -> URL? {
        guard let folder = directory(creating: false),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              !names.isEmpty
        else { return nil }

        let ranked = names
            .map { folder.appendingPathComponent($0) }
            .map { url -> (url: URL, modified: Date) in
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                return (url, values?.contentModificationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }

        guard let newest = ranked.first?.url else { return nil }
        // Anything older is a share that never finished opening the app.
        for leftover in ranked.dropFirst() {
            try? FileManager.default.removeItem(at: leftover.url)
        }

        let suffix = newest.pathExtension.isEmpty ? "audio" : newest.pathExtension
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString).\(suffix)")

        do {
            try FileManager.default.moveItem(at: newest, to: destination)
        } catch {
            // The group container and the app's temporary directory are different
            // sandboxes on some iOS versions, so a move can be refused.
            try? FileManager.default.copyItem(at: newest, to: destination)
            try? FileManager.default.removeItem(at: newest)
        }
        return FileManager.default.fileExists(atPath: destination.path) ? destination : nil
    }
}

enum ShareInboxError: LocalizedError {
    case noContainer

    var errorDescription: String? {
        "The shared container isn't available. Both targets need the App Group entitlement."
    }
}
