import Foundation
import Observation

/// Owns the community feed and the upload transaction. The view layer never
/// talks to CloudKit or Supabase directly, so the public/private boundary stays
/// in one place.
@MainActor
@Observable
final class CommunityModel {
    private let service: any CommunityFeedService

    private(set) var tabs: [CommunityTab] = []
    private(set) var isLoading = false
    private(set) var isLoadingMore = false
    private(set) var isUploading = false
    private(set) var hasLoaded = false
    private(set) var feedError: String?
    private(set) var uploadError: String?
    private var nextPage: CommunityPageToken?

    var canLoadMore: Bool { nextPage != nil }

    init(service: (any CommunityFeedService)? = nil) {
        self.service = service ?? Self.defaultService
    }

    private static var defaultService: any CommunityFeedService {
        #if SIDELOAD
        SupabaseCommunityService()
        #else
        CommunityService()
        #endif
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading, !isLoadingMore else { return }
        isLoading = true
        feedError = nil
        do {
            let page = try await service.fetch()
            tabs = page.tabs
            nextPage = page.next
            hasLoaded = true
        } catch {
            feedError = error.localizedDescription
        }
        isLoading = false
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, let token = nextPage else { return }
        isLoadingMore = true
        feedError = nil
        do {
            let page = try await service.fetch(after: token)
            let known = Set(tabs.map(\.id))
            tabs.append(contentsOf: page.tabs.filter { !known.contains($0.id) })
            nextPage = page.next
        } catch {
            feedError = error.localizedDescription
        }
        isLoadingMore = false
    }

    /// Builds the submission before touching the network, so an empty or
    /// oversized sheet is rejected without publishing anything.
    func upload(title: String, author: String, document: TabDocument) async -> Bool {
        guard !isUploading else { return false }
        isUploading = true
        uploadError = nil

        do {
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let tabText = CommunityPayload.text(
                title: cleanTitle,
                tuning: "Standard tuning · \(document.fretboard.tuningDescription)",
                settings: document.settingsLine,
                voice: document.voice == .melody ? "Melody line" : "Full mix",
                noteCount: document.noteCount,
                systems: document.systems.map { system in
                    ([system.chordLine] + system.lines).joined(separator: "\n")
                }
            )
            let submission = try CommunitySubmission(
                title: title,
                author: author,
                tabText: tabText,
                capo: document.capo,
                transpose: document.transpose,
                maxFret: document.fretboard.maxFret,
                voice: document.voice.rawValue,
                noteCount: document.noteCount
            )
            let uploaded = try await service.upload(submission)
            tabs.insert(uploaded, at: 0)
            isUploading = false
            return true
        } catch {
            uploadError = error.localizedDescription
            isUploading = false
            return false
        }
    }

    func clearUploadError() {
        uploadError = nil
    }
}
