import Foundation

@main
struct AudioLinkTests {
    static func main() async {
        do {
            try await run()
            print("PASS  audio link parsing, activation priority, and download contract")
        } catch {
            fatalError("Audio link tests failed: \(error)")
        }
    }

    private static func run() async throws {
        try parsing()
        try importCommandParsing()
        try urlVersusInboxOrder()
        try progressMath()
        let session = makeSession()

        try await directDownload(session)
        try await cancelledDownload(session)
        try await pageDownload(session)
        try await resolverDownload(session)
        try await noResolver(session)
        try await noAudioPage(session)
    }

    /// A Shortcuts URL must reach the link importer directly. The normal app
    /// and the Sideload app have separate schemes, and both use the same
    /// `import?url=` route without depending on the App Group inbox.
    private static func importCommandParsing() throws {
        func command(_ scheme: String, link: String?) -> URL {
            var components = URLComponents()
            components.scheme = scheme
            components.host = AudioImportURL.importHost
            if let link {
                components.queryItems = [URLQueryItem(name: "url", value: link)]
            }
            return components.url!
        }

        let link = "https://www.youtube.com/watch?v=abc123"
        for scheme in [AudioImportURL.normalScheme, AudioImportURL.sideloadScheme] {
            let url = command(scheme, link: link)
            try expect(AudioImportURL.route(for: url) == .link(link),
                       "the nested link should survive the command URL")
        }

        let encoded = URL(string: "audiototab://import?url=https%3A%2F%2Fexample.com%2Fsong.mp3%3Ftoken%3Da%26quality%3Dhigh")!
        try expect(
            AudioImportURL.route(for: encoded)
                == .link("https://example.com/song.mp3?token=a&quality=high"),
            "a percent-encoded nested query should be decoded"
        )

        let missing = command(AudioImportURL.sideloadScheme, link: nil)
        try expect(AudioImportURL.route(for: missing) == .invalidCommand,
                   "an import command without a url is malformed")

        let insecure = command(AudioImportURL.normalScheme, link: "http://example.com/song.mp3")
        try expect(AudioImportURL.route(for: insecure) == .link("http://example.com/song.mp3"),
                   "the command parser should leave web-link validation to the importer")
        try expect(AudioLinkImporter.parse("http://example.com/song.mp3") == nil,
                   "an HTTP nested link must be rejected by the importer")

        try expect(AudioImportURL.route(for: URL(string: "audiototab://share")!)
                   == .shareRequest,
                   "the share-extension callback asks for the inbox")
        try expect(AudioImportURL.route(for: URL(string: "audiototab://unknown")!)
                   == .notAnImport,
                   "an unrelated app URL must not collect the inbox")
        try expect(AudioImportURL.route(for: URL(string: "audiototab://share/extra")!)
                   == .notAnImport,
                   "only the extension's root callback is a share request")
        let mixedCase = URL(string: "AUDIOTOTAB://IMPORT?URL=https%3A%2F%2Fexample.com%2Fa.mp3")
        try expect(mixedCase != nil, "the mixed-case command URL should parse")
        if let mixedCase {
            try expect(AudioImportURL.route(for: mixedCase) == .link("https://example.com/a.mp3"),
                       "the scheme, host and query name should be case-insensitive")
        }
        try expect(AudioImportURL.route(for: URL(string: "https://example.com/import?url=https%3A%2F%2Fexample.com%2Fa.mp3")!)
                   == .notAnImport,
                   "a web URL must not be treated as an app command")
        try expect(AudioImportURL.route(for: URL(string: "audiototab://import/extra?url=https%3A%2F%2Fexample.com%2Fa.mp3")!)
                   == .invalidCommand,
                   "an import command must not have a nested path")

        // A raw nested query with `&` must be kept whole rather than truncated
        // at the first ampersand.
        try expect(AudioImportURL.route(for: URL(string: "audiototab://import?url=https://example.com/song.mp3?token=a&quality=high")!)
                   == .link("https://example.com/song.mp3?token=a&quality=high"),
                   "an unencoded nested query must be kept whole")
        try expect(AudioImportURL.route(for: URL(string: "audiototab://import?url=https%3A%2F%2Fexample.com%2Fa%23frag")!)
                   == .link("https://example.com/a#frag"),
                   "an encoded nested fragment should stay in the link")
        try expect(AudioImportURL.route(for: URL(string: "audiototab://import?url=https://example.com/a#frag")!)
                   == .invalidCommand,
                   "a raw nested fragment must not be silently truncated")
        try expect(AudioImportURL.route(for: URL(fileURLWithPath: "/tmp/song.mp3")) == .file,
                   "a document URL should remain a file import")
    }

