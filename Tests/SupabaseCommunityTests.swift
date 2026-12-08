import Foundation

@main
struct SupabaseCommunityTests {
    static func main() async {
        do {
            try await run()
            print("PASS  Supabase community client contract")
        } catch {
            fatalError("Supabase community tests failed: \(error)")
        }
    }

    private static func run() async throws {
        let key = "sb_publishable_contract_test"
        let baseURL = URL(string: "https://contract.supabase.co")!
        let session = makeSession()
        let service = SupabaseCommunityService(url: baseURL, key: key, session: session)

        let row = """
        [{"id":"11111111-1111-1111-1111-111111111111","title":"Midnight Riff","author":null,"tab_text":"e|--0--|","created_at":"2026-12-06T23:24:56.712858+00:00","capo":2,"transpose":1,"max_fret":17,"voice":"fullMix","note_count":2,"schema_version":2}]
        """
        var requests: [URLRequest] = []
        StubURLProtocol.handler = { request in
            requests.append(request)
            return (200, Data(row.utf8))
        }

        let page = try await service.fetch()
        try expect(page.tabs.count == 1, "one row should decode")
        let tab = page.tabs[0]
        try expect(tab.id == "11111111-1111-1111-1111-111111111111", "the id should decode")
        try expect(tab.title == "Midnight Riff", "the title should decode")
        try expect(tab.author == "Anonymous", "a null author should become Anonymous")
        try expect(tab.noteCount == 2, "the note count should decode")
        try expect(tab.capo == 2 && tab.transpose == 1, "the arrangement should decode")
        try expect(tab.voice == "fullMix", "the voice should decode")
        let expectedDate = Date(timeIntervalSince1970: 1_796_599_496.712_858)
        try expect(abs(tab.createdAt.timeIntervalSince(expectedDate)) < 0.001,
                   "a Postgres timestamp with six fractional digits should decode exactly")
        try expect(page.next == nil, "a one-row feed should have no next page")

        let negativeRow = row.replacingOccurrences(of: "\"transpose\":1", with: "\"transpose\":-1")
        StubURLProtocol.handler = { request in
            requests.append(request)
            return (200, Data(negativeRow.utf8))
        }
        let rejectedPage = try await service.fetch()
        try expect(rejectedPage.tabs.isEmpty,
                   "a row with a negative transpose should be rejected on read")

        guard let get = requests.last else { throw TestFailure("GET was not sent") }
        try expect(get.httpMethod == "GET", "fetch should use GET")
        try expect(get.url?.path.hasSuffix("/rest/v1/community_tabs") == true,
                   "fetch should use the community table route")
        try expect(get.value(forHTTPHeaderField: "apikey") == key,
                   "the publishable key should be sent in apikey")
        try expect(get.value(forHTTPHeaderField: "Authorization") == nil,
                   "a publishable key must not be sent as a Bearer token")
        let query = URLComponents(url: get.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let queryValues = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        try expect(queryValues["select"] == "*", "fetch should select public rows")
        try expect(queryValues["order"] == "created_at.desc,id.desc",
                   "fetch should sort newest first with an id tiebreak")
        try expect(queryValues["limit"] == String(CommunityLimits.pageSize + 1),
                   "fetch should ask for one probe row beyond the page")
        try expect(queryValues["or"] == nil,
                   "a first page should not send a cursor filter")

        let family = "👨‍👩‍👧‍👦"
        let scalarTitle = String(repeating: family, count: 12)
        try expect(scalarTitle.count == 12, "the fixture should be twelve grapheme clusters")
        try expect(CommunityLimits.characterCount(scalarTitle) == 84,
                   "the fixture should be 84 Unicode scalars")
        do {
            _ = try CommunitySubmission(
                title: scalarTitle,
                author: "",
                tabText: "e|--0--|",
                capo: 0,
                transpose: 0,
                maxFret: 17,
                voice: "fullMix",
                noteCount: 1
            )
            throw TestFailure("a title over the Postgres code-point limit should fail")
        } catch let error as CommunityError {
            try expect(error == .titleTooLong,
                       "length validation should use PostgreSQL code points")
        }

        let submission = try CommunitySubmission(
            title: "  Contract Riff  ",
            author: " ",
            tabText: "e|--0--|\nB|--1--|",
            capo: 2,
            transpose: 1,
            maxFret: 17,
            voice: "melody",
            noteCount: 2
        )
        StubURLProtocol.handler = { request in
            requests.append(request)
            return (201, Data(row.utf8))
        }

        let uploaded = try await service.upload(submission)
        try expect(uploaded.title == "Midnight Riff", "the uploaded row should decode")
        guard let post = requests.last else { throw TestFailure("POST was not sent") }
        try expect(post.httpMethod == "POST", "upload should use POST")
        try expect(post.value(forHTTPHeaderField: "apikey") == key,
                   "upload should use the apikey header")
        try expect(post.value(forHTTPHeaderField: "Authorization") == nil,
                   "upload should not use a Bearer token")
        try expect(post.value(forHTTPHeaderField: "Prefer") == "return=representation",
                   "upload should ask PostgREST to return the inserted row")

        let body = try requestBody(post)
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        try expect(json?["title"] as? String == "Contract Riff", "the title should be trimmed")
        try expect(json?["author"] as? String == "Anonymous", "a blank author should be anonymous")
        try expect(json?["tab_text"] as? String == submission.tabText,
                   "the encoded body should use tab_text")
        try expect(json?["capo"] as? Int == 2, "the encoded body should carry capo")
        try expect(json?["transpose"] as? Int == 1, "the encoded body should carry transpose")
        try expect(json?["max_fret"] as? Int == 17, "the encoded body should use max_fret")
        try expect(json?["voice"] as? String == "melody", "the voice should be preserved")
        try expect(json?["note_count"] as? Int == 2, "the encoded body should use note_count")
        try expect(json?["schema_version"] as? Int == CommunityLimits.schemaVersion,
                   "the encoded body should carry the schema version")

        StubURLProtocol.handler = { _ in (401, Data()) }
        do {
            _ = try await service.fetch()
            throw TestFailure("a 401 should fail")
        } catch let error as CommunityError {
            try expect(error == .configuration, "a 401 should map to configuration")
        }

        StubURLProtocol.handler = { _ in (500, Data()) }
        do {
            _ = try await service.upload(submission)
            throw TestFailure("a 500 should fail")
        } catch let error as CommunityError {
            try expect(error == .uploadFailed, "a 500 upload should map to uploadFailed")
        }

        StubURLProtocol.handler = { _ in (429, Data()) }
        do {
            _ = try await service.upload(submission)
            throw TestFailure("a 429 should fail")
        } catch let error as CommunityError {
            try expect(error == .rateLimited,
                       "a rate-limited upload should map to rateLimited")
        }

        try await pagination(service)
        try await pageBoundary(service)
        try await ordering(service)
        try pageTokenQuery()
    }

    // MARK: - Pagination

    /// The feed asks for one row beyond the page. The extra row proves another
    /// page exists, is not shown, and becomes the first row of the next page.
    private static func pagination(_ service: SupabaseCommunityService) async throws {
        let firstPage = feedRows(count: CommunityLimits.pageSize + 1)
        let secondPage = feedRows(count: 1, startingAt: CommunityLimits.pageSize)
        var requests: [URLRequest] = []
        StubURLProtocol.handler = { request in
            requests.append(request)
            let body = requests.count == 1 ? firstPage : secondPage
            return (200, Data(body.utf8))
        }

        let first = try await service.fetch()
        try expect(first.tabs.count == CommunityLimits.pageSize,
                   "the probe row should not be shown")
        try expect(first.tabs.first?.id == feedID(CommunityLimits.pageSize + 1),
                   "the newest row should lead the page")
        try expect(first.tabs.last?.id == feedID(2),
                   "the page should end on the sixtieth row")
        guard let token = first.next else {
            throw TestFailure("a full page should return a next-page token")
        }
        guard case .supabase(let cursor) = token else {
            throw TestFailure("the free feed should return a Supabase token")
        }
        try expect(cursor.createdAt == feedTimestamp(CommunityLimits.pageSize - 1),
                   "the cursor should keep the last shown row's timestamp text")
        try expect(cursor.id == feedID(2),
                   "the cursor should carry the last shown row's id")

        let second = try await service.fetch(after: token)
        try expect(second.tabs.map(\.id) == [feedID(1)],
                   "the probe row should be the first row on the next page")
        try expect(second.next == nil, "a short page should end the feed")
        try expect(requests.count == 2, "Load more should make one request")

        guard requests.count == 2,
              let firstURL = requests[0].url,
              let secondURL = requests[1].url
        else {
            throw TestFailure("expected two page requests")
        }
        let firstQuery = queryValues(from: firstURL)
        try expect(firstQuery["order"] == "created_at.desc,id.desc",
                   "the first page should order by timestamp and id")
        try expect(firstQuery["limit"] == String(CommunityLimits.pageSize + 1),
                   "the first page should ask for a probe row")
        try expect(firstQuery["or"] == nil, "the first page should send no cursor")

        let secondQuery = queryValues(from: secondURL)
        let cursorTimestamp = feedTimestamp(CommunityLimits.pageSize - 1)
        let expected = "(created_at.lt.\(cursorTimestamp),"
            + "and(created_at.eq.\(cursorTimestamp),id.lt.\(feedID(2))))"
        try expect(secondQuery["or"] == expected,
                   "the next page should filter strictly below the cursor")
        let encoded = URLComponents(url: secondURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        try expect(encoded.contains("%2B"),
                   "the timestamp's plus offset should be percent-encoded")
    }

    /// Exactly 60 rows means the feed is finished; `next` must stay nil even
    /// though the page is full.
    private static func pageBoundary(_ service: SupabaseCommunityService) async throws {
        StubURLProtocol.handler = { _ in
            (200, Data(feedRows(count: CommunityLimits.pageSize).utf8))
        }
        let page = try await service.fetch()
        try expect(page.tabs.count == CommunityLimits.pageSize,
                   "a full last page should still be shown")
        try expect(page.next == nil,
                   "a full page without a probe row should end the feed")
    }

    /// PostgREST returns the page in `created_at desc, id desc` order; the
    /// client must not re-sort it. The older row comes first on purpose, so a
    /// re-added date-only `sorted` would flip the fixture and fail.
    private static func ordering(_ service: SupabaseCommunityService) async throws {
        let older = feedID(CommunityLimits.pageSize)
        let newer = feedID(CommunityLimits.pageSize + 1)
        let outOfOrder = """
        [{"id":"\(older)","title":"Older","author":"Tester","tab_text":"e|--0--|","created_at":"\(feedTimestamp(1))","capo":0,"transpose":0,"max_fret":17,"voice":"fullMix","note_count":1,"schema_version":2},{"id":"\(newer)","title":"Newer","author":"Tester","tab_text":"e|--0--|","created_at":"\(feedTimestamp(0))","capo":0,"transpose":0,"max_fret":17,"voice":"fullMix","note_count":1,"schema_version":2}]
        """
        StubURLProtocol.handler = { _ in (200, Data(outOfOrder.utf8)) }
        let page = try await service.fetch()
        try expect(page.tabs.map(\.id) == [older, newer],
                   "the service should preserve the response order instead of re-sorting")
    }

    private static func pageTokenQuery() throws {
        let cursor = CommunityFeedCursor(
            createdAt: "2026-12-06T23:24:56.712858+00:00",
            id: "11111111-1111-1111-1111-111111111111"
        )
        let encoded = SupabaseCommunityService.pageQuery(after: cursor)
        let values = queryValues(from: "https://example.test/?" + encoded)
        try expect(values["order"] == "created_at.desc,id.desc",
                   "the page query should sort by both keys")
        try expect(values["limit"] == String(CommunityLimits.pageSize + 1),
                   "the page query should ask for a probe row")
        try expect(values["or"] == "(created_at.lt.2026-12-06T23:24:56.712858+00:00,and(created_at.eq.2026-12-06T23:24:56.712858+00:00,id.lt.11111111-1111-1111-1111-111111111111))",
                   "the cursor should become a strict older-than filter")
        try expect(values["select"] == "*", "the page query should select public rows")
        try expect(encoded.contains("%2B"),
                   "a plus offset should be percent-encoded in the page query")

        let firstValues = queryValues(from: "https://example.test/?"
            + SupabaseCommunityService.pageQuery(after: nil))
        try expect(firstValues["or"] == nil,
                   "the first page should have no cursor filter")
    }

    /// Rows in `created_at desc, id desc` order. The id number descends with the
    /// timestamp, matching the server's secondary sort key.
    private static func feedRows(count: Int, startingAt start: Int = 0) -> String {
        let rows = (start..<(start + count)).map { index in
            let id = feedID(CommunityLimits.pageSize + 1 - index)
            return """
            {"id":"\(id)","title":"Tab \(index)","author":"Tester","tab_text":"e|--0--|","created_at":"\(feedTimestamp(index))","capo":0,"transpose":0,"max_fret":17,"voice":"fullMix","note_count":1,"schema_version":2}
            """
        }
        return "[" + rows.joined(separator: ",") + "]"
    }

    /// A full second between rows, so a re-added Date sort cannot be rescued by
    /// formatters that truncate fractional seconds to milliseconds.
    private static func feedTimestamp(_ index: Int) -> String {
        let total = 23 * 3_600 + 24 * 60 + 56 - index
        let hour = total / 3_600
        let minute = (total % 3_600) / 60
        let second = total % 60
        return String(
            format: "2026-12-06T%02d:%02d:%02d.712858+00:00",
            hour,
            minute,
            second
        )
    }

    private static func feedID(_ number: Int) -> String {
        String(format: "11111111-1111-1111-1111-%012d", number)
    }

    private static func queryValues(from url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private static func queryValues(from urlString: String) -> [String: String] {
        guard let url = URL(string: urlString) else { return [:] }
        return queryValues(from: url)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func requestBody(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            throw TestFailure("the request has no body")
        }
        stream.open()
        defer { stream.close() }

        var data = Data()
        let capacity = 1_024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: capacity)
            if count < 0 {
                throw stream.streamError ?? TestFailure("the request body stream failed")
            }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure(message) }
    }
}

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let handler = Self.handler else {
                throw TestFailure("no URLProtocol handler")
            }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
