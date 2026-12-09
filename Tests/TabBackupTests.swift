import Foundation

@main
struct TabBackupTests {
    static func main() {
        do {
            try run()
            print("PASS  tab backup archive: round trip, checksum, paths and truncation")
        } catch {
            fatalError("Tab backup tests failed: \(error)")
        }
    }

    private static func run() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TabBackupTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let tabID = UUID()
        let tab = Data("{\"schemaVersion\":3,\"id\":\"\(tabID.uuidString)\"}".utf8)
        let audio = Data((0..<5_000).map { UInt8($0 % 251) })
        let artwork = Data("cover".utf8)
        let tabURL = root.appendingPathComponent("tab.json")
        let audioURL = root.appendingPathComponent("audio.m4a")
        let artworkURL = root.appendingPathComponent("artwork.jpg")
        try tab.write(to: tabURL)
        try audio.write(to: audioURL)
        try artwork.write(to: artworkURL)

        let files = [
            TabBackupFile(path: "tabs/\(tabID.uuidString)/tab.json", sourceURL: tabURL),
            TabBackupFile(path: "tabs/\(tabID.uuidString)/audio.m4a", sourceURL: audioURL),
            TabBackupFile(path: "tabs/\(tabID.uuidString)/artwork.jpg", sourceURL: artworkURL),
        ]
        let archive = root.appendingPathComponent("backup.audiotab")
        let written = try TabBackupArchive.write(files: files, to: archive)
        try expect(written.count == 3, "three files must be written")
        let read = try TabBackupArchive.members(in: archive)
        try expect(read == written, "the manifest must round-trip")

        for member in read {
            let destination = root.appendingPathComponent("out-\(UUID().uuidString)")
            try TabBackupArchive.copy(member, from: archive, to: destination)
            let source = try require(files.first { $0.path == member.path }, "missing source")
            try expect(
                try Data(contentsOf: destination) == Data(contentsOf: source.sourceURL),
                "\(member.path) must copy byte for byte"
            )
        }

        let tabMember = try require(
            read.first { $0.path.hasSuffix("/tab.json") },
            "missing tab member"
        )
        try expect(
            try TabBackupArchive.data(for: tabMember, in: archive) == tab,
            "the metadata must read back"
        )

        // A changed payload must fail its checksum.
        var damaged = try Data(contentsOf: archive)
        damaged[Int(tabMember.offset)] ^= 0xFF
        try damaged.write(to: archive)
        var checksumFailed = false
        do {
            try TabBackupArchive.copy(
                tabMember,
                from: archive,
                to: root.appendingPathComponent("bad")
            )
        } catch {
            checksumFailed = true
        }
        try expect(checksumFailed, "a changed payload must fail its checksum")

        // A file that is not a backup must be rejected.
        let notBackup = root.appendingPathComponent("not-a-backup.audiotab")
        try Data("not a backup".utf8).write(to: notBackup)
        var magicFailed = false
        do {
            _ = try TabBackupArchive.members(in: notBackup)
        } catch {
            magicFailed = true
        }
        try expect(magicFailed, "a file without the magic must be rejected")

        // A path that leaves the backup root must be rejected.
        var unsafeFailed = false
        do {
            _ = try TabBackupArchive.write(
                files: [TabBackupFile(path: "../escape", sourceURL: tabURL)],
                to: root.appendingPathComponent("unsafe.audiotab")
            )
        } catch {
            unsafeFailed = true
        }
        try expect(unsafeFailed, "a path outside the backup must be rejected")

        // Two files at one path must be rejected.
        var duplicateFailed = false
        do {
            _ = try TabBackupArchive.write(
                files: [
                    TabBackupFile(path: "tabs/one/tab.json", sourceURL: tabURL),
                    TabBackupFile(path: "tabs/one/tab.json", sourceURL: audioURL),
                ],
                to: root.appendingPathComponent("duplicate.audiotab")
            )
        } catch {
            duplicateFailed = true
        }
        try expect(duplicateFailed, "a duplicate path must be rejected")

        // A truncated archive must be rejected.
        let validURL = root.appendingPathComponent("valid.audiotab")
        let valid = try TabBackupArchive.write(files: files, to: validURL)
        var bytes = try Data(contentsOf: validURL)
        bytes.removeLast(8)
        let truncated = root.appendingPathComponent("truncated.audiotab")
        try bytes.write(to: truncated)
        var truncatedFailed = false
        do {
            _ = try TabBackupArchive.members(in: truncated)
        } catch {
            truncatedFailed = true
        }
        try expect(truncatedFailed, "a truncated archive must be rejected")
        try expect(valid.count == 3, "the valid archive must still have three files")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw TestFailure(message)
        }
    }

    private static func require<T>(_ value: T?, _ message: String) throws -> T {
        guard let value else {
            throw TestFailure(message)
        }
        return value
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String

        init(_ message: String) {
            self.message = message
        }

        var description: String { message }
    }
}
