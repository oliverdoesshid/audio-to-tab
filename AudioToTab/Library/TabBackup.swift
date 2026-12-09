import Foundation

/// One file to place in a backup. `path` is relative to the backup root and
/// must stay inside it.
struct TabBackupFile {
    let path: String
    let sourceURL: URL
}

/// One file inside a written backup.
struct TabBackupMember: Equatable {
    let path: String
    let offset: UInt64
    let length: UInt64
    let crc32: UInt32
}

enum TabBackupError: LocalizedError {
    case notABackup
    case unsupportedVersion(Int)
    case corrupt(String)
    case unsafePath(String)
    case tooLarge
    case io(String)

    var errorDescription: String? {
        switch self {
        case .notABackup:
            return "That file is not an Audio to Tab backup."
        case .unsupportedVersion(let version):
            return "That backup uses format \(version), which this build cannot open. Update the app to open it."
        case .corrupt(let detail):
            return "The backup is damaged. \(detail)"
        case .unsafePath(let path):
            return "The backup contains an unsafe path: \(path)"
        case .tooLarge:
            return "The backup is too large to open."
        case .io(let detail):
            return "The backup couldn't be read or written. \(detail)"
        }
    }
}

/// A single-file backup: an 8-byte magic, a big-endian manifest length, a JSON
/// manifest, then the file bytes. Audio is already compressed, so files are
/// stored as they are. Every file carries a CRC-32, checked while it is copied,
/// so a damaged backup cannot restore half a tab.
enum TabBackupArchive {
    static let magic = Data("A2TBK001".utf8)
    static let currentFormat = 1
    static let maxManifestBytes = 4 * 1024 * 1024
    static let maxMetadataBytes = 4 * 1024 * 1024
    static let maxArchiveBytes: Int64 = 600 * 1024 * 1024
    private static let chunkSize = 1 * 1024 * 1024

    private struct Manifest: Codable {
        let format: Int
        let createdAt: Double
        let files: [File]

        struct File: Codable {
            let path: String
            let offset: UInt64
            let length: UInt64
            let crc32: UInt32
        }
    }

    static func write(files: [TabBackupFile], to url: URL) throws -> [TabBackupMember] {
        var seen = Set<String>()
        var prepared: [(file: TabBackupFile, length: UInt64, crc32: UInt32)] = []
        var total: Int64 = 0
        for file in files {
            try validate(path: file.path)
            guard seen.insert(file.path).inserted else {
                throw TabBackupError.corrupt("The backup has two files at \(file.path).")
            }
            let length = try fileSize(file.sourceURL)
            guard length <= UInt64(maxArchiveBytes) else { throw TabBackupError.tooLarge }
            total += Int64(length)
            guard total <= maxArchiveBytes else { throw TabBackupError.tooLarge }
            prepared.append((
                file: file,
                length: length,
                crc32: try checksum(of: file.sourceURL)
            ))
        }

        // The manifest holds the payload offsets, and its own length decides
        // where the payload starts. Encode until the length stops changing; a
        // number in the JSON can change the length, so one pass is not enough.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let createdAt = Date().timeIntervalSince1970
        var manifestData = Data()
        var manifestLength = 0
        var settled = false
        for _ in 0..<8 {
            let payloadStart = UInt64(magic.count + 4 + manifestLength)
            var offset = payloadStart
            var manifestFiles: [Manifest.File] = []
            for item in prepared {
                manifestFiles.append(Manifest.File(
                    path: item.file.path,
                    offset: offset,
                    length: item.length,
                    crc32: item.crc32
                ))
                offset += item.length
            }
            let encoded: Data
            do {
                encoded = try encoder.encode(Manifest(
                    format: currentFormat,
                    createdAt: createdAt,
                    files: manifestFiles
                ))
            } catch {
                throw TabBackupError.io(error.localizedDescription)
            }
            guard encoded.count <= maxManifestBytes else { throw TabBackupError.tooLarge }
            manifestData = encoded
            if encoded.count == manifestLength {
                settled = true
                break
            }
            manifestLength = encoded.count
        }
        guard settled else {
            throw TabBackupError.io("The backup index could not be sized.")
        }

        let temporary = url.appendingPathExtension("tmp")
        try? FileManager.default.removeItem(at: temporary)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw TabBackupError.io("The backup file could not be created.")
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try handle.write(contentsOf: magic)
            try handle.write(contentsOf: uint32Data(UInt32(manifestData.count)))
            try handle.write(contentsOf: manifestData)
            for item in prepared {
                let copied = try append(item.file.sourceURL, to: handle)
                guard copied.length == item.length, copied.crc32 == item.crc32 else {
                    throw TabBackupError.corrupt("A file changed while the backup was written.")
                }
            }
            try handle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if let error = error as? TabBackupError { throw error }
            throw TabBackupError.io(error.localizedDescription)
        }

        do {
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw TabBackupError.io(error.localizedDescription)
        }

