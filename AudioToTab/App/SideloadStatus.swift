import Foundation

/// The install file must be an HTTPS IPA, the rule the source generator
/// enforces too. A bad link is dropped, so the card can fall back to SideStore
/// instead of hiding the build.
private func isInstallFileURL(_ url: URL) -> Bool {
    url.scheme == "https" && url.path.lowercased().hasSuffix(".ipa")
}

/// One published build from the SideStore source.
struct AppcastBuild: Equatable {
    let version: String
    let build: Int
    /// The install file for the one-tap SideStore link. Nil when the source
    /// omits it or points somewhere unexpected; the card then opens SideStore
    /// instead of linking straight to the file.
    let downloadURL: URL?
}

enum AppcastBuildError: Error {
    case malformed
}

enum AppcastBuildParser {
    /// Reads the first app and its first version. The source generator writes
    /// exactly one of each, newest first, and SideStore reads the same entry.
    /// When `bundleIdentifier` is given, the source must describe that app, so
    /// a moved or redirected source cannot advertise another app's build.
    static func latest(
        from data: Data,
        expecting bundleIdentifier: String? = nil
    ) throws -> AppcastBuild {
        let source: Source
        do {
            source = try JSONDecoder().decode(Source.self, from: data)
        } catch {
            throw AppcastBuildError.malformed
        }
        guard let app = source.apps.first, let version = app.versions.first else {
            throw AppcastBuildError.malformed
        }
        if let expected = bundleIdentifier, app.bundleIdentifier != expected {
            throw AppcastBuildError.malformed
        }
        guard let build = Int(version.buildVersion), build > 0 else {
            throw AppcastBuildError.malformed
        }
        return AppcastBuild(
            version: version.version,
            build: build,
            downloadURL: installURL(version.downloadURL)
        )
    }

    private static func installURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), isInstallFileURL(url) else { return nil }
        return url
    }

    private struct Source: Decodable {
        let apps: [Entry]
    }

    private struct Entry: Decodable {
        let bundleIdentifier: String?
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
        /// The installed facts are shown; the source has not answered yet.
        case checking
        /// A newer build is published; `latest` names it.
        case available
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
    /// The newest published build the source named, when the fetch worked.
    /// Carries the build text and the install file, even when the installed
    /// build is already current; `update` says whether it is newer.
    let latest: AppcastBuild?
    let signature: Signature

    var installedLabel: String {
        "\(installedVersion) (\(installedBuild))"
    }

    /// "1 day" reads better than "1 days" in the card and the notice title.
    static func dayText(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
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

    /// One-tap SideStore install link for the newest published build, when the
    /// notice needs attention and the source named an install file.
    /// Reinstalling the newest build refreshes the signature when it is
    /// current and installs the update when it is newer.
    var refreshURL: URL? {
        guard needsAttention, let download = latest?.downloadURL else { return nil }
        return SideStoreLinks.installApp(downloadURL: download)
    }

    /// The SideStore button the card shows while something needs attention.
    /// The source's install file gives the one-tap link; without one the
    /// button only opens SideStore.
    var sideStoreAction: SideStoreAction? {
        guard needsAttention else { return nil }
        guard let refresh = refreshURL else {
            return SideStoreAction(
                url: SideStoreLinks.openApp,
                title: "Open SideStore",
                hint: "Opens SideStore to refresh the app or install the update"
            )
        }
        return SideStoreAction(
            url: refresh,
            title: isUpdateAvailable ? "Update in SideStore" : "Refresh in SideStore",
            hint: "Opens SideStore's install prompt for the published build"
        )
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
            update = latest.build > installedBuild ? .available : .current
        } else {
            update = .unknown
        }

        return SideloadStatus(
            installedVersion: installedVersion,
            installedBuild: installedBuild,
            update: update,
            latest: latest,
            signature: signature(expiresAt: expiresAt, now: now)
        )
    }

    /// Keeps the last answered update line when a refresh cannot reach the
    /// source, so a known warning does not disappear on a bad network.
    static func merging(previous: SideloadStatus?, refreshed: SideloadStatus) -> SideloadStatus {
        guard let previous else { return refreshed }
        guard case .unknown = refreshed.update else { return refreshed }
        switch previous.update {
        case .available, .current:
            return SideloadStatus(
                installedVersion: refreshed.installedVersion,
                installedBuild: refreshed.installedBuild,
                update: previous.update,
                latest: previous.latest,
                signature: refreshed.signature
            )
        case .checking, .unknown:
            return refreshed
        }
    }

    /// The local half of the notice, shown before the source answers.
    static func checking(
        installedVersion: String,
        installedBuild: Int,
        expiresAt: Date?,
        now: Date
    ) -> SideloadStatus {
        SideloadStatus(
            installedVersion: installedVersion,
            installedBuild: installedBuild,
            update: Update.checking,
            latest: nil,
            signature: signature(expiresAt: expiresAt, now: now)
        )
    }

    private static func signature(expiresAt: Date?, now: Date) -> Signature {
        guard let expiresAt else { return Signature.unknown }
        return expiresAt > now
            ? Signature.daysLeft(daysLeft(until: expiresAt, now: now))
            : Signature.expired
    }
}

