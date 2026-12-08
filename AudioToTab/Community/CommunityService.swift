import CloudKit
import Foundation

/// The shape the community screen needs from either backend. CloudKit is used
/// by the normal app; the free sideload build uses Supabase instead.
protocol CommunityFeedService: Sendable {
    func fetch(after token: CommunityPageToken?) async throws -> CommunityPage
    func upload(_ submission: CommunitySubmission) async throws -> CommunityTab
}

extension CommunityFeedService {
    func fetch() async throws -> CommunityPage {
        try await fetch(after: nil)
    }
}

/// The public CloudKit feed behind the community screen. The container id is
/// also declared in `Config/AudioToTab.entitlements` and `project.yml`; keep the
/// three in sync or signing will not see the database.
struct CommunityPage {
    let tabs: [CommunityTab]
    let next: CommunityPageToken?
}

/// Opaque continuation for either backend. CloudKit returns a query cursor; the
/// free Supabase feed returns the sort key of the last row it showed. The model
/// only stores the token and hands it back, so it stays independent of either
/// backend's paging type.
enum CommunityPageToken {
    case cloudKit(CKQueryOperation.Cursor)
    case supabase(CommunityFeedCursor)
}

struct CommunityService: CommunityFeedService {
    static let containerIdentifier = "iCloud.com.oliverdoesshid.audiototab"
    static let recordType = "CommunityTab"

    /// The local sideload build has no iCloud entitlement, so constructing a
    /// CKContainer would trap instead of returning a catchable error. The
    /// normal app build leaves this true and keeps the full community feed.
    #if SIDELOAD
    private static let cloudKitAvailable = false
    #else
    private static let cloudKitAvailable = true
    #endif

    private var database: CKDatabase {
        CKContainer(identifier: Self.containerIdentifier).publicCloudDatabase
    }

    /// Public records are read without requiring an iCloud account. Uploads
    /// call `ensureCanUpload` first because CloudKit only accepts public creates
    /// from an authenticated account.
    func fetch(after token: CommunityPageToken? = nil) async throws -> CommunityPage {
        guard Self.cloudKitAvailable else { throw CommunityError.unavailable }
        let cursor: CKQueryOperation.Cursor?
        switch token {
        case .some(.cloudKit(let value)):
            cursor = value
        case .some(.supabase):
            throw CommunityError.fetchFailed
        case .none:
            cursor = nil
        }
        do {
            let matches: [(CKRecord.ID, Result<CKRecord, any Error>)]
            let nextCursor: CKQueryOperation.Cursor?
            if let cursor {
                let response = try await database.records(
                    continuingMatchFrom: cursor,
                    resultsLimit: CommunityLimits.pageSize
                )
                matches = response.matchResults
                nextCursor = response.queryCursor
            } else {
                let query = CKQuery(
                    recordType: Self.recordType,
                    predicate: NSPredicate(value: true)
                )
                query.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: false)]
                let response = try await database.records(
                    matching: query,
                    resultsLimit: CommunityLimits.pageSize
                )
                matches = response.matchResults
                nextCursor = response.queryCursor
            }

            let records = matches.compactMap { _, result in
                try? result.get()
            }
            let tabs = records
                .compactMap(CommunityTab.init(record:))
                .sorted { $0.createdAt > $1.createdAt }
            return CommunityPage(
                tabs: tabs,
                next: nextCursor.map(CommunityPageToken.cloudKit)
            )
        } catch {
            throw map(error, uploading: false)
        }
    }

    func upload(_ submission: CommunitySubmission) async throws -> CommunityTab {
        guard Self.cloudKitAvailable else { throw CommunityError.unavailable }
        try await ensureCanUpload()

        let record = CKRecord(
            recordType: Self.recordType,
            recordID: CKRecord.ID(recordName: UUID().uuidString)
        )
        record["title"] = submission.title as CKRecordValue
        record["author"] = submission.author as CKRecordValue
        record["tabText"] = submission.tabText as CKRecordValue
        record["createdAt"] = Date() as CKRecordValue
        record["capo"] = NSNumber(value: submission.capo)
        record["transpose"] = NSNumber(value: submission.transpose)
        record["maxFret"] = NSNumber(value: submission.maxFret)
        record["voice"] = submission.voice as CKRecordValue
        record["noteCount"] = NSNumber(value: submission.noteCount)
        record["schemaVersion"] = NSNumber(value: CommunityLimits.schemaVersion)

        do {
            let saved = try await database.save(record)
            guard let tab = CommunityTab(record: saved) else {
                throw CommunityError.uploadFailed
            }
            return tab
        } catch let error as CommunityError {
            throw error
        } catch {
            throw map(error, uploading: true)
        }
    }

    private func ensureCanUpload() async throws {
        do {
            let status = try await CKContainer(identifier: Self.containerIdentifier).accountStatus()
            switch status {
            case .available:
                return
            case .noAccount:
                throw CommunityError.accountRequired
            case .restricted:
                throw CommunityError.restricted
            case .couldNotDetermine, .temporarilyUnavailable:
                throw CommunityError.unavailable
            @unknown default:
                throw CommunityError.unavailable
            }
        } catch let error as CommunityError {
            throw error
        } catch {
            throw map(error, uploading: true)
        }
    }

    private func map(_ error: Error, uploading: Bool) -> CommunityError {
        guard let cloudError = error as? CKError else {
            return uploading ? .uploadFailed : .fetchFailed
        }
        switch cloudError.code {
        case .notAuthenticated:
            return .accountRequired
        case .networkUnavailable, .networkFailure:
            return .network
        case .invalidArguments, .serverRejectedRequest:
            return .configuration
        case .quotaExceeded, .permissionFailure, .requestRateLimited:
            return uploading ? .uploadFailed : .unavailable
        default:
            return uploading ? .uploadFailed : .fetchFailed
        }
    }
}

private extension CommunityTab {
    init?(record: CKRecord) {
        guard let title = record["title"] as? String,
              let tabText = record["tabText"] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !tabText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        let author = (record["author"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let noteCount = (record["noteCount"] as? NSNumber)?.intValue ?? 0
        let schemaVersion = (record["schemaVersion"] as? NSNumber)?.intValue ?? 0
        guard schemaVersion == CommunityLimits.schemaVersion,
              CommunityLimits.characterCount(title) <= CommunityLimits.maxTitleCharacters,
              CommunityLimits.characterCount(author ?? "") <= CommunityLimits.maxAuthorCharacters,
              noteCount > 0,
              tabText.utf8.count <= CommunityLimits.maxTabBytes
        else { return nil }

        self.id = record.recordID.recordName
        self.title = title
        self.author = author.flatMap { $0.isEmpty ? nil : $0 } ?? "Anonymous"
        self.tabText = tabText
        self.createdAt = (record["createdAt"] as? Date) ?? record.creationDate ?? Date()
        self.capo = min(max((record["capo"] as? NSNumber)?.intValue ?? 0, 0), CommunityLimits.maximumCapo)
        self.transpose = min(max((record["transpose"] as? NSNumber)?.intValue ?? 0, 0), CommunityLimits.maximumTranspose)
        self.maxFret = min(max((record["maxFret"] as? NSNumber)?.intValue ?? 17, 12), 24)
        self.voice = (record["voice"] as? String) ?? "fullMix"
        self.noteCount = noteCount
    }
}
