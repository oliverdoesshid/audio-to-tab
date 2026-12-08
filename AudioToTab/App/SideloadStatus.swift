import Foundation

/// One published build from the SideStore source.
struct AppcastBuild: Equatable {
    let version: String
    let build: Int
    let downloadURL: URL?
}

enum AppcastBuildError: Error {
    case malformed
    case noVersions
}

enum AppcastBuildParser {
    /// Reads the first app and its first version. The source generator writes
    /// exactly one of each, newest first, and SideStore reads the same entry.
    static func latest(from data: Data) throws -> AppcastBuild {
        let source: Source
        do {
            source = try JSONDecoder().decode(Source.self, from: data)
        } catch {
            throw AppcastBuildError.malformed
        }
        guard let version = source.apps.first?.versions.first else {
            throw AppcastBuildError.noVersions
        }
        guard let build = Int(version.buildVersion), build > 0 else {
            throw AppcastBuildError.malformed
        }
        return AppcastBuild(
            version: version.version,
            build: build,
            downloadURL: version.downloadURL.flatMap(URL.init(string:))
        )
    }

    private struct Source: Decodable {
        let apps: [Entry]
    }

    private struct Entry: Decodable {
        let versions: [Version]
    }

    private struct Version: Decodable {
        let version: String
        let buildVersion: String
        let downloadURL: String?
    }
}

/// The embedded signing profile. SideStore re-signs the app, so a sideload
/// install carries one; TestFlight and App Store builds do not.
enum ProvisioningProfile {
    static func expirationDate(from data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(
                of: Data("</plist>".utf8),
                in: start.lowerBound..<data.endIndex
              )
        else { return nil }
        let plist = Data(data[start.lowerBound..<end.upperBound])
        guard let object = try? PropertyListSerialization.propertyList(
            from: plist,
            options: [],
            format: nil
        ) else { return nil }
        return (object as? [String: Any])?["ExpirationDate"] as? Date
    }

    static func embeddedExpiration(in bundle: Bundle) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return expirationDate(from: data)
    }
}

struct SideloadStatus: Equatable {
    enum Update: Equatable {
        case available(AppcastBuild)
        case current
        case unknown
    }

    enum Signature: Equatable {
        case daysLeft(Int)
        case expired
        case unknown
    }

    /// A free Apple ID signs for 7 days. Warn with this many days left so the
    /// refresh can happen before the app stops opening.
    static let expiryWarningDays = 2

    let installedVersion: String
    let installedBuild: Int
    let update: Update
    let signature: Signature

    var installedLabel: String {
        "\(installedVersion) (\(installedBuild))"
    }

    var isUpdateAvailable: Bool {
        if case .available = update { return true }
        return false
    }

    var isExpiryWarning: Bool {
        switch signature {
        case .daysLeft(let days):
            return days <= Self.expiryWarningDays
        case .expired:
            return true
        case .unknown:
            return false
        }
    }

    var needsAttention: Bool {
        isUpdateAvailable || isExpiryWarning
    }

    static func daysLeft(until date: Date, now: Date) -> Int {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return 0 }
        return Int(ceil(seconds / 86_400))
    }

    static func evaluate(
        installedVersion: String,
        installedBuild: Int,
        latest: AppcastBuild?,
        expiresAt: Date?,
        now: Date
    ) -> SideloadStatus {
        let update: Update
        if let latest {
            update = latest.build > installedBuild
                ? Update.available(latest)
                : Update.current
        } else {
            update = Update.unknown
        }

        let signature: Signature
        if let expiresAt {
            signature = expiresAt > now
                ? Signature.daysLeft(daysLeft(until: expiresAt, now: now))
                : Signature.expired
        } else {
            signature = Signature.unknown
        }

        return SideloadStatus(
            installedVersion: installedVersion,
            installedBuild: installedBuild,
            update: update,
            signature: signature
        )
    }
}

enum SideloadStatusLoader {
    static let appcastKey = "SideloadAppcastURL"

    static func appcastURL(in bundle: Bundle) -> URL? {
        guard let raw = bundle.object(forInfoDictionaryKey: appcastKey) as? String,
              let url = URL(string: raw),
              url.scheme == "https"
        else { return nil }
        return url
    }

    static func installed(in bundle: Bundle) -> (version: String, build: Int) {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let rawBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return (version, Int(rawBuild) ?? 0)
    }

    /// Returns nil for builds without a source URL, so the notice stays out of
    /// the TestFlight and App Store screens.
    static func load(
        bundle: Bundle = .main,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> SideloadStatus? {
        guard let url = appcastURL(in: bundle) else { return nil }
        let installed = installed(in: bundle)
        let latest = await fetch(url: url, session: session)
        return SideloadStatus.evaluate(
            installedVersion: installed.version,
            installedBuild: installed.build,
            latest: latest,
            expiresAt: ProvisioningProfile.embeddedExpiration(in: bundle),
            now: now
        )
    }

    private static func fetch(url: URL, session: URLSession) async -> AppcastBuild? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode)
            else { return nil }
            return try AppcastBuildParser.latest(from: data)
        } catch {
            return nil
        }
    }
}
