import AVFoundation
import CoreMedia
import Foundation
import ShazamKit

/// A successful identification, ready to show and save. The artwork is already
/// normalized to the app's JPEG size, and `artworkFile` is assigned later by
/// `TabLibrary` when the tab is written (or corrected) on disk.
struct RecognizedSong: Sendable {
    let metadata: SongMetadata
    let artworkData: Data?
}

enum SongRecognitionError: LocalizedError, Equatable {
    case noAudioTrack
    case audioTooShort
    case signatureFailed(String)
    case catalog(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .noAudioTrack:
            return "The clip has no audio track to identify."
        case .audioTooShort:
            return "Keep at least three seconds of audio so the song can be identified."
        case .signatureFailed(let message):
            return "The song signature couldn't be prepared. \(message)"
        case .catalog(let message):
            return "The Shazam catalog couldn't be reached. \(message)"
        case .timedOut:
            return "Song matching took too long."
        }
    }
}

/// Identifies a clip with ShazamKit, then enriches the match with release data
/// from MusicBrainz and cover art from the Cover Art Archive.
///
/// ShazamKit receives a one-way acoustic signature, never the source file.
/// MusicBrainz receives only the matched title/artist or ISRC. Nothing is sent
/// when the user never finishes a clip or when the device is offline.
enum SongRecognitionService {
    static func identify(audioURL: URL) async throws -> RecognizedSong? {
        try Task.checkCancellation()
        let signature = try await signature(from: audioURL)
        try Task.checkCancellation()

        // A one-shot SHSession match cannot be cancelled (only SHManagedSession
        // offers cancel()), so the caller's deadline races this await instead of
        // relying on it to notice a cancelled task.
        let session = SHSession()
        let result = await session.result(from: signature)
        try Task.checkCancellation()

        switch result {
        case .match(let match):
            guard let item = match.mediaItems.first else { return nil }
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return nil }
            let artist = item.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lookup = await MusicMetadataClient().lookup(
                title: title,
                artist: artist,
                isrc: item.isrc,
                fallbackArtworkURL: item.artworkURL
            )
            return RecognizedSong(metadata: lookup.metadata, artworkData: lookup.artworkData)
        case .noMatch:
            return nil
        case .error(let error, _):
            throw SongRecognitionError.catalog(error.localizedDescription)
        @unknown default:
            return nil
        }
    }

    // MARK: - Shazam signature

    /// Decodes up to twelve seconds from the start of the source to the 44.1 kHz
    /// mono float layout ShazamKit recommends, appending it in chunks instead of
    /// loading a long import into memory.
    private static func signature(from url: URL) async throws -> SHSignature {
        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        )
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw SongRecognitionError.noAudioTrack }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw SongRecognitionError.signatureFailed(error.localizedDescription)
        }
        defer { reader.cancelReading() }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw SongRecognitionError.signatureFailed("This file cannot be read as linear PCM.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw SongRecognitionError.signatureFailed(
                reader.error?.localizedDescription ?? "The audio reader refused to start."
            )
        }

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else {
            throw SongRecognitionError.signatureFailed("The signature audio format is unavailable.")
        }
        let generator = SHSignatureGenerator()
        let maximumFrames = 12 * 44_100
        var appendedFrames = 0

        while appendedFrames < maximumFrames,
              let sampleBuffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let frameCount = byteCount / MemoryLayout<Float>.size
            guard frameCount > 0 else { continue }

            let framesToCopy = min(frameCount, maximumFrames - appendedFrames)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(framesToCopy)
            ), let channel = buffer.floatChannelData?[0] else {
                throw SongRecognitionError.signatureFailed("The audio buffer is unavailable.")
            }
            buffer.frameLength = AVAudioFrameCount(framesToCopy)
            let status = CMBlockBufferCopyDataBytes(
                block,
                atOffset: 0,
                dataLength: framesToCopy * MemoryLayout<Float>.size,
                destination: channel
            )
            guard status == noErr else {
                throw SongRecognitionError.signatureFailed("The audio chunk couldn't be copied.")
            }
            try generator.append(buffer, at: nil)
            appendedFrames += framesToCopy
        }

        if reader.status == .failed {
            throw SongRecognitionError.signatureFailed(
                reader.error?.localizedDescription ?? "The audio reader failed."
            )
        }
        // ShazamKit only produces a useful query from a few seconds of signal.
        guard appendedFrames >= 3 * 44_100 else {
            throw SongRecognitionError.audioTooShort
        }
        return generator.signature()
    }
}

// MARK: - MusicBrainz + Cover Art Archive

private struct SongLookup {
    let metadata: SongMetadata
    let artworkData: Data?
}

private struct MusicMetadataClient {
    private static let userAgent = "AudioToTab/1.0 (https://github.com/oliverdoesshid/audio-to-tab)"
    private static let searchURL = URL(string: "https://musicbrainz.org/ws/2/recording/")!
    private static let coverArtURL = "https://coverartarchive.org/release"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func lookup(
        title: String,
        artist: String?,
        isrc: String?,
        fallbackArtworkURL: URL?
    ) async -> SongLookup {
        var recordings: [MBRecording] = []

        if let isrc, !isrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            recordings = await search(query: "isrc:\(Self.escape(isrc))")
            if recordings.isEmpty {
                // MusicBrainz asks clients to leave at least one second between
                // requests, even when the first query found nothing.
                try? await Task.sleep(nanoseconds: 1_100_000_000)
            }
        }

