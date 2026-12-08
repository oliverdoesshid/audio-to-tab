import Foundation

enum AudioLinkError: LocalizedError, Equatable {
    case invalidLink
    case insecureLink
    case youtubeNeedsResolver
    case youtubeExtractionFailed(String)
    case liveStream
    case pageHasNoAudio
    case unsupportedResponse(String)
    case tooLarge
    case httpFailure(Int)
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "Enter a full https:// link."
        case .insecureLink:
            return "Use an https:// link so the download is encrypted."
        case .youtubeNeedsResolver:
            return "YouTube watch links don't expose an audio file. Paste a direct audio link, or enter an HTTPS resolver in the optional resolver field."
        case .youtubeExtractionFailed(let reason):
            return "That media page couldn't be read. \(reason)"
        case .liveStream:
            return "Live streams can't be imported. Try a finished recording."
        case .pageHasNoAudio:
            return "That page doesn't expose a downloadable audio file. Try a direct audio link."
        case .unsupportedResponse(let type):
            return "That link returned \(type), not an audio file."
        case .tooLarge:
            return "That audio is larger than 128 MB. Try a shorter clip."
        case .httpFailure(let code):
            return "The host refused the download (HTTP \(code))."
        case .downloadFailed(let reason):
            return "The link couldn't be downloaded. \(reason)"
        }
    }
}

/// The file a link produced, before it is decoded for the model.
struct AudioLinkDownload: Sendable {
    let fileURL: URL
    let title: String
    let sourceURL: URL
}

/// The app's external import command. Shortcuts (or another app) can open a
/// web link through the normal app or the personal Sideload build without
/// going through the share extension or its App Group inbox.
enum AudioImportURL {
    static let normalScheme = "audiototab"
    static let sideloadScheme = "audiototabsideload"
    static let importHost = "import"
    static let shareHost = "share"

    private static let schemes: Set<String> = [normalScheme, sideloadScheme]

    /// One parse of an incoming URL. Keeping file handling in the same result
    /// makes the app a single switch and stops a malformed import command from
    /// falling through to the App Group inbox.
    enum Route: Equatable {
        case file
        case link(String)
        /// An `import` command that cannot be read. It still owns the launch, so
        /// an older share must not run behind it.
        case invalidCommand
        /// The share extension's callback (`audiototab://share`), which asks
        /// the app to collect the inbox it just filled.
        case shareRequest
        case notAnImport
    }

    static func route(for url: URL) -> Route {
        if url.isFileURL { return .file }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              schemes.contains(scheme),
              let host = components.host?.lowercased()
        else { return .notAnImport }
        let isRoot = components.path.isEmpty || components.path == "/"
        if host == shareHost {
            // Only the extension's root callback belongs to the inbox path;
            // anything deeper is not an app command and leaves the inbox alone.
            return isRoot ? .shareRequest : .notAnImport
        }
        guard host == importHost else { return .notAnImport }
        guard isRoot else { return .invalidCommand }

        // Read the raw query after `url=` rather than URLComponents' parsed
        // items: an unescaped `&` inside a nested link must stay part of that
        // link instead of becoming a second, silently ignored query item.
        guard components.fragment == nil,
              let rawQuery = components.percentEncodedQuery,
              let separator = rawQuery.firstIndex(of: "=")
        else { return .invalidCommand }
        guard String(rawQuery[..<separator]).caseInsensitiveCompare("url") == .orderedSame
        else { return .invalidCommand }
        let rawValue = String(rawQuery[rawQuery.index(after: separator)...])
        guard let value = rawValue.removingPercentEncoding else { return .invalidCommand }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? .invalidCommand : .link(trimmed)
    }
}