    /// The order the app really runs, not only the state machine: a URL owns its
    /// activation even when its own import fails, so a share waiting in the
    /// inbox stays there; a URL that lands after the fallback started puts the
    /// item back before the inbox import is stopped; a share that cannot be
    /// written back keeps its import running; a busy app or an unread failure
    /// card never takes the item; and a background before the first active
    /// phase keeps the URL's activation.
    private static func urlVersusInboxOrder() throws {
        let share = URL(fileURLWithPath: "/tmp/shared.mp3")
        let later = URL(string: "https://example.com/later.mp3")!

        // A queued inbox item and a URL whose import fails.
        var waiting: [ExternalImportCoordinator.InboxItem] = [.file(share)]
        var taken: [ExternalImportCoordinator.InboxItem] = []
        var failingURL = ExternalImportCoordinator(
            takeInbox: {
                guard let item = waiting.popLast() else { return nil }
                taken.append(item)
                return item
            },
            restoreInbox: { _ in true }
        )
        _ = failingURL.scenePhase(.inactive, whileImporting: .idle)
        try expect(failingURL.importURL(whileImporting: .idle) == [.importURL],
                   "a URL should import immediately when nothing else is running")
        // The scene becomes active while the URL's own import is starting, which
        // is the app's real order on a cold launch.
        try expect(failingURL.scenePhase(.active, whileImporting: .user) == [],
                   "an activation owned by a URL must not collect the inbox")
        // The URL's import fails and the app reports the end of it, as it does
        // for every import. The activation still belongs to the URL, so the
        // queued share must not be collected behind the failure.
        failingURL.importEnded()
        try expect(failingURL.scenePhase(.active, whileImporting: .idle) == [],
                   "a failed URL import must not hand its activation to the inbox")
        try expect(taken.isEmpty,
                   "a failing URL must not take the queued share")
        try expect(waiting == [.file(share)],
                   "the queued share must survive a failing URL")
        _ = failingURL.scenePhase(.background, whileImporting: .idle)
        try expect(failingURL.scenePhase(.active, whileImporting: .idle)
                   == [.importInbox(.file(share))],
                   "the next activation should collect the share the URL outranked")
        try expect(waiting.isEmpty, "the share is taken exactly once")

        // A busy activation must not take the item: the import already running
        // would drop it, and the share would be gone.
        var busyInbox: [ExternalImportCoordinator.InboxItem] = [.file(share)]
        var busy = ExternalImportCoordinator(
            takeInbox: { busyInbox.popLast() },
            restoreInbox: { _ in true }
        )
        try expect(busy.scenePhase(.active, whileImporting: .user) == [],
                   "an import already running must not collect the inbox")
        try expect(busyInbox == [.file(share)],
                   "a busy activation must leave the share for the next one")
        try expect(busy.scenePhase(.active, whileImporting: .idle)
                   == [.importInbox(.file(share))],
                   "the fallback keeps its chance after a busy activation")
        try expect(busyInbox.isEmpty, "the kept chance takes the share exactly once")

        // A failure card is read before the inbox fallback replaces it, exactly
        // as a queued link waits for its dismiss.
        var cardInbox: [ExternalImportCoordinator.InboxItem] = [.file(share)]
        var failureCard = ExternalImportCoordinator(
            takeInbox: { cardInbox.popLast() },
            restoreInbox: { _ in true }
        )
        try expect(failureCard.scenePhase(.active, whileImporting: .failureCard) == [],
                   "a failure card must not be replaced by the inbox fallback")
        try expect(cardInbox == [.file(share)],
                   "the share waits while the failure card is up")
        try expect(failureCard.scenePhase(.active, whileImporting: .idle)
                   == [.importInbox(.file(share))],
                   "the fallback keeps its chance until the card is dismissed")

        // The share extension's callback collects the inbox itself, and a busy
        // app leaves the delivered item waiting instead of losing it.
        var delivered: [ExternalImportCoordinator.InboxItem] = [.link(later)]
        var shareCallback = ExternalImportCoordinator(
            takeInbox: { delivered.popLast() },
            restoreInbox: { _ in false }
        )
        try expect(shareCallback.shareRequest(whileImporting: .user) == [],
                   "a busy app should leave a delivered share in the inbox")
        try expect(delivered == [.link(later)],
                   "the busy share callback must not take the item")
        try expect(shareCallback.shareRequest(whileImporting: .idle)
                   == [.importInbox(.link(later))],
                   "an idle share callback should import the delivered link")
        try expect(delivered.isEmpty, "the delivered link is taken exactly once")

        // A URL that arrives after the inbox fallback started. The share has to
        // be back in the inbox before the returned stop runs, and the restored
        // share waits for the next activation.
        var queued: [ExternalImportCoordinator.InboxItem] = [.link(later)]
        var order: [String] = []
        var delayed = ExternalImportCoordinator(
            takeInbox: { queued.popLast() },
            restoreInbox: { item in
                order.append("restore")
                queued.append(item)
                return true
            }
        )
        try expect(delayed.scenePhase(.active, whileImporting: .idle)
                   == [.importInbox(.link(later))],
                   "the fallback should import the queued link")
        for step in delayed.importURL(whileImporting: .sharedInbox) {
            switch step {
            case .importInbox: order.append("inbox")
            case .stopInboxImport: order.append("stop")
            case .importURL: order.append("import")
            }
        }
        try expect(order == ["restore", "stop", "import"],
                   "the delayed URL must restore the share before it stops the inbox import")
        try expect(queued == [.link(later)],
                   "the restored share should wait for the next activation")
        _ = delayed.scenePhase(.background, whileImporting: .idle)
        try expect(delayed.scenePhase(.active, whileImporting: .idle)
                   == [.importInbox(.link(later))],
                   "the restored share is collected on the next activation")
        try expect(queued.isEmpty, "the restored share is collected exactly once")

        // A share that cannot be written back keeps its import running, and the
        // URL's import waits behind it.
        var kept: [ExternalImportCoordinator.InboxItem] = [.file(share)]
        var unrestored = ExternalImportCoordinator(
            takeInbox: { kept.popLast() },
            restoreInbox: { _ in false }
        )
        _ = unrestored.scenePhase(.active, whileImporting: .idle)
        try expect(unrestored.importURL(whileImporting: .sharedInbox) == [.importURL],
                   "a share that cannot be restored leaves its import running")
        try expect(unrestored.ownsInboxImport,
                   "a kept inbox import still owns its claim")

        // A finished inbox import releases its claim, so a later URL has
        // nothing to restore and nothing to stop.
        var finished: [ExternalImportCoordinator.InboxItem] = [.file(share)]
        var completed = ExternalImportCoordinator(
            takeInbox: { finished.popLast() },
            restoreInbox: { _ in true }
        )
        _ = completed.scenePhase(.active, whileImporting: .idle)
        completed.importEnded()
        try expect(completed.importURL(whileImporting: .sharedInbox) == [.importURL],
                   "a URL after a finished inbox import has nothing to undo")
        try expect(!completed.ownsInboxImport,
                   "a finished inbox import releases its claim")

        // Work the user started is never withdrawn.
        var userWork = ExternalImportCoordinator(
            takeInbox: { nil },
            restoreInbox: { _ in false }
        )
        try expect(userWork.importURL(whileImporting: .user) == [.importURL],
                   "a URL should not withdraw work the user started")
        try expect(!userWork.ownsInboxImport,
                   "user work has no inbox claim to undo")

        // A cold launch can begin in the background. That background must not
        // release the URL that is about to arrive.
        var coldLaunch = ExternalImportCoordinator(
            takeInbox: { nil },
            restoreInbox: { _ in true }
        )
        _ = coldLaunch.scenePhase(.background, whileImporting: .idle)
        try expect(coldLaunch.importURL(whileImporting: .idle) == [.importURL],
                   "a URL should import on a cold launch")
        _ = coldLaunch.scenePhase(.background, whileImporting: .user)
        try expect(coldLaunch.scenePhase(.active, whileImporting: .idle) == [],
                   "a background before the first active must keep the URL's activation")
    }