/// The SideStore button for the Home card, with its label and hint, so the
/// update, refresh and fallback paths stay testable without a view.
struct SideStoreAction: Equatable {
    let url: URL
    let title: String
    let hint: String
}

/// A local notice before the embedded SideStore profile expires. The Home card
/// still shows the current day count; these reminders only add system notices.
struct SignatureReminder: Equatable {
    static let twoDayID = "com.oliverdoesshid.audiototab.sideload.signature.2-days"
    static let oneDayID = "com.oliverdoesshid.audiototab.sideload.signature.1-day"
    static let identifiers = [twoDayID, oneDayID]

    let id: String
    let fireDate: Date
    let title: String
    let body: String

    /// Fires at 9 a.m. local on each warning day, so the notice arrives when
    /// it can be acted on instead of in the middle of the night. The warning
    /// day is a calendar day, not 86,400 seconds, so a daylight-saving shift
    /// cannot move it. A 9 a.m. that is already past is skipped, so opening
    /// the app late still schedules the remaining warning; the Home card
    /// keeps counting down either way. The body names the exact expiry,
    /// since a day count alone never says which hour is the last one.
    static func reminders(
        expiresAt: Date,
        now: Date,
        calendar: Calendar = .current
    ) -> [SignatureReminder] {
        var reminders: [SignatureReminder] = []
        let startOfExpiryDay = calendar.startOfDay(for: expiresAt)
        let expiryLabel = expiryText(expiresAt)
        for (daysBefore, id) in [(2, twoDayID), (1, oneDayID)] {
            guard let day = calendar.date(byAdding: .day, value: -daysBefore, to: startOfExpiryDay),
                  let fireDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                  fireDate > now
            else { continue }
            reminders.append(SignatureReminder(
                id: id,
                fireDate: fireDate,
                title: "SideStore signature ends in \(SideloadStatus.dayText(daysBefore))",
                body: "The SideStore signature ends \(expiryLabel). Open SideStore and refresh Audio to Tab before the app stops opening."
            ))
        }
        return reminders
    }

    /// The exact local expiry for the reminder body, so the notice names a
    /// time instead of only a day count.
    static func expiryText(
        _ date: Date,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// SideStore URL schemes (docs.sidestore.io/docs/advanced/url-schema). Kept
/// pure so the link the warning opens is covered by the offline tests.
enum SideStoreLinks {
    /// Opens SideStore with no install action, for when the source names no
    /// usable install file. The literal cannot fail.
    static let openApp = URL(string: "sidestore://")!

    /// Install link for a published IPA. SideStore downloads the file,
    /// re-signs it with the phone's Apple ID and installs over the same
    /// bundle ID, so the library in Application Support survives.
    static func installApp(downloadURL: URL) -> URL? {
        guard isInstallFileURL(downloadURL) else { return nil }
        var parts = URLComponents()
        parts.scheme = "sidestore"
        parts.host = "install"
        parts.queryItems = [URLQueryItem(name: "url", value: downloadURL.absoluteString)]
        return parts.url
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

    /// The card and the signature reminders use the same gate: only a bundle
    /// with the source URL is the sideload build.
    static func isSideloadBuild(in bundle: Bundle) -> Bool {
        appcastURL(in: bundle) != nil
    }

    static func installed(in bundle: Bundle) -> (version: String, build: Int) {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let rawBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return (version, Int(rawBuild) ?? 0)
    }

    /// Local facts only, so Home can show the version and the signature days
    /// while the source is still being read. Nil when the bundle has no source
    /// URL, so TestFlight and App Store builds never show the notice.
    static func pending(in bundle: Bundle = .main, now: Date = Date()) -> SideloadStatus? {
        guard appcastURL(in: bundle) != nil else { return nil }
        let installed = installed(in: bundle)
        return SideloadStatus.checking(
            installedVersion: installed.version,
            installedBuild: installed.build,
            expiresAt: ProvisioningProfile.embeddedExpiration(in: bundle),
            now: now
        )
    }

    static func load(
        bundle: Bundle = .main,
        session: URLSession = .shared,
        now: Date = Date()
    ) async -> SideloadStatus? {
        guard let url = appcastURL(in: bundle) else { return nil }
        let installed = installed(in: bundle)
        let identifier = bundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String
        let latest = await fetch(url: url, bundleIdentifier: identifier, session: session)
        return SideloadStatus.evaluate(
            installedVersion: installed.version,
            installedBuild: installed.build,
            latest: latest,
            expiresAt: ProvisioningProfile.embeddedExpiration(in: bundle),
            now: now
        )
    }

    private static func fetch(
        url: URL,
        bundleIdentifier: String?,
        session: URLSession
    ) async -> AppcastBuild? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode)
            else { return nil }
            return try AppcastBuildParser.latest(from: data, expecting: bundleIdentifier)
        } catch {
            return nil
        }
    }
}
