import Foundation

#if SIDELOAD
import YTDLP

/// A completed extractor invocation, independent of the package's concrete
/// output type so the cleanup and cancellation code can be tested with a fake.
struct YouTubeRunResult: Sendable {
    var code: Int32
    var stdout: String
    var errorMessage: String?
}

/// The narrow part of YTDLP the extractor uses. Production supplies
/// `YTDLPRunner`; tests inject a fake, avoiding embedded Python entirely.
protocol YouTubeRunning: Sendable {
    func run(_ arguments: [String], jobID: String) throws -> YouTubeRunResult
    func run(
        _ arguments: [String],
        jobID: String,
        onLine: @escaping @Sendable (String, Bool) -> Void
    ) throws -> YouTubeRunResult
    func cancel(jobID: String)
}

extension YouTubeRunning {
    /// Fakes that do not emit lines keep the original two-argument entry point.
    func run(
        _ arguments: [String],
        jobID: String,
        onLine: @escaping @Sendable (String, Bool) -> Void
    ) throws -> YouTubeRunResult {
        _ = onLine
        return try run(arguments, jobID: jobID)
    }
}

/// The production adapter. Keeping package types here means the extractor's
/// task and cleanup logic does not depend on YTDLP itself.
struct YTDLPRunner: YouTubeRunning {
    func run(_ arguments: [String], jobID: String) throws -> YouTubeRunResult {
        try run(arguments, jobID: jobID, onLine: { _, _ in })
    }

    func run(
        _ arguments: [String],
        jobID: String,
        onLine: @escaping @Sendable (String, Bool) -> Void
    ) throws -> YouTubeRunResult {
        let output = try YTDLP.shared.run(arguments, id: jobID) { line, isError in
            onLine(line, isError)
        }
        return YouTubeRunResult(
            code: output.code,
            stdout: output.stdout,
            errorMessage: output.errorMessage
        )
    }

    func cancel(jobID: String) {
        YTDLP.shared.cancel(id: jobID)
    }
}

/// The sideload-only yt-dlp path. The normal app target does not compile this
/// file's body and does not link the Python/yt-dlp package, so an App Store build
/// never contains an extractor. The download runs in-process on the embedded
/// Python bundled by ytdlp-apple; no separate helper or ffmpeg is required.
///
/// yt-dlp supports many media sites, but this wrapper is deliberately only
/// reached for the hosts in `AudioLinkImporter.usesEmbeddedExtractor(for:)`.
enum YouTubeExtractor {
    static func download(
        from link: URL,
        runner: any YouTubeRunning = YTDLPRunner(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        progress: AudioDownloadProgressReporter? = nil
    ) async throws -> AudioLinkDownload {
        let jobID = UUID().uuidString
        let folder = temporaryDirectory
            .appendingPathComponent("audio-link-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            progress?.report(AudioDownloadProgress(detail: "Reading media details…"))
            let info = try await metadata(for: link, jobID: jobID, runner: runner)
            if (info["is_live"] as? Bool) == true
                || (info["live_status"] as? String) == "is_live" {
                throw AudioLinkError.liveStream
            }
            if let duration = info["duration"] as? Double,
               duration > AudioAcquirer.maximumDuration + 1 {
                throw AudioInputError.tooLong(duration)
            }

            let template = folder.appendingPathComponent("audio.%(ext)s").path
            progress?.report(AudioDownloadProgress(detail: "Preparing the audio…"))
            let result = try await run([
                "--no-playlist",
                "--no-warnings",
                "--newline",
                "--no-part",
                "--max-filesize", String(AudioLinkImporter.maximumDownloadBytes),
                // One format only, so yt-dlp never calls ffmpeg to merge. m4a
                // and muxed mp4 cover YouTube; the mp3 audio-only fallback
                // covers SoundCloud and Bandcamp, whose files are progressive
                // mp3. A format AVFoundation cannot decode is rejected below.
                "-f", "bestaudio[ext=m4a]/bestaudio[ext=mp3]/bestaudio[ext=mp4]/best[ext=mp4]/best[ext=mp3]",
                "-o", template,
                link.absoluteString
            ], jobID: jobID, runner: runner, onLine: { line, isError in
                guard !isError,
                      let update = Self.progressUpdate(from: line)
                else { return }
                progress?.report(update)
            }, cleanupIfCancelled: {
                try? FileManager.default.removeItem(at: folder)
            })

            if result.code == 130 { throw CancellationError() }
            guard result.code == 0 else {
                throw AudioLinkError.youtubeExtractionFailed(
                    failureReason(result, fallback: "The extractor returned an error.")
                )
            }

            let files = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            )
            guard let audio = files.first(where: {
                $0.lastPathComponent.hasPrefix("audio.")
                    && $0.pathExtension.lowercased() != "part"
            }) else {
                throw AudioLinkError.youtubeExtractionFailed("The extractor returned no audio file.")
            }

            let size = (try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size > 0 else {
                throw AudioLinkError.youtubeExtractionFailed("The downloaded audio file is empty.")
            }
            guard Int64(size) <= AudioLinkImporter.maximumDownloadBytes else {
                throw AudioLinkError.tooLarge
            }

            let supported = Set(["m4a", "mp4", "aac", "mp3", "wav", "aiff", "flac", "caf"])
            guard supported.contains(audio.pathExtension.lowercased()) else {
                throw AudioLinkError.unsupportedResponse(
                    "a media format this build can't decode"
                )
            }

            let title = (info["title"] as? String)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : String($0.prefix(AudioLinkImporter.maximumTitleCharacters)) }
                ?? "Linked audio"
            progress?.report(AudioDownloadProgress(
                phase: .finishing,
                fraction: 1,
                detail: "Download complete"
            ))
            return AudioLinkDownload(fileURL: audio, title: title, sourceURL: link)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: folder)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func metadata(
        for link: URL,
        jobID: String,
        runner: any YouTubeRunning
    ) async throws -> [String: Any] {
        let result = try await run(
            ["-J", "--no-playlist", "--no-warnings", link.absoluteString],
            jobID: jobID,
            runner: runner
        )
        if result.code == 130 { throw CancellationError() }
        guard result.code == 0 else {
            throw AudioLinkError.youtubeExtractionFailed(
                failureReason(result, fallback: "The extractor could not read that media page.")
            )
        }
        guard let start = result.stdout.firstIndex(of: "{"),
              let end = result.stdout.lastIndex(of: "}"),
              start <= end,
              let data = String(result.stdout[start...end]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw AudioLinkError.youtubeExtractionFailed("The extractor returned no media details.")
        }
        return object
    }

    /// yt-dlp puts the useful part of a failure after "ERROR:" and can follow
    /// it with multi-line hints. The import card shows one short sentence, not
    /// the log, so the error is unwrapped, flattened and capped here.
    private static func failureReason(_ result: YouTubeRunResult, fallback: String) -> String {
        var text = result.errorMessage ?? fallback
        if let marker = text.range(of: "ERROR:") {
            text = String(text[marker.upperBound...])
        }
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return fallback }
        return collapsed.count <= 240 ? collapsed : String(collapsed.prefix(240)) + "…"
    }

