import Foundation

#if SIDELOAD
@main
struct YouTubeExtractorTests {
    private static let link = URL(string: "https://www.youtube.com/watch?v=test")!

    static func main() async {
        do {
            try await successfulDownload()
            try await progressReporting()
            try await cancelledDownload()
            try await cancelledMetadata()
            try await lateCancelledDownload()
            try await lateSuccessfulDownload()
            try await cancelledExitCode()
            try await failedDownload()
            try await failedMetadata()
            print("PASS  YouTube extractor runner, cancellation and cleanup")
        } catch {
            fatalError("YouTube extractor tests failed: \(error)")
        }
    }

    private static func successfulDownload() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = Box<URL?>(nil)
        let runner = FakeRunner(run: { arguments, _ in
            if arguments.contains("-J") { return metadata() }
            let folder = try outputFolder(from: arguments)
            captured.value = folder
            _ = try createAudio(in: folder)
            return YouTubeRunResult(code: 0, stdout: "", errorMessage: nil)
        })

        let download = try await download(with: runner, in: root)
        try expect(download.title == "Test Song", "metadata title was not used")
        try expect(download.sourceURL == Self.link, "the source URL was replaced")
        try expect(download.fileURL.pathExtension == "m4a", "the downloaded extension was lost")
        try expect(FileManager.default.fileExists(atPath: download.fileURL.path),
                   "the downloaded audio is missing")
        try expect(sameFile(captured.value, download.fileURL.deletingLastPathComponent()),
                   "the fake runner did not receive the extractor's folder")
        try expect(
            sameFile(download.fileURL.deletingLastPathComponent().deletingLastPathComponent(), root),
            "the download escaped the test's folder root"
        )
    }

    /// The extractor must forward yt-dlp's progress lines instead of leaving
    /// the download card static. The fake runner emits the same `[download]`
    /// lines the real package does.
    private static func progressReporting() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = FakeRunner(
            run: { arguments, _ in
                if arguments.contains("-J") { return metadata() }
                throw TestFailure("a download without progress used the wrong runner")
            },
            onLine: { arguments, _, onLine in
                let folder = try outputFolder(from: arguments)
                _ = try createAudio(in: folder)
                onLine("[download]   0.0% of 4.00MiB at 1.00MiB/s ETA 00:04", false)
                onLine("[download]  42.5% of 4.00MiB at 1.00MiB/s ETA 00:02", false)
                onLine("[download] 100% of 4.00MiB in 00:04", false)
                return YouTubeRunResult(code: 0, stdout: "", errorMessage: nil)
            }
        )

        let recorder = ProgressRecorder()
        let progress = AudioDownloadProgressReporter { recorder.record($0) }
        let download = try await download(with: runner, in: root, progress: progress)
        defer { try? FileManager.default.removeItem(at: download.fileURL.deletingLastPathComponent()) }

        let updates = recorder.updates
        try expect(
            updates.contains { update in
                guard let fraction = update.fraction else { return false }
                return abs(fraction - 0.425) < 0.0001
            },
            "the extractor discarded yt-dlp's percentage line"
        )
        try expect(
            updates.contains { $0.detail?.contains("42.5%") == true },
            "the extractor discarded yt-dlp's progress detail"
        )
        try expect(
            updates.contains { $0.phase == .finishing && ($0.fraction ?? -1) == 1 },
            "the extractor never reported completion"
        )
    }

    /// Cancellation must reach the blocked runner with the same job id and
    /// release it, rather than only cleaning up after an unrelated signal.
    private static func cancelledDownload() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = CancellationProbe(releaseOnCancel: true)
        let runner = cancellationRunner(probe: probe, result: .code130)
        let task = Task { try await download(with: runner, in: root) }
        try await waitUntil("the extractor never started") { probe.started.value }
        task.cancel()
        try await expectCancellation(task)

        try await waitUntil("the fake runner was never cancelled") { probe.cancelCount > 0 }
        try await waitUntil("the runner did not finish after cancellation") { probe.finished.value }
        try expect(probe.cancelled, "the fake runner did not record cancellation")
        try expect(probe.downloadJobID.value != nil, "the download job had no id")
        try expect(probe.cancelJobID.value == probe.downloadJobID.value,
                   "cancellation used a different job id")
        try expectNoFiles(in: root)
    }

    /// Metadata is the first blocking run too. Cancelling it must remove the
    /// folder before any download starts.
    private static func cancelledMetadata() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = CancellationProbe(releaseOnCancel: true)
        let runner = FakeRunner(
            run: { arguments, jobID in
                guard arguments.contains("-J") else {
                    throw TestFailure("a cancelled metadata run should not download")
                }
                probe.downloadJobID.value = jobID
                probe.started.value = true
                probe.proceed.wait()
                defer { probe.finished.value = true }
                throw CancellationError()
            },
            cancel: { jobID in probe.cancel(jobID: jobID) }
        )
        let task = Task { try await download(with: runner, in: root) }
        try await waitUntil("the metadata run never started") { probe.started.value }
        task.cancel()
        try await expectCancellation(task)

        try await waitUntil("the fake runner was never cancelled") { probe.cancelCount > 0 }
        try await waitUntil("the metadata run did not finish") { probe.finished.value }
        try expect(probe.cancelJobID.value == probe.downloadJobID.value,
                   "metadata cancellation used a different job id")
        try expectNoFiles(in: root)
    }

    /// A runner that ignores cancellation and recreates its output after the
    /// import's catch has already removed the folder must still be cleaned up
    /// when it finally stops.
    private static func lateCancelledDownload() async throws {
        try await lateCleanup(result: .throwCancellation)
    }

    /// Same late-run race, but the runner returns success instead of throwing.
    /// This covers the post-run success cleanup branch too.
    private static func lateSuccessfulDownload() async throws {
        try await lateCleanup(result: .success)
    }

    private static func lateCleanup(result: ReleaseResult) async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let probe = CancellationProbe(releaseOnCancel: false)
        let runner = cancellationRunner(probe: probe, result: result)
        let task = Task { try await download(with: runner, in: root) }
        try await waitUntil("the extractor never started") { probe.started.value }
        task.cancel()
        try await expectCancellation(task)

        try await waitUntil("the fake runner was never cancelled") { probe.cancelCount > 0 }
        guard let folder = probe.folder.value else {
            throw TestFailure("the fake runner did not report its output folder")
        }
        try expect(sameFile(folder.deletingLastPathComponent(), root),
                   "the download escaped the test's folder root")
        try expectNoFiles(in: root)
        try expect(probe.downloadJobID.value != nil, "the download job had no id")
        try expect(probe.cancelJobID.value == probe.downloadJobID.value,
                   "cancellation used a different job id")

        // Release the still-blocked runner. It recreates output, then either
        // throws or succeeds; only the extractor's post-run cleanup can remove
        // this second copy.
        probe.proceed.signal()
        try await waitUntil("the late run never recreated its folder") {
            probe.recreated.value
        }
        try await waitUntil("the late run never finished") { probe.finished.value }
        try await waitUntil("a late run left its recreated folder behind") {
            !FileManager.default.fileExists(atPath: folder.path)
        }
        try expectNoFiles(in: root)
    }

    private static func cancelledExitCode() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = Box<URL?>(nil)
        let runner = FakeRunner(run: { arguments, _ in
            if arguments.contains("-J") { return metadata() }
            let folder = try outputFolder(from: arguments)
            captured.value = folder
            _ = try createAudio(in: folder)
            return YouTubeRunResult(code: 130, stdout: "", errorMessage: nil)
        })

        do {
            _ = try await download(with: runner, in: root)
            throw TestFailure("exit code 130 should become CancellationError")
        } catch is CancellationError {
            // Expected: yt-dlp reports a cancelled job with code 130.
        } catch {
            throw error
        }

        guard let folder = captured.value else {
            throw TestFailure("the fake runner did not report its output folder")
        }
        try expect(sameFile(folder.deletingLastPathComponent(), root),
                   "the download escaped the test's folder root")
        try expectNoFiles(in: root)
    }

    private static func failedDownload() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = Box<URL?>(nil)
        let runner = FakeRunner(run: { arguments, _ in
            if arguments.contains("-J") { return metadata() }
            let folder = try outputFolder(from: arguments)
            captured.value = folder
            _ = try createAudio(in: folder)
            return YouTubeRunResult(
                code: 1,
                stdout: "",
                errorMessage: "ERROR: This video is unavailable.\nTry another link."
            )
        })

        do {
            _ = try await download(with: runner, in: root)
            throw TestFailure("a failed extractor run should throw")
        } catch let error as AudioLinkError {
            try expect(
                error == .youtubeExtractionFailed("This video is unavailable. Try another link."),
                "the extractor error was not cleaned up for display: \(error)"
            )
        }

        guard let folder = captured.value else {
            throw TestFailure("the fake runner did not report its output folder")
        }
        try expect(sameFile(folder.deletingLastPathComponent(), root),
                   "the download escaped the test's folder root")
        try expectNoFiles(in: root)
    }

    /// Metadata is the first run; a failure there must remove the folder before
    /// any download starts.
    private static func failedMetadata() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let runner = FakeRunner(run: { arguments, _ in
            guard arguments.contains("-J") else {
                throw TestFailure("metadata failure should not start a download")
            }
            return YouTubeRunResult(
                code: 1,
                stdout: "",
                errorMessage: "ERROR: This media is unavailable."
            )
        })

        do {
            _ = try await download(with: runner, in: root)
            throw TestFailure("a failed metadata run should throw")
        } catch let error as AudioLinkError {
            try expect(error == .youtubeExtractionFailed("This media is unavailable."),
                       "the metadata error was not cleaned up for display: \(error)")
        }

        try expectNoFiles(in: root)
    }

    // MARK: - Fixtures

    private static func download(
        with runner: any YouTubeRunning,
        in root: URL,
        progress: AudioDownloadProgressReporter? = nil
    ) async throws -> AudioLinkDownload {
        try await YouTubeExtractor.download(
            from: Self.link,
            runner: runner,
            temporaryDirectory: root,
            progress: progress
        )
    }

    private static func cancellationRunner(
        probe: CancellationProbe,
        result: ReleaseResult
    ) -> FakeRunner {
        FakeRunner(
            run: { arguments, jobID in
                if arguments.contains("-J") { return metadata() }
                probe.downloadJobID.value = jobID
                let folder = try outputFolder(from: arguments)
                probe.folder.value = folder
                _ = try createAudio(in: folder)
                probe.started.value = true
                probe.proceed.wait()
                defer { probe.finished.value = true }

                switch result {
                case .code130:
                    return YouTubeRunResult(code: 130, stdout: "", errorMessage: nil)
                case .throwCancellation:
                    _ = try createAudio(in: folder)
                    probe.recreated.value = true
                    throw CancellationError()
                case .success:
                    _ = try createAudio(in: folder)
                    probe.recreated.value = true
                    return YouTubeRunResult(code: 0, stdout: "", errorMessage: nil)
                }
            },
            cancel: { jobID in probe.cancel(jobID: jobID) }
        )
    }

    private static func expectCancellation(
        _ task: Task<AudioLinkDownload, Error>
    ) async throws {
        do {
            _ = try await task.value
            throw TestFailure("a cancelled download should throw CancellationError")
        } catch is CancellationError {
            // Expected: the import was cancelled.
        }
    }

    private static func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("youtube-extractor-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private static func expectNoFiles(in root: URL) throws {
        let contents = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        try expect(contents.isEmpty,
                   "the extractor left \(contents.map(\.lastPathComponent).joined(separator: ", ")) behind")
    }

    private static func metadata() -> YouTubeRunResult {
        YouTubeRunResult(
            code: 0,
            stdout: #"{"title":"Test Song","duration":12.5}"#,
            errorMessage: nil
        )
    }

    private static func outputFolder(from arguments: [String]) throws -> URL {
        guard let index = arguments.firstIndex(of: "-o"),
              arguments.indices.contains(index + 1)
        else {
            throw TestFailure("the download run had no -o template")
        }
        return URL(fileURLWithPath: arguments[index + 1]).deletingLastPathComponent()
    }

    @discardableResult
    private static func createAudio(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("audio.m4a")
        try Data(repeating: 0, count: 16).write(to: file)
        return file
    }

    private static func waitUntil(
        _ message: String,
        condition: @escaping @Sendable () -> Bool
    ) async throws {
        // Ten seconds leaves room for a loaded CI runner without hiding a
        // genuinely stuck cancellation handshake.
        for _ in 0..<1_000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw TestFailure(message)
    }

    /// macOS reports the temporary directory as /var/... while directory
    /// enumeration can hand back /private/var/..., and a directory URL may
    /// carry a trailing slash. Compare resolved file paths so those
    /// representations cannot fail an otherwise-correct folder.
    private static func sameFile(_ lhs: URL?, _ rhs: URL) -> Bool {
        guard let lhs else { return false }
        return lhs.resolvingSymlinksInPath().standardizedFileURL.path
            == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message) }
    }
}

