import Foundation

@main
struct SideloadStatusTests {
    static func main() async {
        do {
            try await run()
            print("PASS  sideload update notice: appcast, installed version, signature days, reminders and warnings")
        } catch {
            fatalError("Sideload status tests failed: \(error)")
        }
    }

    private static func run() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let appcast = Data("""
        {"apps":[{"bundleIdentifier":"com.oliverdoesshid.audiototab.sideload","versions":[{"version":"1.0","buildVersion":"23","downloadURL":"https://example.com/AudioToTabSideload-23.ipa"}]}]}
        """.utf8)
        let latest = try AppcastBuildParser.latest(from: appcast)
        try expect(latest.build == 23, "the newest build number must parse")
        try expect(latest.version == "1.0", "the marketing version must parse")

        _ = try AppcastBuildParser.latest(
            from: appcast,
            expecting: "com.oliverdoesshid.audiototab.sideload"
        )
        var mismatched = false
        do {
            _ = try AppcastBuildParser.latest(from: appcast, expecting: "com.example.other")
        } catch {
            mismatched = true
        }
        try expect(mismatched, "a source for another bundle must be rejected")

        for (json, label) in [
            ("{\"apps\":[]}", "an empty app list"),
            ("{\"apps\":[{\"versions\":[]}]}", "an empty version list"),
            ("{\"apps\":[{\"versions\":[{\"version\":\"1.0\",\"buildVersion\":\"x\"}]}]}", "a non-numeric build"),
            ("not json", "malformed JSON"),
        ] {
            var threw = false
            do {
                _ = try AppcastBuildParser.latest(from: Data(json.utf8))
            } catch {
                threw = true
            }
            try expect(threw, "\(label) must be rejected")
        }

