import Foundation

/// Runs the order between a URL delivered to the app and the App Group inbox
/// the share extension fills. The app reports every scene transition, every
/// incoming URL and the share extension's callback here and only executes the
/// returned steps, so the order the app really uses is the order the audio link
/// test drives.
///
/// A URL outranks the inbox, and that rule is state rather than timing. The
/// fallback runs as soon as the scene becomes active, so it never waits a
/// guessed interval for a URL that may never arrive. A URL that lands
/// afterwards still wins: `importURL` restores the item before returning the
/// step that stops the inbox import. Whichever order the two arrive in, the
/// activation ends with the URL's import, and a URL whose own import fails
/// does not hand the activation back to the inbox.
///
/// Foundation-only, so the audio link test compiles it without the UI.
struct ExternalImportCoordinator {
    enum Phase {
        case active
        case inactive
        case background
    }

    /// What the app is already doing when a URL, a scene transition or the
    /// share callback arrives. Only the inbox fallback may be replaced; work
    /// the user started is never cancelled, and a failure card is read before
    /// the next import replaces it.
    enum Work: Equatable {
        case idle
        case user
        case sharedInbox
        /// The previous import failed and its card is still on screen.
        case failureCard
    }

    /// One waiting item in the App Group inbox.
    enum InboxItem: Equatable {
        case file(URL)
        case link(URL)
    }

    /// One piece of work for the app, in the order given.
    enum Step: Equatable {
        /// Import the item the inbox fallback just took.
        case importInbox(InboxItem)
        /// Stop the inbox import the URL outranks. Links already queued behind
        /// it keep waiting.
        case stopInboxImport
        /// Handle the URL's own route.
        case importURL
    }

    /// Reads the newest item from the App Group inbox, or nil when it is empty.
    private let takeInbox: () -> InboxItem?
    /// Writes an item back to the inbox. Returning false means the item could
    /// not be saved, so the import that owns it has to keep running.
    private let restoreInbox: (InboxItem) -> Bool

    /// True once this activation belongs to an import: a URL delivered to the
    /// app or the inbox fallback. A claimed activation survives a transient
    /// `.inactive`, so a URL that is still being delivered cannot hand it to the
    /// inbox; only a real background releases it.
    private var isClaimed = false
    private var hasBecomeActive = false
    /// The item the running inbox import took, kept until that import ends.
    private var claim: InboxItem?

    init(
        takeInbox: @escaping () -> InboxItem?,
        restoreInbox: @escaping (InboxItem) -> Bool
    ) {
        self.takeInbox = takeInbox
        self.restoreInbox = restoreInbox
    }

    /// True while the running import is the one the inbox fallback started.
    var ownsInboxImport: Bool { claim != nil }

    /// A scene transition. The inbox is only read for an activation that has no
    /// URL yet, and only when the app is idle: a busy app keeps the fallback's
    /// chance for the next active transition.
    mutating func scenePhase(_ phase: Phase, whileImporting work: Work) -> [Step] {
        switch phase {
        case .active:
            hasBecomeActive = true
            guard work == .idle, !isClaimed else { return [] }
            isClaimed = true
            return claimInboxItem()
        case .inactive:
            // Inactive is not an activation boundary: a cold launch and its
            // URL both pass through it. Keep the claim.
            return []
        case .background:
            // A cold launch can start in the background with a URL already
            // delivered; only a real background ends that activation.
            guard hasBecomeActive else { return [] }
            isClaimed = false
            return []
        }
    }

    /// The share extension's callback. It collects the inbox itself; an app that
    /// is already busy leaves the item for the next activation.
    mutating func shareRequest(whileImporting work: Work) -> [Step] {
        guard work == .idle else { return [] }
        isClaimed = true
        return claimInboxItem()
    }

    /// A URL that carries an import: an import command, a file URL, or a
    /// malformed command. The restore, when one is needed, runs here and is
    /// guarded before the returned `.stopInboxImport`, so the share is back in
    /// the inbox before the import that claimed it is stopped — that import
    /// deletes its temporary copy as it unwinds.
    mutating func importURL(whileImporting work: Work) -> [Step] {
        // A fast-failing URL still owns the activation, so the older share does
        // not take over when the URL's own import errors out.
        isClaimed = true
        guard work == .sharedInbox, let item = claim else { return [.importURL] }
        guard restoreInbox(item) else {
            // The item could not be written back. Keep the inbox import (and
            // its claim) running; the URL's import waits behind it, so a
            // failed restore never costs the share.
            return [.importURL]
        }
        claim = nil
        return [.stopInboxImport, .importURL]
    }

    /// The running import ended, so a later URL has nothing left to undo.
    mutating func importEnded() {
        claim = nil
    }

    private mutating func claimInboxItem() -> [Step] {
        guard let item = takeInbox() else { return [] }
        claim = item
        return [.importInbox(item)]
    }
}