private enum ReleaseResult: Sendable {
    case code130
    case throwCancellation
    case success
}

/// A test double for the package. The closures let each case control the
/// metadata result, the downloaded file and the cancellation handshake.
private final class FakeRunner: YouTubeRunning, @unchecked Sendable {
    private let runBody: @Sendable ([String], String) throws -> YouTubeRunResult
    private let onLineBody: (@Sendable ([String], String, @Sendable (String, Bool) -> Void) throws -> YouTubeRunResult)?
    private let cancelBody: @Sendable (String) -> Void

    init(
        run: @escaping @Sendable ([String], String) throws -> YouTubeRunResult,
        onLine: (@Sendable ([String], String, @Sendable (String, Bool) -> Void) throws -> YouTubeRunResult)? = nil,
        cancel: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.runBody = run
        self.onLineBody = onLine
        self.cancelBody = cancel
    }

    func run(_ arguments: [String], jobID: String) throws -> YouTubeRunResult {
        try runBody(arguments, jobID)
    }

    func run(
        _ arguments: [String],
        jobID: String,
        onLine: @escaping @Sendable (String, Bool) -> Void
    ) throws -> YouTubeRunResult {
        if let onLineBody {
            return try onLineBody(arguments, jobID, onLine)
        }
        return try runBody(arguments, jobID)
    }

