import Foundation

/// A free-account community backend. CloudKit is unavailable without a paid
/// Apple team, so the sideload build reads and writes the same public tab data
/// through Supabase's REST endpoint instead.
///
/// The project URL and public publishable key are read from Info.plist. The
/// publishable key is a public client credential; never use a secret or
/// service-role key in the app.
struct SupabaseCommunityService: CommunityFeedService, Sendable {
    private static let tablePath = "rest/v1/community_tabs"

    private let configuration: Configuration?
    private let session: URLSession

    init(session: URLSession = .shared) {
        configuration = Self.bundleConfiguration
        self.session = session
    }

    /// Injection point for the compiled contract test. The app uses the
    /// Info.plist initializer; the test supplies a URL, a fake key and a
    /// URLProtocol-backed URLSession.
    init(url: URL, key: String, session: URLSession = .shared) {
        configuration = Configuration(url: url, key: key)
        self.session = session
    }

    func fetch(after token: CommunityPageToken? = nil) async throws -> CommunityPage {
        guard let configuration else {
            throw CommunityError.configuration
        }

        let cursor: CommunityFeedCursor?
        switch token {
        case .some(.supabase(let value)):
            cursor = value
        case .some(.cloudKit):
            throw CommunityError.fetchFailed
        case .none:
            cursor = nil
        }

        var components = URLComponents(
            url: configuration.url.appendingPathComponent(Self.tablePath),
            resolvingAgainstBaseURL: false
        )
        components?.percentEncodedQuery = Self.pageQuery(after: cursor)
        guard let url = components?.url else {
            throw CommunityError.configuration
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        Self.authorize(&request, key: configuration.key)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await send(request)
        try Self.check(response, uploading: false)

        let rows: [Row]
        do {
            rows = try Self.decoder.decode([Row].self, from: data)
        } catch {
            throw CommunityError.fetchFailed
        }

        // Ask for one row beyond the page. Its presence is the reliable signal
        // that another page exists; it is not shown, and the next request starts
        // after the last shown row so it comes back first.
        let pageRows = Array(rows.prefix(CommunityLimits.pageSize))
        let next: CommunityPageToken?
        if rows.count > CommunityLimits.pageSize, let last = pageRows.last {
            next = .supabase(
                CommunityFeedCursor(createdAt: last.createdAt, id: last.id)
            )
        } else {
            next = nil
        }
        // Keep PostgREST's `created_at desc, id desc` order. Re-sorting here
        // would drop the id tiebreak and could disagree with the cursor row.
        return CommunityPage(tabs: pageRows.compactMap(\.tab), next: next)
    }

    /// The PostgREST query for one page. Internal so the compiled contract test
    /// can assert the token and ordering without a network stub.
    static func pageQuery(after cursor: CommunityFeedCursor?) -> String {
        var parts = [
            "select=" + percentEncode("*"),
            "order=" + percentEncode("created_at.desc,id.desc"),
            "limit=\(CommunityLimits.pageSize + 1)"
        ]
        if let cursor {
            // The tuple comparison keeps the id tiebreak: rows sharing the
            // cursor's timestamp still page by descending id.
            let filter = "(created_at.lt.\(cursor.createdAt),"
                + "and(created_at.eq.\(cursor.createdAt),id.lt.\(cursor.id)))"
            parts.append("or=" + percentEncode(filter))
        }
        return parts.joined(separator: "&")
    }

    /// URLComponents leaves `+` alone in a query value, where a server may read
    /// it as a space. Encode everything outside RFC 3986's unreserved set so a
    /// timestamp's `+00:00` offset reaches PostgREST as a plus.
    private static func percentEncode(_ value: String) -> String {
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    func upload(_ submission: CommunitySubmission) async throws -> CommunityTab {
        guard let configuration else {
            throw CommunityError.configuration
        }

        let url = configuration.url.appendingPathComponent(Self.tablePath)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        Self.authorize(&request, key: configuration.key)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")

        do {
            request.httpBody = try Self.encoder.encode(InsertRow(submission))
        } catch {
            throw CommunityError.uploadFailed
        }

        let (data, response) = try await send(request)
        try Self.check(response, uploading: true)

        let rows: [Row]
        do {
            rows = try Self.decoder.decode([Row].self, from: data)
        } catch {
            throw CommunityError.uploadFailed
        }
        guard let tab = rows.first?.tab else {
            throw CommunityError.uploadFailed
        }
        return tab
    }

    // MARK: - Configuration

    private struct Configuration: Sendable {
        let url: URL
        let key: String
    }

    private static var bundleConfiguration: Configuration? {
        guard let rawURL = Bundle.main.object(forInfoDictionaryKey: "SupabaseURL") as? String,
              let rawKey = Bundle.main.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String
        else { return nil }

        let urlString = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty, !key.isEmpty, let url = URL(string: urlString) else {
            return nil
        }
        return Configuration(url: url, key: key)
    }

    // MARK: - HTTP

    /// Publishable keys are opaque, not JWTs. PostgREST authenticates the
    /// `anon` role from the `apikey` header alone; a Bearer header is only for
    /// a signed-in user's access token.
    private static func authorize(_ request: inout URLRequest, key: String) {
        request.setValue(key, forHTTPHeaderField: "apikey")
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CommunityError.network
            }
            return (data, http)
        } catch let error as CommunityError {
            throw error
        } catch {
            throw CommunityError.network
        }
    }

