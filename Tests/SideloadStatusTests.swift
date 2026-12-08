import Foundation

@main
struct SideloadStatusTests {
    static func main() {
        do {
            try run()
            print("PASS  sideload update notice: appcast, installed version, signature days and warnings")
        } catch {
            fatalError("Sideload status tests failed: \(error)")
        }
    }

    private static func run() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let appcast = Data("""
        {"apps":[{"versions":[{"version":"1.0","buildVersion":"23","downloadURL":"https://example.com/AudioToTabSideload-23.ipa"}]}]}
        """.utf8)
        let latest = try AppcastBuildParser.latest(from: appcast)
        try expect(latest.build == 23, "the newest build number must parse")
        try expect(latest.version == "1.0", "the marketing version must parse")
        try expect(latest.downloadURL?.lastPathComponent == "AudioToTabSideload-23.ipa",
                   "the IPA URL must parse")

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

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw TestFailure(message)
        }
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String

        init(_ message: String) {
            self.message = message
        }

        var description: String { message }
    }
}