    func cancel(jobID: String) {
        cancelBody(jobID)
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [AudioDownloadProgress] = []

    func record(_ progress: AudioDownloadProgress) {
        lock.lock()
        storage.append(progress)
        lock.unlock()
    }

    var updates: [AudioDownloadProgress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Thread-safe box for values handed between the fake runner and the test.
private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

private final class CancellationProbe: @unchecked Sendable {
    let folder = Box<URL?>(nil)
    let started = Box(false)
    let finished = Box(false)
    let recreated = Box(false)
    let downloadJobID = Box<String?>(nil)
    let cancelJobID = Box<String?>(nil)
    /// Released by the test for a late run, or by cancel for a normal one.
    let proceed = DispatchSemaphore(value: 0)

    private let releaseOnCancel: Bool
    private let lock = NSLock()
    private var wasCancelled = false
    private var cancels = 0

    init(releaseOnCancel: Bool) {
        self.releaseOnCancel = releaseOnCancel
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wasCancelled
    }

    var cancelCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancels
    }

    func cancel(jobID: String) {
        lock.lock()
        wasCancelled = true
        cancels += 1
        cancelJobID.value = jobID
        lock.unlock()
        // A normal runner stops promptly. The late-run case deliberately keeps
        // blocking so the test can recreate output after the import cleans up.
        if releaseOnCancel { proceed.signal() }
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var description: String { message }
}
#endif