    private static func parsing() throws {
        try expect(AudioLinkImporter.parse(" https://example.com/song.mp3 \n") != nil,
                   "a padded HTTPS link should parse")
        try expect(AudioLinkImporter.parse("http://example.com/song.mp3") == nil,
                   "an HTTP link should be rejected")
        try expect(AudioLinkImporter.parse("not a link") == nil,
                   "plain text should be rejected")

        try expect(AudioLinkImporter.isYouTube(URL(string: "https://youtu.be/abc")!),
                   "youtu.be should be recognized")
        try expect(AudioLinkImporter.isYouTube(URL(string: "https://music.youtube.com/watch?v=abc")!),
                   "YouTube Music should be recognized")
        try expect(!AudioLinkImporter.isYouTube(URL(string: "https://youtube.example.com/watch")!),
                   "a lookalike host should not be YouTube")
        try expect(!AudioLinkImporter.usesEmbeddedExtractor(
            for: URL(string: "https://soundcloud.com/artist/track")!
        ), "the normal test build must not route to an embedded extractor")
        try expect(!AudioLinkImporter.usesEmbeddedExtractor(
            for: URL(string: "https://example.com/song.mp3")!
        ), "a direct audio file must not be routed to an extractor")

        // The routing table is exercised here even though the normal test build
        // has no extractor to call: only the availability switch differs.
        func routes(_ link: String, extractor: Bool = true) -> Bool {
            AudioLinkImporter.usesEmbeddedExtractor(
                for: URL(string: link)!,
                extractorAvailable: extractor
            )
        }
        try expect(routes("https://www.youtube.com/watch?v=abc"),
                   "YouTube should route when the extractor is available")
        try expect(routes("https://youtu.be/abc"),
                   "a short YouTube link should route")
        try expect(routes("https://soundcloud.com/artist/track"),
                   "SoundCloud should route to the extractor")
        try expect(routes("https://artist.bandcamp.com/track/song"),
                   "a Bandcamp subdomain should route")
        try expect(!routes("https://notsoundcloud.com/track"),
                   "a lookalike host must not route")
        try expect(!routes("https://soundcloud.com/artist/track.mp3"),
                   "a direct audio URL must not route to the extractor")
        try expect(!routes("https://example.com/song"),
                   "an ordinary page must keep using the public-page parser")
        try expect(!routes("https://www.youtube.com/watch?v=abc", extractor: false),
                   "without an extractor, YouTube must not route")

        let base = URL(string: "https://example.com/articles/song")!
        let html = """
        <html><head>
        <title>Fallback title</title>
        <meta property="og:title" content="Page Song">
        <meta property="og:audio" content="/media/song.mp3?token=1&amp;quality=high">
        </head><body>
        <audio src="https://cdn.example.com/other.m4a"></audio>
        </body></html>
        """
        let candidates = AudioLinkImporter.audioCandidates(inHTML: html, baseURL: base)
        try expect(candidates.count == 2, "both page audio tags should be found")
        try expect(candidates[0].absoluteString
                   == "https://example.com/media/song.mp3?token=1&quality=high",
                   "the og:audio URL should resolve relative and decode entities")
        try expect(candidates[1].absoluteString == "https://cdn.example.com/other.m4a",
                   "the audio element should resolve")
        try expect(AudioLinkImporter.pageTitle(inHTML: html) == "Page Song",
                   "og:title should win over the title element")
        try expect(AudioLinkImporter.pageTitle(inHTML: "<title>Only title</title>") == "Only title",
                   "a title element should be the fallback")

        let insecureHTML = "<meta property=\"og:audio\" content=\"http://cdn.example.com/song.mp3\">"
        try expect(AudioLinkImporter.audioCandidates(inHTML: insecureHTML, baseURL: base).isEmpty,
                   "a page should not supply a cleartext audio candidate")
    }