/// One update from either downloader. `fraction` is nil while the size is
/// unknown, so the card can show an indeterminate bar instead of inventing a
/// percentage. `phase` separates preparation, the byte transfer and completion;
/// `transferID` starts a fresh bar when a page hands off to its audio file.
struct AudioDownloadProgress: Sendable, Equatable {
    enum Phase: Int, Sendable, Equatable {
        case preparing = 0
        case transferring = 1
        case finishing = 2
    }

    let phase: Phase
    let fraction: Double?
    let detail: String?
    /// A monotonically increasing id for one download. A page fetch and the
    /// audio file it points at are separate transfers, so the audio bar starts
    /// fresh instead of inheriting the page's percentage.
    let transferID: Int

    init(
        phase: Phase = .preparing,
        fraction: Double? = nil,
        detail: String? = nil,
        transferID: Int = 0
    ) {
        self.phase = phase
        self.fraction = fraction.map { min(max($0, 0), 1) }
        self.detail = detail
        self.transferID = transferID
    }

    /// Turns URLSession's byte counts into the same value the extractor emits.
    static func transfer(
        written: Int64,
        expected: Int64,
        transferID: Int = 0
    ) -> AudioDownloadProgress {
        let writtenText = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
        guard expected > 0 else {
            return AudioDownloadProgress(
                phase: .transferring,
                detail: written > 0 ? "\(writtenText) downloaded" : "Waiting for data…",
                transferID: transferID
            )
        }
        let expectedText = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
        return AudioDownloadProgress(
            phase: .transferring,
            fraction: Double(written) / Double(expected),
            detail: "\(writtenText) of \(expectedText)",
            transferID: transferID
        )
    }
}

/// A sendable callback for download progress. The importer and extractor run
/// their work off the main actor, so the receiver owns the hop back to the UI.
final class AudioDownloadProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (AudioDownloadProgress) -> Void
    private var latest: AudioDownloadProgress?

    init(_ handler: @escaping @Sendable (AudioDownloadProgress) -> Void) {
        self.handler = handler
    }

    func report(_ progress: AudioDownloadProgress) {
        lock.lock()
        latest = progress
        lock.unlock()
        handler(progress)
    }

    /// The last update is kept so the import can apply it synchronously after
    /// the downloaded file is ready, instead of losing 100% to a queued UI hop.
    var latestUpdate: AudioDownloadProgress? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }
}

/// Resolves a public web link to one local audio file.
///
/// A direct link is downloaded as-is. An HTML page is searched for an
/// `og:audio`/`twitter:player:stream` meta tag or an `<audio>`/`<source>` URL,
/// then that file is downloaded. Everything is capped before decoding, and the
/// caller owns the returned temporary file.
///
/// YouTube watch pages are deliberately not scraped. They do not expose a
/// playable audio file, and a resolver is only used when the app has one from
/// the link sheet or Info.plist (`AudioLinkResolverURL`). The resolver
/// receives `?url=<the pasted link>` and must return an audio response.
struct AudioLinkImporter: Sendable {
    static let maximumDownloadBytes: Int64 = 128 * 1_024 * 1_024
    static let maximumPageBytes = 2 * 1_024 * 1_024
    static let maximumTitleCharacters = 120