    /// yt-dlp's `[download]` lines carry a percentage when a size is known.
    /// Keeping the rest of the line as the detail gives the card speed and ETA
    /// without another parser for every yt-dlp version.
    private static func progressUpdate(from line: String) -> AudioDownloadProgress? {
        guard line.contains("[download]") else { return nil }
        let cleaned = line
            .replacingOccurrences(of: "[download]", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }

        let detail = String(cleaned.prefix(120))
        guard let beforePercent = line.split(separator: "%").first,
              let token = beforePercent.split(whereSeparator: \.isWhitespace).last,
              let percent = Double(token)
        else {
            return AudioDownloadProgress(phase: .transferring, detail: detail)
        }
        return AudioDownloadProgress(
            phase: .transferring,
            fraction: percent / 100,
            detail: detail
        )
    }

    /// Runs a blocking extractor job off the main thread. The runner's job id
    /// lets the package stop the Python work when the Swift task is cancelled,
    /// and `cleanupIfCancelled` removes output a late run may have recreated.
    /// The continuation is guarded so a late completion cannot resume it twice.
    private static func run(
        _ arguments: [String],
        jobID: String,
        runner: any YouTubeRunning,
        onLine: (@Sendable (String, Bool) -> Void)? = nil,
        cleanupIfCancelled: @escaping @Sendable () -> Void = {}
    ) async throws -> YouTubeRunResult {
        let pending = PendingRun()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<YouTubeRunResult, Error>) in
                pending.install(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    guard pending.beginRun() else { return }
                    do {
                        let output: YouTubeRunResult
                        if let onLine {
                            output = try runner.run(arguments, jobID: jobID, onLine: onLine)
                        } else {
                            output = try runner.run(arguments, jobID: jobID)
                        }
                        // The import may have removed its folder while this
                        // blocking job was still running; a late job can
                        // recreate the directory, so clean once it has stopped.
                        if pending.isCancelled { cleanupIfCancelled() }
                        pending.finish(.success(output))
                    } catch is CancellationError {
                        if pending.isCancelled { cleanupIfCancelled() }
                        pending.finish(.failure(CancellationError()))
                    } catch {
                        if pending.isCancelled { cleanupIfCancelled() }
                        pending.finish(.failure(AudioLinkError.youtubeExtractionFailed(
                            String(describing: error)
                        )))
                    }
                }
            }
        }, onCancel: {
            pending.cancel()
            cancelRunnerJob(jobID, runner: runner)
        })
    }

    /// Asks the runner to stop the job. The package can only stop a job Python
    /// has registered, and the first run also spends about a second starting
    /// Python, so a cancel that lands just before the call is retried briefly.
    /// Every import has its own job id, so a late retry can only stop this
    /// import's work, never a newer one.
    private static func cancelRunnerJob(_ jobID: String, runner: any YouTubeRunning) {
        runner.cancel(jobID: jobID)
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.25)
                runner.cancel(jobID: jobID)
            }
        }
    }
}

/// A one-shot continuation around a blocking extractor run. Access is
/// serialized so cancellation and runner completion can race without
/// double-resuming.
private final class PendingRun: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<YouTubeRunResult, Error>?
    private var cancelled = false

    func install(_ continuation: CheckedContinuation<YouTubeRunResult, Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    /// Claims the job before the blocking call starts. A cancellation that
    /// already resumed the continuation (or arrived before `install`) makes
    /// this false, so a cancelled import never starts another extractor run.
    func beginRun() -> Bool {
        lock.lock()
        let canRun = !cancelled
        lock.unlock()
        return canRun
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(throwing: CancellationError())
    }

    func finish(_ result: Result<YouTubeRunResult, Error>) {
        lock.lock()
        guard let continuation, !cancelled else {
            lock.unlock()
            return
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}
#endif