    private static func directDownload(_ session: URLSession) async throws {
        // A body larger than one small buffer gives URLSession a chance to
        // deliver the same didWriteData callbacks a real audio file produces.
        let payload = Data(repeating: 0x41, count: 64 * 1_024)
        StubURLProtocol.handler = { request in
            guard request.url?.path == "/song.mp3" else {
                throw TestFailure("unexpected direct URL: \(request.url?.absoluteString ?? "nil")")
            }
            return (200, "audio/mpeg", payload)
        }

        let importer = AudioLinkImporter(session: session, resolverURL: nil)
        let recorder = ProgressRecorder()
        let progress = AudioDownloadProgressReporter { recorder.record($0) }
        let download = try await importer.download(
            from: URL(string: "https://files.test/song.mp3")!,
            progress: progress
        )
        defer { cleanup(download) }

        try expect(download.title == "song", "a direct file should use its filename as the title")
        try expect(download.fileURL.pathExtension == "mp3", "the MIME type should choose the extension")
        try expect(FileManager.default.fileExists(atPath: download.fileURL.path),
                   "the downloaded file should be moved to a temporary audio folder")
        let data = try Data(contentsOf: download.fileURL)
        try expect(data == payload,
                   "the response body should be preserved")
        let updates = recorder.updates
        try expect(updates.contains { $0.detail == "Checking the link…" },
                   "the importer never reported that it started")
        try expect(updates.contains { $0.phase == .transferring },
                   "URLSession never delivered byte progress")
        try expect(updates.contains { $0.phase == .finishing && ($0.fraction ?? -1) == 1 },
                   "the importer never reported completion")
    }