    static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "mp4", "mov", "aac", "wav", "aif", "aiff", "flac", "caf"
    ]

    private let session: URLSession
    private let resolverURL: URL?

    init(
        session: URLSession = .shared,
        resolverURL: URL? = AudioLinkImporter.bundleResolverURL
    ) {
        self.session = session
        self.resolverURL = resolverURL
    }

    /// Turns a pasted link into the same `AcquiredAudio` used by file imports.
    /// The returned source file is temporary; the app's normal pipeline removes
    /// it after saving or after a failed transcription.
    func acquire(
        from link: URL,
        progress: AudioDownloadProgressReporter? = nil
    ) async throws -> AcquiredAudio {
        let downloaded = try await download(from: link, progress: progress)
        do {
            var acquired = try await AudioAcquirer.acquire(fromFile: downloaded.fileURL)
            acquired.title = downloaded.title
            return acquired
        } catch {
            Self.removeDownloadedAudio(downloaded.fileURL)
            throw error
        }
    }

    /// Downloads a link and returns a temporary audio file. Kept separate from
    /// `acquire` so the network and HTML behavior can be tested without running
    /// AVFoundation on a fixture.
    func download(
        from link: URL,
        progress: AudioDownloadProgressReporter? = nil
    ) async throws -> AudioLinkDownload {
        // Validate before the extractor branch too: a shared http:// YouTube
        // link must be rejected as cleartext, not handed to yt-dlp.
        try Self.validate(link)
        progress?.report(AudioDownloadProgress(detail: "Checking the link…"))

        #if SIDELOAD
        // In the personal build, yt-dlp handles YouTube and a small set of
        // other media sites that do not publish a direct audio URL. A YouTube
        // resolver still wins when one is configured; the resolver is only
        // meaningful for YouTube, so other supported hosts keep using the
        // embedded extractor.
        if Self.usesEmbeddedExtractor(for: link),
           (!Self.isYouTube(link) || resolverURL == nil) {
            return try await YouTubeExtractor.download(from: link, progress: progress)
        }
        #endif

        if Self.isYouTube(link), resolverURL == nil {
            throw AudioLinkError.youtubeNeedsResolver
        }

        progress?.report(AudioDownloadProgress(detail: "Finding the audio…"))
        let target = try targetURL(for: link)
        let (temporary, response) = try await fetch(target, progress: progress)
        let finalURL = response.url ?? target
        try Self.validate(finalURL)

        let contentType = (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .lowercased()
        let pathExtension = finalURL.pathExtension.lowercased()

        if Self.isHTML(contentType: contentType, pathExtension: pathExtension) {
            defer { Self.removeTemporaryFile(temporary) }
            if let rawLength = response.value(forHTTPHeaderField: "Content-Length"),
               let length = Int64(rawLength),
               length > Int64(Self.maximumPageBytes) {
                throw AudioLinkError.unsupportedResponse("a page too large to inspect")
            }
            let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
            guard data.count <= Self.maximumPageBytes else {
                throw AudioLinkError.unsupportedResponse("a page too large to inspect")
            }
            guard let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
            else {
                throw AudioLinkError.pageHasNoAudio
            }

            let candidates = Self.audioCandidates(inHTML: html, baseURL: finalURL)
            guard let audioURL = candidates.first else {
                throw AudioLinkError.pageHasNoAudio
            }
            try Self.validate(audioURL)

            progress?.report(AudioDownloadProgress(detail: "Reading the page…", transferID: 1))
            let (audioTemporary, audioResponse) = try await fetch(
                audioURL,
                progress: progress,
                transferID: 2
            )
            try Self.validate(audioResponse.url ?? audioURL)
            return try Self.finishDownload(
                temporary: audioTemporary,
                response: audioResponse,
                fallbackURL: audioURL,
                title: Self.pageTitle(inHTML: html) ?? Self.title(from: audioURL),
                progress: progress,
                transferID: 2
            )
        }

        let titleURL = Self.isYouTube(link) ? link : finalURL
        return try Self.finishDownload(
            temporary: temporary,
            response: response,
            fallbackURL: finalURL,
            title: Self.title(from: response, fallbackURL: titleURL),
            progress: progress,
            transferID: 0
        )
    }

    // MARK: - Link handling

    /// Parses the paste field. Only full HTTPS URLs with a host are accepted;
    /// whitespace around a copied link is harmless.
    static func parse(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty
        else { return nil }
        return url
    }

    /// True only for the personal sideload target, which links ytdlp-apple.
    /// The normal/TestFlight target deliberately has no extractor.
    static var supportsYouTubeExtraction: Bool {
        #if SIDELOAD
        return true
        #else
        return false
        #endif
    }

    /// The hosts the embedded yt-dlp path handles besides YouTube. These are
    /// pages whose player does not expose an `og:audio` file. Keep this list
    /// conservative: a normal page still uses the small public-page parser.
    private static let embeddedMediaHosts: Set<String> = [
        "soundcloud.com", "bandcamp.com", "vimeo.com", "dailymotion.com",
        "tiktok.com", "twitter.com", "x.com", "instagram.com",
        "facebook.com", "twitch.tv"
    ]

    /// `extractorAvailable` is a parameter so the routing table can be tested
    /// in the normal build, which has no package to call. Production uses its
    /// default, which is true only for the personal sideload target.
    static func usesEmbeddedExtractor(
        for url: URL,
        extractorAvailable: Bool = AudioLinkImporter.supportsYouTubeExtraction
    ) -> Bool {
        guard extractorAvailable else { return false }
        if isYouTube(url) { return true }
        let host = url.host?.lowercased() ?? ""
        guard !supportedExtensions.contains(url.pathExtension.lowercased()) else { return false }
        return embeddedMediaHosts.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    static func isYouTube(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtube-nocookie.com"
            || host.hasSuffix(".youtube-nocookie.com")
    }

    private func targetURL(for link: URL) throws -> URL {
        try Self.validate(link)
        guard Self.isYouTube(link) else { return link }
        guard let resolverURL else { throw AudioLinkError.youtubeNeedsResolver }

        var components = URLComponents(url: resolverURL, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        items.append(URLQueryItem(name: "url", value: link.absoluteString))
        components?.queryItems = items
        guard let target = components?.url else { throw AudioLinkError.invalidLink }
        try Self.validate(target)
        return target
    }

    private static func validate(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased() else {
            throw AudioLinkError.invalidLink
        }
        guard scheme == "https" else { throw AudioLinkError.insecureLink }
        guard let host = url.host, !host.isEmpty else { throw AudioLinkError.invalidLink }
    }

    /// Prefer a resolver saved from the link sheet, then the value compiled into
    /// Info.plist. The sheet's stored value lets a person use a resolver without
    /// rebuilding; both paths are still HTTPS-only.
    static var bundleResolverURL: URL? {
        if let raw = UserDefaults.standard.string(forKey: "AudioLinkResolverURL") {
            let saved = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: saved), url.scheme?.lowercased() == "https",
               url.host != nil {
                return url
            }
        }
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "AudioLinkResolverURL") as? String
        else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host != nil
        else { return nil }
        return url
    }

    // MARK: - HTTP

    private func fetch(
        _ url: URL,
        progress: AudioDownloadProgressReporter? = nil,
        transferID: Int = 0
    ) async throws -> (URL, HTTPURLResponse) {
        try Self.validate(url)
        try await preflightContentLength(url)
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("AudioToTab/1.0 (link import)", forHTTPHeaderField: "User-Agent")
        request.setValue("audio/*, text/html;q=0.8, */*;q=0.5", forHTTPHeaderField: "Accept")

        progress?.report(AudioDownloadProgress(
            detail: "Waiting for the download…",
            transferID: transferID
        ))
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await download(
                request,
                progress: progress,
                transferID: transferID
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AudioLinkError {
            throw error
        } catch {
            throw AudioLinkError.downloadFailed(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            Self.removeTemporaryFile(temporary)
            throw AudioLinkError.unsupportedResponse("a non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            Self.removeTemporaryFile(temporary)
            throw AudioLinkError.httpFailure(http.statusCode)
        }
        do {
            try Self.validate(http.url ?? url)
        } catch {
            Self.removeTemporaryFile(temporary)
            throw error
        }
        return (temporary, http)
    }

    /// A session-level delegate is required for `didWriteData`; the per-task
    /// delegate accepted by `download(for:delegate:)` does not guarantee the
    /// download-specific callbacks. The copied configuration keeps the test
    /// session's `URLProtocol` stack and the app's normal cache policy.
    private func download(
        _ request: URLRequest,
        progress: AudioDownloadProgressReporter?,
        transferID: Int
    ) async throws -> (URL, URLResponse) {
        guard let progress else {
            return try await session.download(for: request)
        }

        let delegate = DownloadProgressDelegate(
            report: { written, expected in
                progress.report(.transfer(
                    written: written,
                    expected: expected,
                    transferID: transferID
                ))
            }
        )
        let downloadSession = URLSession(
            configuration: session.configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        delegate.attach(session: downloadSession)

        return try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation {
                    (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                    delegate.start(request: request, continuation: continuation)
                }
            },
            onCancel: {
                delegate.cancel()
            }
        )
    }

    private static func finishDownload(
        temporary: URL,
        response: HTTPURLResponse,
        fallbackURL: URL,
        title: String,
        progress: AudioDownloadProgressReporter? = nil,
        transferID: Int = 0
    ) throws -> AudioLinkDownload {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-link-\(UUID().uuidString)", isDirectory: true)

        let contentType = (response.value(forHTTPHeaderField: "Content-Type") ?? "")
            .lowercased()
        let pathExtension = fallbackURL.pathExtension.lowercased()
        let isHtml = isHTML(contentType: contentType, pathExtension: pathExtension)
        guard !isHtml else {
            removeTemporaryFile(temporary)
            throw AudioLinkError.pageHasNoAudio
        }

        guard let fileExtension = audioExtension(contentType: contentType, pathExtension: pathExtension)
        else {
            removeTemporaryFile(temporary)
            let type = contentType.isEmpty ? "an unsupported file" : contentType
            throw AudioLinkError.unsupportedResponse(type)
        }
        guard fileSize(of: temporary) <= maximumDownloadBytes else {
            removeTemporaryFile(temporary)
            throw AudioLinkError.tooLarge
        }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent("audio.\(fileExtension)")
            try FileManager.default.moveItem(at: temporary, to: destination)
            progress?.report(AudioDownloadProgress(
                phase: .finishing,
                fraction: 1,
                detail: "Download complete",
                transferID: transferID
            ))
            return AudioLinkDownload(
                fileURL: destination,
                title: title,
                sourceURL: response.url ?? fallbackURL
            )
        } catch {
            try? FileManager.default.removeItem(at: folder)
            removeTemporaryFile(temporary)
            throw AudioLinkError.downloadFailed(error.localizedDescription)
        }
    }

    fileprivate static func isHTML(contentType: String, pathExtension: String) -> Bool {
        contentType.contains("html")
            || ["html", "htm", "xhtml"].contains(pathExtension)
    }

    private static func audioExtension(contentType: String, pathExtension: String) -> String? {
        if supportedExtensions.contains(pathExtension) { return pathExtension }

        let mime = contentType.split(separator: ";").first.map(String.init) ?? contentType
        switch mime {
        case "audio/mpeg", "audio/mp3":
            return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/m4a":
            return "m4a"
        case "audio/aac":
            return "aac"
        case "audio/wav", "audio/x-wav", "audio/wave":
            return "wav"
        case "audio/aiff", "audio/x-aiff":
            return "aiff"
        case "audio/flac", "audio/x-flac":
            return "flac"
        case "video/mp4":
            return "mp4"
        case "video/quicktime":
            return "mov"
        default:
            return nil
        }
    }

    private static func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    private func preflightContentLength(_ url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 10
        request.setValue("AudioToTab/1.0 (link import)", forHTTPHeaderField: "User-Agent")

        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let rawLength = http.value(forHTTPHeaderField: "Content-Length"),
                  let length = Int64(rawLength),
                  length > Self.maximumDownloadBytes
            else { return }
            throw AudioLinkError.tooLarge
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as AudioLinkError {
            throw error
        } catch {
            // HEAD is optional on many CDNs; the downloaded response's size is
            // still checked before it is accepted.
            return
        }
    }

    private static func removeTemporaryFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// The importer gives each finished download its own `audio-link-*` folder.
    /// Never delete an arbitrary parent here: URLSession's temporary files live
    /// directly in the system temporary directory.
    private static func removeDownloadedAudio(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        if folder.lastPathComponent.hasPrefix("audio-link-") {
            try? FileManager.default.removeItem(at: folder)
        } else {
            removeTemporaryFile(url)
        }
    }

    // MARK: - Titles

    private static func title(from response: HTTPURLResponse, fallbackURL: URL) -> String {
        if let disposition = response.value(forHTTPHeaderField: "Content-Disposition"),
           let filename = filename(fromContentDisposition: disposition) {
            return sanitizedTitle(filename) ?? title(from: fallbackURL)
        }
        return title(from: fallbackURL)
    }

    private static func filename(fromContentDisposition value: String) -> String? {
        let pattern = "filename\\s*=\\s*(?:\"([^\"]+)\"|'([^']+)'|([^;]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return nil }
        let nsRange = NSRange(value.startIndex..., in: value)
        guard let match = regex.firstMatch(in: value, range: nsRange) else { return nil }
        for index in 1...3 {
            if let range = Range(match.range(at: index), in: value) {
                return String(value[range])
            }
        }
        return nil
    }

    private static func title(from url: URL) -> String {
        if isYouTube(url) {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let videoID = components?.queryItems?.first(where: { $0.name == "v" })?.value,
               let title = sanitizedTitle(videoID) {
                return title
            }
            if url.host?.lowercased() == "youtu.be",
               let title = sanitizedTitle(url.lastPathComponent) {
                return title
            }
        }

        let decoded = url.deletingPathExtension().lastPathComponent
            .removingPercentEncoding ?? url.deletingPathExtension().lastPathComponent
        return sanitizedTitle(decoded) ?? "Linked audio"
    }

    static func pageTitle(inHTML html: String) -> String? {
        for tag in tags(in: html, pattern: "<meta\\b[^>]*>") {
            let attributes = attributes(in: tag)
            let key = (attributes["property"] ?? attributes["name"])?.lowercased()
            if key == "og:title", let content = attributes["content"] {
                if let title = sanitizedTitle(content) { return title }
            }
        }
        guard let titleTag = tags(in: html, pattern: "<title\\b[^>]*>.*?</title>").first
        else { return nil }
        let inner = titleTag.replacingOccurrences(
            of: "<[^>]+>",
            with: " ",
            options: .regularExpression
        )
        return sanitizedTitle(decodeHTMLEntities(inner))
    }

    private static func sanitizedTitle(_ value: String) -> String? {
        let collapsed = value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maximumTitleCharacters))
    }

    // MARK: - HTML

    /// Returns absolute HTTP(S) audio candidates in document order. `og:audio`
    /// is preferred over a generic `<audio>` element; duplicates are removed.
    static func audioCandidates(inHTML html: String, baseURL: URL) -> [URL] {
        var rawValues: [String] = []

        for tag in tags(in: html, pattern: "<meta\\b[^>]*>") {
            let attributes = attributes(in: tag)
            let key = (attributes["property"] ?? attributes["name"])?.lowercased()
            let isAudioKey = key == "og:audio"
                || key == "og:audio:url"
                || key == "og:audio:secure_url"
                || key == "twitter:player:stream"
            if isAudioKey, let content = attributes["content"] {
                rawValues.append(content)
            }
        }

        for tag in tags(in: html, pattern: "<(?:audio|source)\\b[^>]*>") {
            let attributes = attributes(in: tag)
            if let source = attributes["src"] {
                rawValues.append(source)
            }
        }

        var seen = Set<String>()
        return rawValues.compactMap { raw in
            let decoded = decodeHTMLEntities(raw)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: decoded, relativeTo: baseURL)?.absoluteURL,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https",
                  let host = url.host,
                  !host.isEmpty,
                  !isYouTube(url),
                  seen.insert(url.absoluteString).inserted
            else { return nil }
            return url
        }
    }

    private static func tags(in html: String, pattern: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        let nsRange = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: nsRange).compactMap { match in
            guard let range = Range(match.range, in: html) else { return nil }
            return String(html[range])
        }
    }

    private static func attributes(in tag: String) -> [String: String] {
        let pattern = "([A-Za-z_:][A-Za-z0-9_:.\\-]*)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return [:] }
        let nsRange = NSRange(tag.startIndex..., in: tag)
        var result: [String: String] = [:]
        for match in regex.matches(in: tag, range: nsRange) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let name = String(tag[nameRange]).lowercased()
            for index in 2...4 {
                if let valueRange = Range(match.range(at: index), in: tag) {
                    result[name] = decodeHTMLEntities(String(tag[valueRange]))
                    break
                }
            }
        }
        return result
    }

    private static func decodeHTMLEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}

