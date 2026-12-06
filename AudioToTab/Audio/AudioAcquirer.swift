import AVFoundation
import CoreMedia
import Foundation

enum AudioInputError: LocalizedError {
    case noAudioTrack
    case decodeFailed(String)
    case tooShort
    case tooLong(Double)
    case silent

    var errorDescription: String? {
        switch self {
        case .noAudioTrack:
            return "No audio track was found in that file."
        case .decodeFailed(let reason):
            return "The audio couldn't be decoded. \(reason)"
        case .tooShort:
            return "That clip is shorter than 1.5 seconds — there's not enough to transcribe."
        case .tooLong(let seconds):
            return "That file is \(Int(seconds / 60)) minutes long. Keep it under 8 minutes so transcription stays fast on-device."
        case .silent:
            return "That audio is silent, so there's nothing to transcribe."
        }
    }
}

struct AcquiredAudio: Sendable {
    var audio: MonoAudio
    var title: String
    /// The file the samples came from, kept so the result screen can play the
    /// original alongside the tab. Imported files are already copied into the
    /// app's temporary directory before acquisition.
    var sourceURL: URL
}

/// Turns an imported audio file into 22.05 kHz mono float samples, which is the
/// only format the transcription model accepts.
enum AudioAcquirer {
    static let targetSampleRate: Double = 22_050
    static let maximumDuration: Double = 8 * 60

    static func acquire(fromFile url: URL) async throws -> AcquiredAudio {
        var audio = try await decode(url: url)
        audio.samples = Array(audio.samples.prefix(Int(maximumDuration * targetSampleRate)))
        return AcquiredAudio(audio: audio, title: title(from: url), sourceURL: url)
    }

    private static func title(from url: URL) -> String {
        let cleaned = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled audio" : cleaned
    }

    // MARK: - Decoding

    /// Decodes any AVFoundation-readable container to mono Float32 at `targetSampleRate`.
    /// AVAssetReader performs the channel downmix and sample-rate conversion natively.
    static func decode(url: URL) async throws -> MonoAudio {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw AudioInputError.noAudioTrack }

        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0 else {
            throw AudioInputError.decodeFailed("The file reports no usable duration.")
        }
        guard seconds >= 1.5 else { throw AudioInputError.tooShort }
        guard seconds <= maximumDuration + 1 else { throw AudioInputError.tooLong(seconds) }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw AudioInputError.decodeFailed("This container can't be read as linear PCM.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw AudioInputError.decodeFailed(reader.error?.localizedDescription ?? "The reader refused to start.")
        }

        var samples: [Float] = []
        samples.reserveCapacity(Int(seconds * targetSampleRate))
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            guard byteCount >= MemoryLayout<Float>.size else { continue }
            var chunk = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: base)
            }
            samples.append(contentsOf: chunk)
        }

        if reader.status == .failed {
            throw AudioInputError.decodeFailed(reader.error?.localizedDescription ?? "Unknown decoding error.")
        }

        guard !samples.isEmpty else { throw AudioInputError.noAudioTrack }

        let audio = MonoAudio(samples: samples, sampleRate: targetSampleRate)
        guard audio.peakLevel > 0.0005 else { throw AudioInputError.silent }
        return audio
    }
}