    private static func progressMath() throws {
        let half = AudioDownloadProgress.transfer(written: 512, expected: 1_024)
        try expect((half.fraction ?? -1) == 0.5, "known byte counts should produce a fraction")
        try expect(half.detail != nil, "known byte counts should produce a detail line")

        let unknown = AudioDownloadProgress.transfer(written: 512, expected: -1)
        try expect(unknown.fraction == nil,
                   "an unknown response size must stay indeterminate")

        let clamped = AudioDownloadProgress(phase: .finishing, fraction: 2, detail: "done")
        try expect((clamped.fraction ?? -1) == 1, "progress fractions must be clamped")
    }

    /// The URLSession bridge must forward Swift task cancellation into the
    /// download task instead of leaving the card waiting on a stalled host.
    private static func cancelledDownload(_ session: URLSession) async throws {
        let gate = DispatchSemaphore(value: 0)
        let started = Flag()
        let partialsBefore = partialDownloads()
        StubURLProtocol.handler = { request in
            // The preflight must finish immediately; only the GET download
            // should hold the cancellation test open.
            guard request.httpMethod == "GET" else {
                return (200, "audio/mpeg", Data())
            }
            started.set()
            _ = gate.wait(timeout: .now() + 5)
            return (200, "audio/mpeg", Data([0x49, 0x44, 0x33]))
        }
        StubURLProtocol.onStop = {
            // Ignore the HEAD preflight's teardown; only the GET download is
            // the transfer this test is cancelling.
            if started.isSet { gate.signal() }
        }
        defer {
            StubURLProtocol.onStop = nil
            gate.signal()
        }

        let importer = AudioLinkImporter(session: session, resolverURL: nil)
        let task = Task {
            try await importer.download(
                from: URL(string: "https://files.test/slow.mp3")!,
                progress: AudioDownloadProgressReporter { _ in }
            )
        }
        guard await waitFor(started) else {
            task.cancel()
            throw TestFailure("the cancellable download never started")
        }

        task.cancel()
        do {
            _ = try await task.value
            throw TestFailure("a cancelled URLSession download should throw")
        } catch is CancellationError {
            // Expected: the bridge cancels the download task.
        } catch {
            throw error
        }
        try expect(partialDownloads() == partialsBefore,
                   "cancellation left a partial download behind")
    }