/// Bridges `URLSessionDownloadTask` callbacks to an async continuation. A
/// session-level delegate is used because the task-level delegate accepted by
/// `download(for:delegate:)` is only guaranteed task and authentication
/// callbacks, not the download progress callback.
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let reportProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()

    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var downloadedFile: URL?
    private var downloadedResponse: URLResponse?
    private var downloadError: Error?
    private var lastProgressReport: TimeInterval = 0
    private var cancelled = false
    private var finished = false

    init(report: @escaping @Sendable (Int64, Int64) -> Void) {
        self.reportProgress = report
    }

    func attach(session: URLSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    func start(
        request: URLRequest,
        continuation: CheckedContinuation<(URL, URLResponse), Error>
    ) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        if cancelled {
            finished = true
            self.continuation = nil
            let session = self.session
            self.session = nil
            lock.unlock()
            session?.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        guard let session else {
            finished = true
            self.continuation = nil
            lock.unlock()
            continuation.resume(throwing: AudioLinkError.downloadFailed(
                "The download session is unavailable."
            ))
            return
        }
        let task = session.downloadTask(with: request)
        self.task = task
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        let session = self.session
        lock.unlock()
        task?.cancel()
        if task == nil {
            session?.invalidateAndCancel()
            lock.lock()
            self.session = nil
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard !isFinished, shouldEmitProgress() else { return }
        reportProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-link-download-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.lock()
            if downloadError == nil { downloadError = error }
            lock.unlock()
            return
        }

        lock.lock()
        if finished {
            lock.unlock()
            try? FileManager.default.removeItem(at: destination)
            return
        }
        downloadedFile = destination
        downloadedResponse = downloadTask.response
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            if Self.isCancellation(error) {
                finish(.failure(CancellationError()))
            } else {
                finish(.failure(error))
            }
            return
        }

        lock.lock()
        let file = downloadedFile
        let response = downloadedResponse ?? task.response
        let storedError = downloadError
        lock.unlock()

        if let storedError {
            finish(.failure(storedError))
        } else if let file, let response {
            finish(.success((file, response)))
        } else {
            finish(.failure(AudioLinkError.downloadFailed(
                "The download produced no file."
            )))
        }
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    /// URLSession can call `didWriteData` for every small buffer. The bar only
    /// needs about ten updates a second; the importer's final update carries
    /// 100% even when the last byte callback is dropped.
    private func shouldEmitProgress() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date().timeIntervalSinceReferenceDate
        guard now - lastProgressReport >= 0.1 else { return false }
        lastProgressReport = now
        return true
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let file = downloadedFile
        let session = self.session
        self.session = nil
        lock.unlock()

        if case .failure = result, let file {
            try? FileManager.default.removeItem(at: file)
        }
        session?.finishTasksAndInvalidate()
        continuation?.resume(with: result)
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }
}