    private static func check(_ response: HTTPURLResponse, uploading: Bool) throws {
        guard (200..<300).contains(response.statusCode) else {
            switch response.statusCode {
            case 401, 403, 404:
                throw CommunityError.configuration
            case 429:
                if uploading {
                    throw CommunityError.rateLimited
                }
                throw CommunityError.unavailable
            default:
                throw uploading ? CommunityError.uploadFailed : CommunityError.fetchFailed
            }
        }
    }

    // MARK: - Wire formats

    private struct InsertRow: Encodable {
        let title: String
        let author: String
        let tabText: String
        let capo: Int
        let transpose: Int
        let maxFret: Int
        let voice: String
        let noteCount: Int
        let schemaVersion: Int

        init(_ submission: CommunitySubmission) {
            title = submission.title
            author = submission.author
            tabText = submission.tabText
            capo = submission.capo
            transpose = submission.transpose
            maxFret = submission.maxFret
            voice = submission.voice
            noteCount = submission.noteCount
            schemaVersion = CommunityLimits.schemaVersion
        }
    }

    private struct Row: Decodable {
        let id: String
        let title: String
        let author: String?
        let tabText: String
        /// The exact PostgREST timestamp, kept for the next page's cursor.
        let createdAt: String
        let capo: Int
        let transpose: Int
        let maxFret: Int
        let voice: String
        let noteCount: Int
        let schemaVersion: Int

        var tab: CommunityTab? {
            let cleanAuthor = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let createdAtDate = SupabaseCommunityService.parseDate(createdAt),
                  schemaVersion == CommunityLimits.schemaVersion,
                  noteCount > 0,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  CommunityLimits.characterCount(title) <= CommunityLimits.maxTitleCharacters,
                  CommunityLimits.characterCount(cleanAuthor) <= CommunityLimits.maxAuthorCharacters,
                  !tabText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (0...CommunityLimits.maximumCapo).contains(capo),
                  (0...CommunityLimits.maximumTranspose).contains(transpose),
                  (12...24).contains(maxFret),
                  voice == "fullMix" || voice == "melody"
            else { return nil }

            return CommunityTab(
                id: id,
                title: title,
                author: cleanAuthor.isEmpty ? "Anonymous" : cleanAuthor,
                tabText: tabText,
                createdAt: createdAtDate,
                capo: capo,
                transpose: transpose,
                maxFret: maxFret,
                voice: voice,
                noteCount: noteCount
            )
        }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }

    /// Postgres can return six fractional digits, which ISO8601DateFormatter
    /// does not reliably parse. Try it as-is, then trim the fraction to three.
    /// The row keeps the raw string for the cursor; this only produces the
    /// display date and rejects malformed timestamps.
    private static func parseDate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) {
            return date
        }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: string) {
            return date
        }

        guard let dot = string.firstIndex(of: "."),
              let zone = string[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" })
        else { return nil }
        let fraction = string[string.index(after: dot)..<zone].prefix(3)
        let normalized = String(string[..<dot]) + "." + fraction + String(string[zone...])
        return fractional.date(from: normalized) ?? plain.date(from: normalized)
    }
}