        if recordings.isEmpty {
            var clauses = ["recording:\"\(Self.escape(title))\""]
            if let artist, !artist.isEmpty {
                clauses.append("artist:\"\(Self.escape(artist))\"")
            }
            // Bootleg live recordings are common and their covers are almost never
            // the one a listener expects. The query filters them server-side and
            // the parser repeats the check in case MusicBrainz returns one anyway.
            clauses.append("status:official")
            clauses.append("-secondarytype:live")
            clauses.append("-secondarytype:compilation")
            recordings = await search(query: clauses.joined(separator: " AND "))
        }

        var candidates = Self.releaseCandidates(from: recordings)
        candidates.sort(by: Self.isBetterRelease)
        let firstReleaseDate = recordings
            .compactMap { SongReleaseDate.normalized($0.firstReleaseDate) }
            .min()

        var metadata = SongMetadata(
            title: title,
            artist: artist?.isEmpty == false ? artist : nil,
            releaseDate: firstReleaseDate,
            source: .shazam
        )

        // Prefer the Cover Art Archive's front image. Try a few pressings because
        // a release can exist without an image; if one has art, use its album and
        // date so the cover and text stay consistent.
        for candidate in candidates.prefix(2) {
            guard let raw = await coverArt(releaseID: candidate.id),
                  let prepared = try? SongArtwork.prepare(raw) else { continue }
            metadata.album = candidate.title
            metadata.releaseDate = candidate.date ?? firstReleaseDate
            return SongLookup(metadata: metadata, artworkData: prepared)
        }

        if let best = candidates.first {
            metadata.album = best.title
            metadata.releaseDate = best.date ?? firstReleaseDate
        }

        // Shazam's own artwork is a useful fallback when the archive has no front
        // image for any of the releases we found.
        if let fallbackArtworkURL,
           let raw = await download(fallbackArtworkURL),
           let prepared = try? SongArtwork.prepare(raw) {
            return SongLookup(metadata: metadata, artworkData: prepared)
        }

        return SongLookup(metadata: metadata, artworkData: nil)
    }

    private func search(query: String) async -> [MBRecording] {
        var components = URLComponents(url: Self.searchURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "100")
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        // The whole stage has to fit inside the caller's 25-second deadline.
        request.timeoutInterval = 6
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return []
            }
            return try JSONDecoder().decode(MBRecordingSearch.self, from: data).recordings
        } catch {
            return []
        }
    }

    private func coverArt(releaseID: String) async -> Data? {
        guard UUID(uuidString: releaseID) != nil,
              let url = URL(string: "\(Self.coverArtURL)/\(releaseID)/front-500") else {
            return nil
        }
        return await download(url)
    }

    private func download(_ url: URL) async -> Data? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/*", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            guard !data.isEmpty, data.count <= SongArtworkLimits.maxSourceBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Parsing and ordering

    private static func releaseCandidates(from recordings: [MBRecording]) -> [MBReleaseCandidate] {
        var seen = Set<String>()
        var candidates: [MBReleaseCandidate] = []

        for recording in recordings {
            for release in recording.releases ?? [] {
                guard !release.id.isEmpty, !seen.contains(release.id) else { continue }
                if let status = release.status, status != "Official" { continue }

                let secondaryTypes = release.releaseGroup?.secondaryTypes ?? []
                if secondaryTypes.contains("Live") || secondaryTypes.contains("Compilation") {
                    continue
                }

                seen.insert(release.id)
                candidates.append(
                    MBReleaseCandidate(
                        id: release.id,
                        title: release.title,
                        date: SongReleaseDate.normalized(release.date),
                        primaryType: release.releaseGroup?.primaryType
                    )
                )
            }
        }
        return candidates
    }

    /// Earlier official releases win. Album pressings edge out singles when the
    /// dates match, which makes the cover and release date line up with what a
    /// listener usually calls the album.
    private static func isBetterRelease(_ lhs: MBReleaseCandidate, _ rhs: MBReleaseCandidate) -> Bool {
        switch (lhs.date, rhs.date) {
        case let (left?, right?):
            if left != right { return left < right }
        case (nil, _?):
            return false
        case (_?, nil):
            return true
        case (nil, nil):
            break
        }

        let leftRank = typeRank(lhs.primaryType)
        let rightRank = typeRank(rhs.primaryType)
        if leftRank != rightRank { return leftRank < rightRank }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }

    private static func typeRank(_ type: String?) -> Int {
        switch type?.lowercased() {
        case "album": return 0
        case "ep": return 1
        case "single": return 2
        default: return 3
        }
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private struct MBReleaseCandidate {
    let id: String
    let title: String
    let date: String?
    let primaryType: String?
}

private struct MBRecordingSearch: Decodable {
    let recordings: [MBRecording]
}

private struct MBRecording: Decodable {
    let title: String
    let firstReleaseDate: String?
    let releases: [MBRelease]?

    private enum CodingKeys: String, CodingKey {
        case title
        case firstReleaseDate = "first-release-date"
        case releases
    }
}

private struct MBRelease: Decodable {
    let id: String
    let title: String
    let date: String?
    let status: String?
    let releaseGroup: MBReleaseGroup?

    private enum CodingKeys: String, CodingKey {
        case id, title, date, status
        case releaseGroup = "release-group"
    }
}

private struct MBReleaseGroup: Decodable {
    let primaryType: String?
    let secondaryTypes: [String]?

    private enum CodingKeys: String, CodingKey {
        case primaryType = "primary-type"
        case secondaryTypes = "secondary-types"
    }
}