    private static func waitFor(_ flag: Flag) async -> Bool {
        for _ in 0..<100 {
            if flag.isSet { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return flag.isSet
    }

    private static func partialDownloads() -> Set<String> {
        let contents = (try? FileManager.default.contentsOfDirectory(
            atPath: FileManager.default.temporaryDirectory.path
        )) ?? []
        return Set(contents.filter { $0.hasPrefix("audio-link-download-") })
    }

    private static func pageDownload(_ session: URLSession) async throws {
        let html = """
        <html><head>
        <meta property="og:title" content="Linked Song">
        <meta property="og:audio" content="/audio.mp3">
        </head></html>
        """
        StubURLProtocol.handler = { request in
            switch request.url?.path ?? "" {
            case "/page":
                return (200, "text/html; charset=utf-8", Data(html.utf8))
            case "/audio.mp3":
                return (200, "audio/mpeg", Data([0x49, 0x44, 0x33]))
            default:
                throw TestFailure("unexpected page URL: \(request.url?.absoluteString ?? "nil")")
            }
        }

        let importer = AudioLinkImporter(session: session, resolverURL: nil)
        let download = try await importer.download(from: URL(string: "https://files.test/page")!)
        defer { cleanup(download) }

        try expect(download.title == "Linked Song", "the page title should become the tab title")
        try expect(download.fileURL.pathExtension == "mp3", "the page audio should be downloaded")
        try expect(download.sourceURL.absoluteString == "https://files.test/audio.mp3",
                   "the source URL should be the audio file, not the page")
    }

    private static func resolverDownload(_ session: URLSession) async throws {
        StubURLProtocol.handler = { request in
            guard request.url?.host == "resolver.test" else {
                throw TestFailure("resolver was not used: \(request.url?.absoluteString ?? "nil")")
            }
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let target = components?.queryItems?.first(where: { $0.name == "url" })?.value
            guard target == "https://www.youtube.com/watch?v=abc" else {
                throw TestFailure("the resolver did not receive the pasted URL")
            }
            return (200, "audio/mp4", Data([0, 0, 0, 0]))
        }

        let importer = AudioLinkImporter(
            session: session,
            resolverURL: URL(string: "https://resolver.test/resolve")!
        )
        let download = try await importer.download(
            from: URL(string: "https://www.youtube.com/watch?v=abc")!
        )
        defer { cleanup(download) }

        try expect(download.title == "abc", "the resolver response filename should title the tab")
        try expect(download.fileURL.pathExtension == "m4a",
                   "audio/mp4 should map to the m4a extension")
    }

    private static func noResolver(_ session: URLSession) async throws {
        do {
            _ = try await AudioLinkImporter(session: session, resolverURL: nil)
                .download(from: URL(string: "https://youtu.be/abc")!)
            throw TestFailure("a YouTube link without a resolver should fail")
        } catch let error as AudioLinkError {
            try expect(error == .youtubeNeedsResolver,
                       "YouTube without a resolver should explain the resolver")
        }

        do {
            _ = try await AudioLinkImporter(session: session, resolverURL: nil)
                .download(from: URL(string: "http://youtu.be/abc")!)
            throw TestFailure("an HTTP YouTube link should fail before extraction")
        } catch let error as AudioLinkError {
            try expect(error == .insecureLink,
                       "cleartext YouTube must be rejected as insecure, not sent to the extractor")
        }
    }

    private static func noAudioPage(_ session: URLSession) async throws {
        StubURLProtocol.handler = { _ in
            (200, "text/html", Data("<html><head><title>No audio</title></head></html>".utf8))
        }

        do {
            _ = try await AudioLinkImporter(session: session, resolverURL: nil)
                .download(from: URL(string: "https://files.test/article")!)
            throw TestFailure("a page without audio should fail")
        } catch let error as AudioLinkError {
            try expect(error == .pageHasNoAudio,
                       "a page without audio should explain the direct-link fallback")
        }
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func cleanup(_ download: AudioLinkDownload) {
        try? FileManager.default.removeItem(at: download.fileURL.deletingLastPathComponent())
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message) }
    }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, String, Data))?
    static var onStop: (() -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw TestFailure("no URLProtocol handler")
            }
            let (status, contentType, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": contentType]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() { Self.onStop?() }
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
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

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