        var offset = UInt64(magic.count + 4 + manifestLength)
        var members: [TabBackupMember] = []
        for item in prepared {
            members.append(TabBackupMember(
                path: item.file.path,
                offset: offset,
                length: item.length,
                crc32: item.crc32
            ))
            offset += item.length
        }
        return members
    }

    static func members(in url: URL) throws -> [TabBackupMember] {
        let size = try fileSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let magicData = try readExactly(handle, count: magic.count)
        guard magicData == magic else { throw TabBackupError.notABackup }
        let lengthData = try readExactly(handle, count: 4)
        let manifestLength = Int(uint32(lengthData))
        guard manifestLength > 0, manifestLength <= maxManifestBytes else {
            throw TabBackupError.corrupt("The backup index is not valid.")
        }
        let manifestData = try readExactly(handle, count: manifestLength)
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        } catch {
            throw TabBackupError.corrupt("The backup index could not be read.")
        }
        guard manifest.format == currentFormat else {
            throw TabBackupError.unsupportedVersion(manifest.format)
        }

        let payloadStart = UInt64(magic.count + 4 + manifestLength)
        var seen = Set<String>()
        var members: [TabBackupMember] = []
        for file in manifest.files {
            try validate(path: file.path)
            guard seen.insert(file.path).inserted else {
                throw TabBackupError.corrupt("The backup has two files at \(file.path).")
            }
            guard file.offset >= payloadStart,
                  file.length <= UInt64(maxArchiveBytes),
                  file.offset <= size,
                  file.length <= size - file.offset
            else {
                throw TabBackupError.corrupt("A file in the backup is out of range.")
            }
            members.append(TabBackupMember(
                path: file.path,
                offset: file.offset,
                length: file.length,
                crc32: file.crc32
            ))
        }
        return members
    }

    static func copy(_ member: TabBackupMember, from url: URL, to destination: URL) throws {
        let size = try fileSize(url)
        guard member.offset <= size, member.length <= size - member.offset else {
            throw TabBackupError.corrupt("A file in the backup is out of range.")
        }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        try source.seek(toOffset: member.offset)

        try? FileManager.default.removeItem(at: destination)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw TabBackupError.io("The file could not be created.")
        }
        let output = try FileHandle(forWritingTo: destination)
        var remaining = member.length
        var crc: UInt32 = 0xFFFFFFFF
        do {
            while remaining > 0 {
                let want = Int(min(UInt64(chunkSize), remaining))
                guard let chunk = try source.read(upToCount: want), !chunk.isEmpty else {
                    throw TabBackupError.corrupt("The backup ended early.")
                }
                crc = update(crc, with: chunk)
                try output.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
            try output.synchronize()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: destination)
            if let error = error as? TabBackupError { throw error }
            throw TabBackupError.io(error.localizedDescription)
        }
        try? output.close()
        guard (crc ^ 0xFFFFFFFF) == member.crc32 else {
            try? FileManager.default.removeItem(at: destination)
            throw TabBackupError.corrupt("A file in the backup did not match its checksum.")
        }
    }

    static func data(for member: TabBackupMember, in url: URL) throws -> Data {
        guard member.length <= UInt64(maxMetadataBytes) else { throw TabBackupError.tooLarge }
        let size = try fileSize(url)
        guard member.offset <= size, member.length <= size - member.offset else {
            throw TabBackupError.corrupt("A file in the backup is out of range.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: member.offset)
        guard let data = try handle.read(upToCount: Int(member.length)),
              data.count == Int(member.length)
        else {
            throw TabBackupError.corrupt("The backup ended early.")
        }
        guard checksum(data) == member.crc32 else {
            throw TabBackupError.corrupt("A file in the backup did not match its checksum.")
        }
        return data
    }

    static func validate(path: String) throws {
        guard !path.isEmpty,
              path.utf8.count <= 1_024,
              !path.hasPrefix("/"),
              !path.hasSuffix("/"),
              !path.contains("\\"),
              !path.contains("\0")
        else {
            throw TabBackupError.unsafePath(path)
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw TabBackupError.unsafePath(path)
        }
    }

    // MARK: - Bytes

    private static func append(
        _ sourceURL: URL,
        to handle: FileHandle
    ) throws -> (length: UInt64, crc32: UInt32) {
        let source = try FileHandle(forReadingFrom: sourceURL)
        defer { try? source.close() }
        var length: UInt64 = 0
        var crc: UInt32 = 0xFFFFFFFF
        while let chunk = try source.read(upToCount: chunkSize), !chunk.isEmpty {
            crc = update(crc, with: chunk)
            try handle.write(contentsOf: chunk)
            length += UInt64(chunk.count)
        }
        return (length, crc ^ 0xFFFFFFFF)
    }

    private static func checksum(of url: URL) throws -> UInt32 {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var crc: UInt32 = 0xFFFFFFFF
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            crc = update(crc, with: chunk)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func checksum(_ data: Data) -> UInt32 {
        update(0xFFFFFFFF, with: data) ^ 0xFFFFFFFF
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB88320 : value >> 1
        }
        return value
    }

    private static func update(_ crc: UInt32, with data: Data) -> UInt32 {
        var value = crc
        for byte in data {
            value = (value >> 8) ^ crcTable[Int((value ^ UInt32(byte)) & 0xFF)]
        }
        return value
    }

    private static func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else {
                throw TabBackupError.corrupt("The backup ended early.")
            }
            data.append(chunk)
        }
        return data
    }

    private static func fileSize(_ url: URL) throws -> UInt64 {
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize else {
                throw TabBackupError.io("The file size is unknown.")
            }
            return UInt64(size)
        } catch let error as TabBackupError {
            throw error
        } catch {
            throw TabBackupError.io(error.localizedDescription)
        }
    }

    private static func uint32Data(_ value: UInt32) -> Data {
        var big = value.bigEndian
        return Data(bytes: &big, count: 4)
    }

    private static func uint32(_ data: Data) -> UInt32 {
        data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}