        let newer = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 9,
            latest: latest,
            expiresAt: nil,
            now: now
        )
        try expect(newer.isUpdateAvailable, "build 9 must see build 23 as newer")
        try expect(newer.needsAttention, "an available update must ask for attention")
        try expect(!newer.isExpiryWarning, "a missing profile must not look like an expiry warning")
        try expect(newer.installedLabel == "1.0 (9)", "the installed label must carry version and build")

        let same = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 23,
            latest: latest,
            expiresAt: nil,
            now: now
        )
        try expect(!same.isUpdateAvailable, "the published build must not be an update")
        if case .current = same.update {} else {
            throw TestFailure("an equal build must read as current")
        }

        let offline = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 23,
            latest: nil,
            expiresAt: nil,
            now: now
        )
        if case .unknown = offline.update {} else {
            throw TestFailure("a failed fetch must read as unknown")
        }

        let pending = SideloadStatus.checking(
            installedVersion: "1.0",
            installedBuild: 23,
            expiresAt: now.addingTimeInterval(86_400),
            now: now
        )
        if case .checking = pending.update {} else {
            throw TestFailure("the local half must read as checking")
        }
        try expect(!pending.isUpdateAvailable, "a pending check is not an available update")
        try expect(pending.isExpiryWarning, "the local half must warn without a network result")

        let kept = SideloadStatus.merging(previous: newer, refreshed: offline)
        try expect(kept.isUpdateAvailable, "a failed refresh must keep a known update warning")
        if case .available(let keptBuild) = kept.update {
            try expect(keptBuild.build == 23, "the kept warning must name the same build")
        } else {
            throw TestFailure("a kept warning must stay available")
        }
        let cleared = SideloadStatus.merging(previous: newer, refreshed: same)
        try expect(!cleared.isUpdateAvailable, "a fresh current answer must clear the old warning")
        let firstFailed = SideloadStatus.merging(previous: nil, refreshed: offline)
        if case .unknown = firstFailed.update {} else {
            throw TestFailure("a first failed check must read as unknown")
        }
        let checkingFailed = SideloadStatus.merging(previous: pending, refreshed: offline)
        if case .unknown = checkingFailed.update {} else {
            throw TestFailure("a failed first check must stop checking")
        }

        try expect(SideloadStatus.daysLeft(until: now.addingTimeInterval(6.2 * 86_400), now: now) == 7,
                   "6.2 days must round up to 7")
        try expect(SideloadStatus.daysLeft(until: now.addingTimeInterval(2 * 86_400), now: now) == 2,
                   "exactly 2 days must stay 2")
        try expect(SideloadStatus.daysLeft(until: now.addingTimeInterval(-60), now: now) == 0,
                   "a past date must report 0 days")

        let fiveDays = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 23,
            latest: latest,
            expiresAt: now.addingTimeInterval(5 * 86_400),
            now: now
        )
        if case .daysLeft(let days) = fiveDays.signature {
            try expect(days == 5, "5 days left must read as 5")
        } else {
            throw TestFailure("a future profile must report days left")
        }
        try expect(!fiveDays.isExpiryWarning, "5 days left must not warn")

        let twoDays = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 23,
            latest: latest,
            expiresAt: now.addingTimeInterval(1.5 * 86_400),
            now: now
        )
        try expect(twoDays.isExpiryWarning, "2 days left must warn")
        try expect(twoDays.needsAttention, "an expiry warning must ask for attention")

        let expired = SideloadStatus.evaluate(
            installedVersion: "1.0",
            installedBuild: 23,
            latest: latest,
            expiresAt: now.addingTimeInterval(-3_600),
            now: now
        )
        if case .expired = expired.signature {} else {
            throw TestFailure("a past expiry must read as expired")
        }
        try expect(expired.isExpiryWarning, "an expired signature must warn")

        try testEmbeddedProfile(now: now)
        try testSignatureReminders(now: now)
        try await testAppcastFetch(now: now)
        try testSideloadOnlyGate(now: now)
    }

    private static func testEmbeddedProfile(now: Date) throws {
        let expiry = now.addingTimeInterval(4 * 86_400)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["ExpirationDate": expiry, "Name": "Audio to Tab"],
            format: .xml,
            options: 0
        )
        var blob = Data("CMS-BLOB".utf8)
        blob.append(plist)
        blob.append(Data("CMS-TRAILER".utf8))
        let parsed = ProvisioningProfile.expirationDate(from: blob)
        try expect(
            parsed != nil
                && abs((parsed?.timeIntervalSince1970 ?? 0) - expiry.timeIntervalSince1970) < 0.001,
            "the profile expiration must parse out of the CMS wrapper"
        )
        try expect(ProvisioningProfile.expirationDate(from: Data("no plist".utf8)) == nil,
                   "a profile without a plist must not invent an expiry")
        let withoutExpiry = try PropertyListSerialization.data(
            fromPropertyList: ["Name": "Audio to Tab"],
            format: .xml,
            options: 0
        )
        try expect(ProvisioningProfile.expirationDate(from: withoutExpiry) == nil,
                   "a profile without ExpirationDate must not invent an expiry")
    }

    private static func testSignatureReminders(now: Date) throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!

        let expiry = now.addingTimeInterval(7 * 86_400)
        let reminders = SignatureReminder.reminders(expiresAt: expiry, now: now, calendar: utc)
        try expect(reminders.count == 2, "a seven-day signature must schedule two reminders")
        try expect(reminders[0].id == SignatureReminder.twoDayID,
                   "the first reminder must be the two-day one")
        try expect(reminders[0].daysBefore == 2, "the first reminder must be two days before expiry")
        let twoDayNine = try require(
            utc.date(bySettingHour: 9, minute: 0, second: 0, of: expiry.addingTimeInterval(-2 * 86_400)),
            "9 a.m. must resolve"
        )
        try expect(reminders[0].fireDate == twoDayNine,
                   "the two-day reminder must fire at 9 a.m. local")
        try expect(reminders[1].id == SignatureReminder.oneDayID,
                   "the second reminder must be the one-day one")
        try expect(reminders[1].daysBefore == 1, "the second reminder must be one day before expiry")
        let oneDayNine = try require(
            utc.date(bySettingHour: 9, minute: 0, second: 0, of: expiry.addingTimeInterval(-86_400)),
            "9 a.m. must resolve"
        )
        try expect(reminders[1].fireDate == oneDayNine,
                   "the one-day reminder must fire at 9 a.m. local")
        try expect(reminders[0].title.contains("2 days"), "the two-day title must name two days")
        try expect(reminders[1].title.contains("1 day"), "the one-day title must name one day")
        try expect(
            reminders.allSatisfy { $0.body.contains("Open SideStore") },
            "each reminder must say how to refresh"
        )
        let text = SignatureReminder.expiryText(expiry)
        try expect(
            reminders.allSatisfy { $0.body.contains(text) },
            "each reminder body must name the exact expiry"
        )
        let fixed = SignatureReminder.expiryText(
            expiry,
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        try expect(fixed.contains("2027") && fixed.contains("8:00"),
                   "the expiry text must carry the date and time")

        let late = SignatureReminder.reminders(
            expiresAt: now.addingTimeInterval(1.5 * 86_400),
            now: now,
            calendar: utc
        )
        try expect(late.count == 1 && late[0].id == SignatureReminder.oneDayID,
                   "after the two-day 9 a.m. only the one-day reminder remains")
        try expect(
            abs(late[0].fireDate.timeIntervalSince(now.addingTimeInterval(3_600))) < 0.001,
            "the remaining reminder must fire at 9 a.m. today"
        )

        let nineAM = try require(
            utc.date(bySettingHour: 9, minute: 0, second: 0, of: now),
            "9 a.m. must resolve"
        )
        let boundary = SignatureReminder.reminders(
            expiresAt: nineAM.addingTimeInterval(2 * 86_400),
            now: nineAM,
            calendar: utc
        )
        try expect(boundary.count == 1 && boundary[0].id == SignatureReminder.oneDayID,
                   "a 9 a.m. that is now must not be scheduled")

        let expired = SignatureReminder.reminders(
            expiresAt: now.addingTimeInterval(-60),
            now: now,
            calendar: utc
        )
        try expect(expired.isEmpty, "an expired signature must not schedule reminders")
        try expect(Set(SignatureReminder.identifiers).count == 2,
                   "the two reminder identifiers must be distinct")
    }

    /// Exercises the real URLSession loader with a URLProtocol stub, so no
    /// request reaches the network.
    private static func testAppcastFetch(now: Date) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppcastFetchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeInfo([
            "CFBundleIdentifier": "com.oliverdoesshid.audiototab.sideload",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "9",
            "SideloadAppcastURL": "https://example.com/appcast.json",
        ], to: root)
        let bundle = try require(Bundle(url: root), "a bundle must load")

        let appcast = Data("""
        {"apps":[{"bundleIdentifier":"com.oliverdoesshid.audiototab.sideload","versions":[{"version":"1.0","buildVersion":"23","downloadURL":"https://example.com/AudioToTabSideload-23.ipa"}]}]}
        """.utf8)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            StubURLProtocol.handler = nil
            StubURLProtocol.requests = []
            session.invalidateAndCancel()
        }

        let success = try await fetchStatus(
            bundle: bundle,
            session: session,
            now: now
        ) { _ in (200, appcast) }
        try expect(success.isUpdateAvailable, "a 200 response must expose the newer build")
        if case .available(let latest) = success.update {
            try expect(latest.build == 23, "the fetched build must be carried through")
        } else {
            throw TestFailure("a 200 response must read as an available update")
        }

        let bad = try await fetchStatus(
            bundle: bundle,
            session: session,
            now: now
        ) { _ in (500, Data()) }
        if case .unknown = bad.update {} else {
            throw TestFailure("a 500 response must read as unknown")
        }
        try expect(!bad.isUpdateAvailable, "a 500 response must not report an update")

        // A timed-out request reaches the loader's catch path immediately; a real
        // 15-second timeout would only slow the test down.
        let timeout = try await fetchStatus(
            bundle: bundle,
            session: session,
            now: now
        ) { _ in throw URLError(.timedOut) }
        if case .unknown = timeout.update {} else {
            throw TestFailure("a timeout must read as unknown")
        }
        try expect(!timeout.isUpdateAvailable, "a timeout must not report an update")
    }

    private static func fetchStatus(
        bundle: Bundle,
        session: URLSession,
        now: Date,
        handler: @escaping (URLRequest) throws -> (Int, Data)
    ) async throws -> SideloadStatus {
        StubURLProtocol.requests = []
        StubURLProtocol.handler = handler
        let status = try require(
            await SideloadStatusLoader.load(bundle: bundle, session: session, now: now),
            "the loader must return a local status"
        )
        try expect(StubURLProtocol.requests.count == 1, "each fetch must make one request")
        try expect(
            StubURLProtocol.requests.first?.url?.absoluteString == "https://example.com/appcast.json",
            "each fetch must request the appcast URL"
        )
        StubURLProtocol.requests = []
        return status
    }

    /// The notice must appear only for the sideload bundle, which is the only
    /// one that carries the source URL.
    private static func testSideloadOnlyGate(now: Date) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SideloadStatusTests-\(UUID().uuidString)")
        let sideload = root.appendingPathComponent("sideload")
        let plain = root.appendingPathComponent("plain")
        try FileManager.default.createDirectory(at: sideload, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeInfo([
            "CFBundleIdentifier": "com.oliverdoesshid.audiototab.sideload",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "23",
            "SideloadAppcastURL": "https://example.com/appcast.json",
        ], to: sideload)
        try writeInfo([
            "CFBundleIdentifier": "com.oliverdoesshid.audiototab",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "23",
        ], to: plain)
        // A development or TestFlight bundle can carry an embedded profile too.
        // The source URL, not the profile, is the sideload gate.
        let profile = try PropertyListSerialization.data(
            fromPropertyList: ["ExpirationDate": now.addingTimeInterval(4 * 86_400)],
            format: .xml,
            options: 0
        )
        try profile.write(to: plain.appendingPathComponent("embedded.mobileprovision"))
        let resources = plain.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try profile.write(to: resources.appendingPathComponent("embedded.mobileprovision"))

        let sideloadBundle = try require(Bundle(url: sideload), "a sideload bundle must load")
        try expect(SideloadStatusLoader.appcastURL(in: sideloadBundle) != nil,
                   "a sideload bundle must expose the source")
        let installed = SideloadStatusLoader.installed(in: sideloadBundle)
        try expect(installed.version == "1.0" && installed.build == 23,
                   "the installed version and build must come from the bundle")
        try expect(SideloadStatusLoader.pending(in: sideloadBundle, now: now) != nil,
                   "a sideload bundle must show the notice before the source answers")
        try expect(SideloadStatusLoader.isSideloadBuild(in: sideloadBundle),
                   "a bundle with the source URL must pass the reminder gate")

        let plainBundle = try require(Bundle(url: plain), "a plain bundle must load")
        try expect(ProvisioningProfile.embeddedExpiration(in: plainBundle) != nil,
                   "the plain bundle must carry the profile")
        try expect(SideloadStatusLoader.appcastURL(in: plainBundle) == nil,
                   "a bundle without the key must have no source")
        try expect(!SideloadStatusLoader.isSideloadBuild(in: plainBundle),
                   "a normal bundle with a profile must not pass the reminder gate")
        try expect(SideloadStatusLoader.pending(in: plainBundle, now: now) == nil,
                   "a TestFlight bundle must not show the notice")
    }

    private static func writeInfo(_ info: [String: Any], to directory: URL) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: info,
            format: .xml,
            options: 0
        )
        let contents = directory.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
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

private final class StubURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (status, data) = try handler(request)
            guard let url = request.url,
                  let response = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                  ) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
