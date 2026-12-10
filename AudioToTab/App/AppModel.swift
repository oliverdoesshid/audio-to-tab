import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AppModel {
    /// One step of the work shown on the home card. The steps are declared in
    /// order so the label and the step count cannot drift apart.
    struct WorkStage: Equatable {
        let label: String
        /// 1-based position, or 0 for work that has no step count.
        let number: Int
        /// How many steps the job has, when it has a sequence.
        let total: Int?
        /// Byte-level progress while a download is running, when known.
        let progress: Double?
        /// A short, human-readable progress line under the bar.
        let detail: String?
        /// Progress updates arrive off the main actor. The phase distinguishes
        /// preparation, the byte transfer and completion.
        let progressPhase: AudioDownloadProgress.Phase?
        /// The current transfer series. A page download and its audio file have
        /// separate ids, so a later transfer starts its own bar.
        let progressTransferID: Int?

        init(
            label: String,
            number: Int,
            total: Int?,
            progress: Double? = nil,
            detail: String? = nil,
            progressPhase: AudioDownloadProgress.Phase? = nil,
            progressTransferID: Int? = nil
        ) {
            self.label = label
            self.number = number
            self.total = total
            self.progress = progress
            self.detail = detail
            self.progressPhase = progressPhase
            self.progressTransferID = progressTransferID
        }

        static let openingAudio = WorkStage(label: "Opening audio…", number: 1, total: 4)
        static let downloadingLink = WorkStage(label: "Downloading audio…", number: 1, total: 4)
        static let listening = WorkStage(label: "Listening for notes…", number: 2, total: 4)
        static let writing = WorkStage(label: "Writing the tab…", number: 3, total: 4)
        static let saving = WorkStage(label: "Saving tab…", number: 4, total: 4)
        /// Reopening a saved tab is one step, so it shows no step count.
        static let openingTab = WorkStage(label: "Opening tab…", number: 0, total: nil)

        /// Applies a download update without ever moving the bar backwards. A
        /// new transfer id resets the fraction, which is what happens when a
        /// page download hands off to the audio file it points at.
        func applying(_ update: AudioDownloadProgress) -> WorkStage {
            if let progressTransferID, update.transferID < progressTransferID {
                return self
            }
            let newTransfer: Bool
            if let progressTransferID {
                newTransfer = update.transferID > progressTransferID
            } else {
                newTransfer = true
            }
            if newTransfer {
                return WorkStage(
                    label: label,
                    number: number,
                    total: total,
                    progress: update.fraction,
                    detail: update.detail ?? detail,
                    progressPhase: update.phase,
                    progressTransferID: update.transferID
                )
            }
            if let progressPhase, update.phase.rawValue < progressPhase.rawValue {
                return self
            }
            let restarts: Bool
            if let progressPhase {
                restarts = update.phase.rawValue > progressPhase.rawValue
            } else {
                restarts = true
            }
            if !restarts,
               let fraction = update.fraction,
               let progress,
               fraction < progress {
                return self
            }

            let nextProgress: Double?
            if let fraction = update.fraction {
                nextProgress = restarts ? fraction : max(progress ?? 0, fraction)
            } else {
                nextProgress = restarts ? nil : progress
            }
            return WorkStage(
                label: label,
                number: number,
                total: total,
                progress: nextProgress,
                detail: update.detail ?? detail,
                progressPhase: update.phase,
                progressTransferID: update.transferID
            )
        }
    }

    enum Phase: Equatable {
        case idle
        case working(WorkStage)
        case failed(String)
    }

    var phase: Phase = .idle
    var document: TabDocument?
    var maxFret = 17
    var capo = 0
    var transpose = 0
    let player = TabPlayer()
    let originalPlayer = OriginalPlayer()
    let recorder = Recorder()
    let library = TabLibrary()

    private(set) var playbackMode: PlaybackMode = .tab
    private(set) var isScrubbing = false
    private var wasPlayingBeforeScrub = false
    private(set) var recentTabs: [SavedTabSummary] = []
    private(set) var libraryError: String?
    private(set) var backupMessage: String?
    private(set) var isBackingUp = false
    private var libraryRevision = 0

    /// What the app knows about the song behind the tab on screen. Recognition
    /// fills this in; the user can correct every field, and a correction is
    /// never overwritten by a later lookup.
    private(set) var songMetadata: SongMetadata?
    private(set) var artworkData: Data?
    /// True while the saved tab is being named, so the card can say so.
    private(set) var isIdentifyingSong = false
    /// Why recognition could not name the song, if it could not.
    private(set) var recognitionMessage: String?
    /// The library record behind this tab, if the save reached disk.
    private(set) var savedTabID: UUID?
    private var recognitionTask: Task<Void, Never>?
    private var recognitionLookup: Task<RecognizedSong?, Error>?
    /// Bumped whenever a lookup starts or is abandoned. A timeout leaves it
    /// intact so a match that is already being written can still land.
    private var recognitionGeneration = 0
    /// True while a matched record is being written. The timeout may hide the
    /// progress line, but a retry must not start over the write that is landing.
    private var isSavingRecognition = false
    /// Keeps a late failure from replacing the timeout explanation.
    private var isRecognitionTimedOut = false

    /// Editing is offered only when there is a record to update.
    var canEditSongDetails: Bool { savedTabID != nil && songMetadata != nil }

    /// A saved tab whose title is still its filename can be matched on demand.
    /// This covers records saved before recognition existed, and lookups that
    /// found nothing or failed.
    var canIdentifySavedSong: Bool {
        guard let songMetadata, savedTabID != nil else { return false }
        return !isIdentifyingSong
            && !isSavingRecognition
            && !songMetadata.isUserEdited
            && songMetadata.source == .filename
    }

    /// Recognition is best-effort and must not hold a finished tab hostage, so
    /// the whole lookup runs against this deadline.
    private static let recognitionTimeout: UInt64 = 25_000_000_000

    private var lastResult: TranscriptionResult?
    private var lastTitle = ""
    private var job: Task<Void, Never>?
    /// The detached model run, held so Cancel can stop the work instead of
    /// letting it finish behind a dismissed card.
    private var transcription: Task<TranscriptionResult, Error>?

    /// Every import start or cancellation bumps this. A cancelled task's
    /// cleanup must not release the screen-awake hold of the import that
    /// replaced it.
    private var importGeneration = 0
    /// The import that currently owns the screen-awake hold, if any.
    private var activeImportGeneration: Int?

    /// Decides the order between an incoming URL and the App Group inbox. The
    /// model only executes its steps, so the order the app uses is the one the
    /// audio link test drives.
    private var externalImport = ExternalImportCoordinator(
        takeInbox: {
            if let file = ShareInbox.takePendingFile() { return .file(file) }
            if let link = ShareInbox.takePendingLink() { return .link(link) }
            return nil
        },
        restoreInbox: { item in
            switch item {
            case .file(let url):
                return (try? ShareInbox.deliver(url)) != nil
            case .link(let url):
                return (try? ShareInbox.deliver(link: url)) != nil
            }
        }
    )

    /// Links handed to the app while another import was running. They wait for
    /// it instead of being dropped behind it, so a Shortcut hand-off is never
    /// lost, and they start in order as the app becomes free.
    private var queuedLinks: [URL] = []

    /// What the running import was started from. A URL hand-off may replace the
    /// inbox fallback, but it never cancels work the user started.
    private var currentImportWork: ExternalImportCoordinator.Work {
        // A failure card is read before the next import replaces it, the same
        // way a queued link waits for dismiss, so the inbox fallback must not
        // scan over it.
        if case .failed = phase { return .failureCard }
        guard isWorking else { return .idle }
        return externalImport.ownsInboxImport ? .sharedInbox : .user
    }

    var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    /// False while a recording, a work item or a backup already owns the app.
    var canUseBackup: Bool {
        !isWorking && !recorder.isRecording && !isBackingUp
    }

    /// The step behind the working card, including its place in the sequence.
    var workStage: WorkStage? {
        if case .working(let stage) = phase { return stage }
        return nil
    }

    /// Cheap check so the UI can say whether transcription is available.
    /// The model itself is loaded lazily on the background pipeline.
    var hasModel: Bool { BasicPitchModel.isBundled }

    // MARK: - Playback

    /// The clock the tab highlight follows. It is whichever transport is active.
    var playbackTime: Double {
        playbackMode == .original ? originalPlayer.currentTime : player.currentTime
    }

    var playbackDuration: Double {
        playbackMode == .original ? originalPlayer.duration : player.duration
    }

    var isPlaybackPlaying: Bool {
        playbackMode == .original ? originalPlayer.isPlaying : player.isPlaying
    }

    var isPlaybackPreparing: Bool {
        playbackMode == .tab && (player.isPreparing || !isTabPrepared)
    }

    /// Play is source-aware: an all-dropped tab cannot play its empty synth,
    /// but the original recording is still a valid transport and must remain
    /// usable so the player can hear what the capo/transpose settings removed.
    var canPlayPlayback: Bool {
        switch playbackMode {
        case .tab:
            guard let document, document.noteCount > 0 else { return false }
            return isTabPrepared && !player.isPreparing
        case .original:
            return originalPlayer.isReady
        }
    }

    /// The seek bar can move only a transport that has audio ready.
    var canSeekPlayback: Bool {
        canPlayPlayback && playbackDuration > 0
    }

    var hasOriginalAudio: Bool { originalPlayer.sourceURL != nil }

    var originalPlaybackError: String? {
        originalPlayer.sourceURL == nil ? nil : originalPlayer.errorMessage
    }

    /// Original can be chosen as soon as its file is open, even while the tab
    /// synth is still rendering. Tab can only be chosen once the loaded synth
    /// buffer matches the current document, so a rebuild cannot play stale
    /// notes from the previous voice or fret range.
    var canSwitchPlaybackMode: Bool {
        switch playbackMode {
        case .tab:
            return originalPlayer.isReady
        case .original:
            return isTabPrepared && !player.isPreparing
        }
    }

    private var isTabPrepared: Bool {
        guard let document else { return false }
        return player.isPrepared(for: document.id)
    }

    /// The result view asks the model to prepare; it does not reach into the
    /// player directly.
    func prepareTab() async {
        guard let document else { return }
        cancelScrub()
        await player.prepare(
            notes: document.notes,
            duration: document.duration,
            documentID: document.id
        )
    }

    func togglePlayback() {
        guard canPlayPlayback else { return }
        switch playbackMode {
        case .tab:
            player.toggle()
        case .original:
            originalPlayer.toggle()
        }
    }

    func stopPlayback() {
        cancelScrub()
        player.stop()
        originalPlayer.stop()
    }

    /// Starts a scrub transaction. A drag pauses once, records the play intent,
    /// and keeps the transport paused while the slider moves. A value-only
    /// accessibility change skips this and uses `seek(to:)`'s short transaction.
    func beginScrub() {
        guard canSeekPlayback, !isScrubbing else { return }
        wasPlayingBeforeScrub = isPlaybackPlaying
        isScrubbing = true
        if isPlaybackPlaying {
            togglePlayback()
        }
    }

    /// Moves the shared playhead. Both players clamp to their own duration, so
    /// the slider cannot seek past either source. During a drag the model is
    /// already paused; a value-only change pauses, seeks and resumes here.
    func seek(to time: Double) {
        guard canSeekPlayback else { return }
        let target = min(max(0, time), playbackDuration)
        let wasPlaying = isPlaybackPlaying
        if wasPlaying {
            togglePlayback()
        }
        switch playbackMode {
        case .tab:
            player.seek(to: target)
        case .original:
            originalPlayer.seek(to: target)
        }
        if wasPlaying && !isScrubbing {
            resumeAfterSeek()
        }
    }

    /// Ends a drag and restores the play intent captured at `beginScrub`.
    func endScrub() {
        guard isScrubbing else { return }
        let shouldResume = wasPlayingBeforeScrub
        isScrubbing = false
        wasPlayingBeforeScrub = false
        if shouldResume {
            resumeAfterSeek()
        }
    }

    func cancelScrub() {
        isScrubbing = false
        wasPlayingBeforeScrub = false
    }

    /// Resumes only when the scrub ended before the end. Pressing play at the
    /// end would restart the source, which is not what releasing a scrub means.
    private func resumeAfterSeek() {
        guard canSeekPlayback, playbackTime < playbackDuration - 0.05 else { return }
        togglePlayback()
    }

    /// Changes which audio is playing at the same point in the clip. Original
    /// is available during a tab render; Tab waits until the current document's
    /// synth buffer exists. Both transports stop first so only one can be heard.
    func setPlaybackMode(_ newMode: PlaybackMode) {
        guard newMode != playbackMode else { return }
        cancelScrub()

        switch newMode {
        case .tab:
            guard isTabPrepared, !player.isPreparing else { return }
        case .original:
            guard originalPlayer.isReady else { return }
        }

        let time = playbackTime
        let wasPlaying = isPlaybackPlaying
        player.stop()
        originalPlayer.stop()
        playbackMode = newMode

        switch newMode {
        case .tab:
            player.seek(to: time)
            if wasPlaying { player.toggle() }
        case .original:
            originalPlayer.seek(to: time)
            if wasPlaying { originalPlayer.toggle() }
        }
    }

    // MARK: - Actions

    /// Copies a picked file out of its document provider while the scoped access is
    /// still held. The copy keeps the original filename, which becomes the tab title.
    /// The copy runs inside `run` so the screen-awake hold starts before a slow
    /// iCloud or document-provider transfer, not after it.
    func importPickedFile(_ url: URL) {
        guard !isWorking else { return }
        run { _ in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            let copy: URL
            do {
                // Hold the document provider only for the copy itself; decoding
                // the local file must not keep the provider open.
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                copy = folder.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.copyItem(at: url, to: copy)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw PickedFileImportError(message: error.localizedDescription)
            }
            do {
                return try await AudioAcquirer.acquire(fromFile: copy)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
    }

    func reportError(_ message: String) {
        guard !isWorking else { return }
        phase = .failed(message)
    }

    func importFile(_ url: URL) {
        run { _ in try await AudioAcquirer.acquire(fromFile: url) }
    }

    /// Downloads a public HTTPS link and sends the file through the same
    /// acquisition and transcription path as a picked file. The importer owns
    /// the temporary file until `run` removes it after saving or failure.
    /// A link that arrives while another import is running waits for it.
    func importLink(_ url: URL) {
        guard !isWorking else {
            queuedLinks.append(url)
            return
        }
        run(.downloadingLink) { progress in
            try await AudioLinkImporter().acquire(from: url, progress: progress)
        }
    }

    func importLink(_ raw: String) {
        guard let url = AudioLinkImporter.parse(raw) else {
            reportError(AudioLinkError.invalidLink.localizedDescription)
            return
        }
        importLink(url)
    }

    /// Called by the app root for every scene transition. The coordinator
    /// decides whether this activation may collect the App Group inbox.
    func scenePhaseChanged(_ phase: ExternalImportCoordinator.Phase) {
        execute(externalImport.scenePhase(phase, whileImporting: currentImportWork)) { }
    }

    /// Called by the app root for every incoming URL. The coordinator decides
    /// the order against the App Group inbox; this executes its steps in that
    /// order, so a URL never loses to a waiting share and a share never loses
    /// to a URL whose own import fails.
    func openExternalURL(_ url: URL) {
        switch AudioImportURL.route(for: url) {
        case .file:
            execute(externalImport.importURL(whileImporting: currentImportWork)) {
                importPickedFile(url)
            }
        case .link(let link):
            execute(externalImport.importURL(whileImporting: currentImportWork)) {
                importLink(link)
            }
        case .invalidCommand:
            execute(externalImport.importURL(whileImporting: currentImportWork)) {
                reportError(AudioLinkError.invalidLink.localizedDescription)
            }
        case .shareRequest:
            // The share extension's callback collects the inbox itself.
            execute(externalImport.shareRequest(whileImporting: currentImportWork)) { }
        case .notAnImport:
            // A URL the app does not handle; leave the inbox alone.
            break
        }
    }

    /// Runs the coordinator's steps in order. An `.importInbox` step already
    /// carries the item the fallback took, so importing it is the whole action.
    private func execute(
        _ steps: [ExternalImportCoordinator.Step],
        urlImport: () -> Void
    ) {
        for step in steps {
            switch step {
            case .importInbox(let item):
                switch item {
                case .file(let url): importFile(url)
                case .link(let url): importLink(url)
                }
            case .stopInboxImport:
                if isWorking { cancelInboxImport() }
            case .importURL:
                urlImport()
            }
        }
    }

    /// Runs the clip that ships with the app, so the pipeline can be exercised
    /// without having a file to hand.
    func trySample() {
        guard !isWorking else { return }
        guard let url = Bundle.main.url(forResource: "Sample-Riff", withExtension: "wav") else {
            phase = .failed("The sample clip isn't in the app bundle.")
            return
        }
        importFile(url)
    }

    // MARK: - Recording

    func startRecording() {
        guard !isWorking else { return }
        Task { await recorder.start() }
    }

    /// Stop and transcribe: the file joins the same path as an imported one.
    func finishRecording() {
        guard let url = recorder.stop() else { return }
        importFile(url)
    }

    func cancelRecording() {
        guard let url = recorder.stop() else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func rearrange(maxFret: Int) {
        applyArrangement(maxFret: maxFret, capo: capo, transpose: transpose)
    }

    func setCapo(_ newCapo: Int) {
        applyArrangement(maxFret: maxFret, capo: newCapo, transpose: transpose)
    }

    func setTranspose(_ semitones: Int) {
        applyArrangement(maxFret: maxFret, capo: capo, transpose: semitones)
    }

    /// Rebuilds the tab from the note events already in hand. Switching voices
    /// never runs the model again, and leaves the transcription untouched.
    func setVoice(_ newVoice: TabVoice) {
        guard newVoice != document?.voice else { return }
        applyArrangement(maxFret: maxFret, capo: capo, transpose: transpose, voice: newVoice)
    }

    /// Every arrangement rebuild goes through here so max fret, capo, transpose
    /// and voice cannot drift apart. The document is replaced even when every
    /// note is dropped, which lets the result screen explain why.
    private func applyArrangement(
        maxFret: Int,
        capo: Int,
        transpose: Int,
        voice: TabVoice? = nil
    ) {
        guard let result = lastResult else { return }
        cancelScrub()
        let selectedVoice = voice ?? document?.voice ?? .fullMix
        let built = TabDocumentBuilder.build(
            result: result,
            title: lastTitle,
            maxFret: maxFret,
            capo: capo,
            transpose: transpose,
            voice: selectedVoice
        )
        self.maxFret = built.fretboard.maxFret
        self.capo = built.capo
        self.transpose = built.transpose
        document = built
    }

    func reset() {
        releaseScreenAwake()
        job?.cancel()
        job = nil
        transcription?.cancel()
        transcription = nil
        cancelScrub()
        player.stop()
        originalPlayer.unload()
        playbackMode = .tab
        document = nil
        clearSongState()
        phase = .idle
    }

    /// Drops everything that belongs to the tab on screen. Called by reset and
    /// at the start of every import, so a new clip never shows the old cover.
    private func clearSongState() {
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionLookup?.cancel()
        recognitionLookup = nil
        recognitionGeneration &+= 1
        isSavingRecognition = false
        isRecognitionTimedOut = false
        songMetadata = nil
        artworkData = nil
        isIdentifyingSong = false
        recognitionMessage = nil
        savedTabID = nil
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
        // A link that was waiting behind the failed import starts only now, so
        // the failure is read before the next tab replaces the card.
        startQueuedLink()
    }

    /// Stops the work the card is showing. The card clears at once, and the
    /// pipeline checks cancellation between windows, so the model stops rather
    /// than finishing behind a dismissed card.
    func cancelWork() {
        cancelImport(clearingQueuedLinks: true)
    }

    /// Stops the inbox import a URL outranks. Unlike the user's Cancel, this
    /// keeps links already queued behind it: the URL replaces the share, not
    /// the hand-offs that were waiting for the app to be free.
    private func cancelInboxImport() {
        cancelImport(clearingQueuedLinks: false)
    }

    private func cancelImport(clearingQueuedLinks: Bool) {
        guard isWorking else { return }
        releaseScreenAwake(clearingQueuedLinks: clearingQueuedLinks)
        job?.cancel()
        job = nil
        transcription?.cancel()
        transcription = nil
        phase = .idle
    }

    // MARK: - Screen awake

    /// Reconciles the app-wide idle timer with the current import and app
    /// state. Called by the app root on scene transitions and by every import
    /// lifecycle path, so finish, failure, cancel and background all converge
    /// here. Only `.background` releases the hold; transient `.inactive`
    /// overlays such as Control Center must not stop a running download.
    /// Deriving activity from `UIApplication.applicationState` also keeps one
    /// inactive iPad window from releasing an import running in another.
    func syncScreenAwake() {
        let shouldStayAwake = UIApplication.shared.applicationState != .background
            && activeImportGeneration != nil
        UIApplication.shared.isIdleTimerDisabled = shouldStayAwake
    }

    /// Called from the import task's defer. The generation check keeps a task
    /// that was replaced by a newer import from releasing the newer hold.
    private func endImport(generation: Int) {
        guard generation == importGeneration else { return }
        activeImportGeneration = nil
        externalImport.importEnded()
        syncScreenAwake()
        startQueuedLink()
    }

    /// A link that arrived while this import was running waited for it instead
    /// of being dropped. It starts on a fresh turn, now that the job has fully
    /// unwound, and its tab replaces the one this import showed; a tab that was
    /// already saved stays in the library.
    private func startQueuedLink() {
        guard !queuedLinks.isEmpty else { return }
        // A failure card explains what went wrong with the user's own import.
        // The waiting link starts when that card is dismissed, not over it.
        if case .failed = phase { return }
        let link = queuedLinks.removeFirst()
        Task { @MainActor [weak self] in self?.importLink(link) }
    }

    /// Invalidates the current import and releases the hold immediately. Used
    /// by Cancel and New before their tasks have unwound, and by the URL that
    /// replaces an inbox import.
    private func releaseScreenAwake(clearingQueuedLinks: Bool = true) {
        importGeneration &+= 1
        activeImportGeneration = nil
        externalImport.importEnded()
        // Cancelling or resetting discards links that were waiting for the
        // import it replaces. A URL that replaces the inbox import keeps them.
        if clearingQueuedLinks { queuedLinks.removeAll() }
        syncScreenAwake()
    }

    // MARK: - Pipeline

    private func run(
        _ firstStage: WorkStage = .openingAudio,
        _ acquire: @escaping @Sendable (AudioDownloadProgressReporter) async throws -> AcquiredAudio
    ) {
        guard !isWorking else { return }
        importGeneration &+= 1
        let generation = importGeneration
        activeImportGeneration = generation
        syncScreenAwake()
        // Whatever prompted this import wins: a recording still running would
        // otherwise keep the microphone open behind the work.
        if recorder.isRecording { cancelRecording() }
        cancelScrub()
        player.stop()
        originalPlayer.unload()
        playbackMode = .tab
        // A share can arrive while an older tab is on screen; drop it so the
        // working card is what the user sees.
        document = nil
        clearSongState()
        phase = .working(firstStage)
        job?.cancel()
        transcription?.cancel()

        let expectedLabel = firstStage.label
        let progress = AudioDownloadProgressReporter { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyProgress(update, generation: generation, expectedLabel: expectedLabel)
            }
        }

        job = Task { [weak self] in
            guard let self else { return }
            // Finish, failure, cancellation and replacement all reach this.
            defer { self.endImport(generation: generation) }
            var temporarySource: URL?
            // A failed library save still shows the tab playing from this file,
            // so the copy stays while the player points at it. A successful save
            // has already moved it, which makes this a no-op.
            defer {
                if let temporarySource,
                   self.originalPlayer.sourceURL?.standardizedFileURL
                    != temporarySource.standardizedFileURL {
                    self.removeTemporarySource(temporarySource)
                }
            }
            do {
                let acquired = try await acquire(progress)
                temporarySource = acquired.sourceURL
                try Task.checkCancellation()
                if let latest = progress.latestUpdate {
                    self.applyProgress(
                        latest,
                        generation: generation,
                        expectedLabel: expectedLabel
                    )
                }
                // Progress is reported from the downloader through a queued
                // main-actor update. Give the final 100% update a turn before
                // replacing the download stage with the model phase.
                await Task.yield()
                try Task.checkCancellation()

                self.phase = .working(.listening)
                let audio = acquired.audio
                // Keep the handle: cancelling the job alone would leave this
                // detached run going with nobody waiting for it.
                let work = Task.detached(priority: .userInitiated) {
                    try BasicPitchPipeline.transcribe(audio)
                }
                self.transcription = work
                let result = try await work.value
                try Task.checkCancellation()

                await self.finish(
                    result,
                    fallbackTitle: acquired.title,
                    sourceURL: acquired.sourceURL
                )
            } catch is CancellationError {
                // A superseded job must not clear the phase of the import that
                // replaced it, including the error card a replacement URL just
                // showed.
                if generation == importGeneration, !self.isWorking { self.phase = .idle }
            } catch {
                // A cancelled or superseded job must not replace the card of
                // the import that superseded it.
                if generation == importGeneration, !Task.isCancelled {
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Applies one progress update only while the import that owns it still
    /// shows its first stage. A late update from a cancelled or superseded
    /// import cannot replace the stage of the import that replaced it.
    private func applyProgress(
        _ update: AudioDownloadProgress,
        generation: Int,
        expectedLabel: String
    ) {
        guard importGeneration == generation else { return }
        guard case .working(let stage) = phase,
              stage.label == expectedLabel
        else { return }
        phase = .working(stage.applying(update))
    }

    private func finish(
        _ result: TranscriptionResult,
        fallbackTitle: String,
        sourceURL: URL
    ) async {
        // A cancel that lands between the model and this call must not put a tab
        // on screen the user already dismissed.
        guard !Task.isCancelled else { return }
        // The tab is written before any network work, so a slow or failed
        // lookup can never cost the transcription. The song is named afterwards,
        // and a filename can dwarf the stored limit, so it is clamped first.
        let song = SongMetadata(title: fallbackTitle, source: .filename).clamped()
        cancelScrub()

        phase = .working(.writing)
        let built = TabDocumentBuilder.build(
            result: result,
            title: song.title,
            maxFret: maxFret,
            capo: capo,
            transpose: transpose,
            voice: .fullMix
        )
        // Keep an all-dropped result visible: the capo/transpose controls must
        // stay reachable so the player can recover from a setting that removed
        // every note. The empty document carries the drop report.
        guard !Task.isCancelled else { return }
        phase = .working(.saving)
        let saved = await saveFinishedTab(
            result,
            song: song,
            sourceURL: sourceURL,
            noteCount: built.noteCount,
            capo: capo,
            transpose: transpose
        )
        // A cancelled save already landed on disk and in the listing; drop both
        // so a tab the user never saw cannot be opened from Recent.
        if Task.isCancelled {
            if let id = saved.id { await discardSavedTab(id) }
            return
        }

        originalPlayer.load(url: saved.audioURL)
        playbackMode = .tab
        lastResult = result
        lastTitle = song.title
        document = built
        // A failed library save still shows the tab; it just has no record to
        // correct later, so the edit pencil stays hidden and nothing is named.
        self.songMetadata = saved.song
        artworkData = nil
        recognitionMessage = nil
        savedTabID = saved.id
        phase = .idle

        if let id = saved.id {
            identifySong(for: id, audioURL: saved.audioURL)
        }
    }

    /// Names a freshly saved tab. The audio is the library's copy from the save,
    /// so the lookup can start without another disk read.
    private func identifySong(for id: UUID, audioURL: URL) {
        beginRecognition(for: id) {
            try await SongRecognitionService.identify(audioURL: audioURL)
        }
    }

    /// Names the open saved tab from its stored audio. This is how a tab saved
    /// before recognition existed, or one whose first lookup failed, gets a
    /// match without every field being typed by hand.
    func identifySavedSong() {
        guard canIdentifySavedSong, let id = savedTabID else { return }
        let library = self.library
        beginRecognition(for: id) {
            let loaded = try await library.load(id)
            return try await SongRecognitionService.identify(audioURL: loaded.audioURL)
        }
    }

    /// Starts one lookup and its deadline. Loading the audio is part of the
    /// operation, so a missing stored file is reported through the same card
    /// message as a catalog failure. The generation token keeps a late answer
    /// from an older attempt out of a newer one.
    private func beginRecognition(
        for id: UUID,
        operation: @escaping @Sendable () async throws -> RecognizedSong?
    ) {
        recognitionTask?.cancel()
        recognitionLookup?.cancel()
        recognitionGeneration &+= 1
        let generation = recognitionGeneration
        isIdentifyingSong = true
        isSavingRecognition = false
        isRecognitionTimedOut = false
        recognitionMessage = nil

        // Create the lookup before the outer task so a second attempt cannot
        // have its tracked lookup replaced by a late-starting older task.
        let lookup = Task { try await operation() }
        recognitionLookup = lookup

        recognitionTask = Task { [weak self] in
            // A one-shot ShazamKit match cannot be cancelled, so the watchdog
            // clears the card itself instead of waiting for the lookup to notice.
            let watchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.recognitionTimeout)
                guard !Task.isCancelled else { return }
                // Publish the reason before cancelling, so a cancellation that
                // resolves first cannot make the deadline look unexplained.
                await self?.timeOutRecognition(for: id, generation: generation)
                lookup.cancel()
            }
            defer { watchdog.cancel() }

            let outcome: Result<RecognizedSong?, Error>
            do {
                outcome = .success(try await lookup.value)
            } catch {
                outcome = .failure(error)
            }
            await self?.applyRecognition(outcome, to: id, generation: generation)
            self?.clearRecognitionLookup(generation: generation)
        }
    }

    /// Releases the finished lookup unless a newer attempt has replaced it.
    private func clearRecognitionLookup(generation: Int) {
        guard generation == recognitionGeneration else { return }
        recognitionLookup = nil
    }

    /// Shows the deadline even when the catalog never answers. A match that
    /// was already on its way is allowed to land and clear this message; a
    /// retry or an edit starts a new generation, so it cannot settle a newer
    /// attempt.
    private func timeOutRecognition(for id: UUID, generation: Int) async {
        guard generation == recognitionGeneration else { return }
        guard savedTabID == id, isIdentifyingSong else { return }
        isIdentifyingSong = false
        isRecognitionTimedOut = true
        recognitionMessage = SongRecognitionError.timedOut.localizedDescription
    }

    /// Writes a finished match into the saved record. A newer tab, a reopened
    /// record or a manual correction always wins over a late machine guess.
    private func applyRecognition(
        _ outcome: Result<RecognizedSong?, Error>,
        to id: UUID,
        generation: Int
    ) async {
        guard savedTabID == id,
              generation == recognitionGeneration,
              let current = songMetadata,
              !current.isUserEdited
        else { return }

        switch outcome {
        case .success(let recognized):
            isRecognitionTimedOut = false
            guard let recognized else {
                isIdentifyingSong = false
                recognitionMessage = "No song match. Try again, or add the details yourself."
                return
            }
            isSavingRecognition = true
            do {
                let loaded = try await library.updateSong(
                    id,
                    song: recognized.metadata.clamped(),
                    artworkData: recognized.artworkData,
                    replacingUserEdit: false
                )
                // The record on disk changed, so any listing already in flight
                // must not put the old filename or cover back on screen.
                libraryRevision += 1
                guard generation == recognitionGeneration,
                      savedTabID == id
                else {
                    if generation == recognitionGeneration {
                        isSavingRecognition = false
                    }
                    return
                }
                isSavingRecognition = false
                isIdentifyingSong = false
                isRecognitionTimedOut = false
                recognitionMessage = nil
                applySongRecord(loaded, artwork: recognized.artworkData)
            } catch TabLibraryError.songWasEdited {
                // The user corrected the details while this lookup was running.
                if generation == recognitionGeneration {
                    isSavingRecognition = false
                    isIdentifyingSong = false
                }
                return
            } catch {
                guard generation == recognitionGeneration else { return }
                isSavingRecognition = false
                isIdentifyingSong = false
                isRecognitionTimedOut = false
                recognitionMessage = "Matched \(recognized.metadata.title), but the details couldn't be saved."
            }
        case .failure(let error):
            // The watchdog already explained this attempt; a late failure has
            // nothing more useful to say. A superseded tab has nothing at all.
            if isRecognitionTimedOut { return }
            if error is CancellationError {
                guard generation == recognitionGeneration else { return }
                isIdentifyingSong = false
                // The watchdog cancels the lookup before it sets the timeout
                // message, so the cancellation can arrive first. Keep the reason.
                if recognitionMessage == nil {
                    recognitionMessage = SongRecognitionError.timedOut.localizedDescription
                    isRecognitionTimedOut = true
                }
                return
            }
            guard generation == recognitionGeneration else { return }
            isIdentifyingSong = false
            recognitionMessage = error.localizedDescription
        }
    }

    // MARK: - Library

    func loadRecentTabs() async {
        let revision = libraryRevision
        do {
            // Pruning here repairs a library left over-cap by a save that was
            // interrupted before its eviction pass.
            let listing = try await library.pruneToLimits()
            guard revision == libraryRevision else { return }
            apply(listing)
        } catch {
            guard revision == libraryRevision else { return }
            libraryError = error.localizedDescription
        }
    }

    /// Keeps the valid rows visible while reporting a record from a newer app
    /// version. Opening it directly is not possible, but it should not make the
    /// rest of the library look empty.
    private func apply(_ listing: TabLibraryListing) {
        recentTabs = listing.tabs
        if let version = listing.unsupportedVersions.first {
            libraryError = SavedTabError.unsupportedSchema(version).localizedDescription
        } else if listing.corruptCount > 0 {
            libraryError = "Some saved tabs couldn't be read. They are still on disk; try reopening the app."
        }
    }

    func dismissLibraryError() {
        libraryError = nil
    }

    func deleteSavedTab(_ id: UUID) async {
        guard let removed = recentTabs.first(where: { $0.id == id }) else { return }
        libraryRevision += 1
        // Remove the row before the disk delete so it cannot be tapped while the
        // folder is being removed. Restore only this row if the delete fails, so
        // a concurrent successful delete is not resurrected.
        recentTabs.removeAll { $0.id == id }
        do {
            try await library.delete(id)
            // A load that began while the folder was being removed can finish
            // with the row still present. Invalidate it and remove the row again.
            libraryRevision += 1
            recentTabs.removeAll { $0.id == id }
        } catch {
            libraryRevision += 1
            recentTabs.removeAll { $0.id == id }
            recentTabs.append(removed)
            recentTabs.sort { $0.createdAt > $1.createdAt }
            libraryError = error.localizedDescription
        }
    }

    // MARK: - Backup

    /// Writes every saved tab and its audio to one file for the share sheet.
    /// Returns nil when nothing could be written; the card shows the reason.
    func exportBackup() async -> URL? {
        guard !isBackingUp else { return nil }
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            let result = try await library.exportBackup(to: FileManager.default.temporaryDirectory)
            if result.skippedCount > 0 {
                backupMessage = "Exported \(result.tabCount) tabs. \(result.skippedCount) could not be read."
            }
            return result.url
        } catch {
            backupMessage = error.localizedDescription
            return nil
        }
    }

    /// Adds the tabs in a backup that are not already in the library.
    func importBackup(from url: URL) async {
        guard !isBackingUp else { return }
        isBackingUp = true
        defer { isBackingUp = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let result = try await library.importBackup(from: url)
            libraryRevision += 1
            apply(result.listing)
            var parts = ["Imported \(result.imported) \(result.imported == 1 ? "tab" : "tabs")."]
            if result.skippedExisting > 0 {
                parts.append("\(result.skippedExisting) already here.")
            }
            if result.skippedFull > 0 {
                parts.append("\(result.skippedFull) did not fit.")
            }
            if result.failed > 0 {
                parts.append("\(result.failed) could not be read.")
            }
            backupMessage = parts.joined(separator: " ")
        } catch {
            backupMessage = error.localizedDescription
        }
    }

    func dismissBackupMessage() {
        backupMessage = nil
    }

    /// Rebuilds a saved tab from its raw note events and reopens its source audio.
    /// The model is never run again.
    func openSavedTab(_ id: UUID) {
        guard !isWorking else { return }
        if recorder.isRecording { cancelRecording() }
        cancelScrub()
        player.stop()
        originalPlayer.unload()
        playbackMode = .tab
        document = nil
        lastResult = nil
        lastTitle = ""
        clearSongState()
        phase = .working(.openingTab)
        job?.cancel()
        // Release the last import's result; nothing is waiting for it now.
        transcription?.cancel()
        transcription = nil
        // Opening a tab is not an import, but it still owns the card. A
        // generation keeps a cancelled load from clearing a newer import's
        // phase, and a link that arrives meanwhile waits for this work.
        importGeneration &+= 1
        let generation = importGeneration

        job = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await self.library.load(id)
                try Task.checkCancellation()
                let built = TabDocumentBuilder.build(
                    result: loaded.saved.result,
                    title: loaded.saved.title,
                    maxFret: loaded.saved.maxFret,
                    capo: loaded.saved.capo,
                    transpose: loaded.saved.transpose,
                    voice: loaded.saved.voice
                )
                let artwork = await Self.readArtwork(at: loaded.artworkURL)
                try Task.checkCancellation()
                self.lastResult = loaded.saved.result
                self.lastTitle = loaded.saved.title
                self.maxFret = loaded.saved.maxFret
                self.capo = loaded.saved.capo
                self.transpose = loaded.saved.transpose
                self.originalPlayer.load(url: loaded.audioURL)
                self.playbackMode = .tab
                self.document = built
                self.applySongRecord(loaded, artwork: artwork)
                self.recognitionMessage = nil
                self.phase = .idle
                // A link that arrived while the tab was opening waited for it.
                self.startQueuedLink()
            } catch is CancellationError {
                if generation == importGeneration, !self.isWorking { self.phase = .idle }
            } catch {
                if generation == importGeneration, !Task.isCancelled {
                    self.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Drops a record whose save was cancelled. The row was published when the
    /// save landed, so the listing and its revision go with the folder.
    private func discardSavedTab(_ id: UUID) async {
        try? await library.delete(id)
        libraryRevision += 1
        recentTabs.removeAll { $0.id == id }
    }

    /// Copies the raw note events and source audio into the on-device library
    /// before the result is shown, so a finished tab cannot be lost to an
    /// unstructured task that never runs.
    private func saveFinishedTab(
        _ result: TranscriptionResult,
        song: SongMetadata,
        sourceURL: URL,
        noteCount: Int,
        capo: Int,
        transpose: Int
    ) async -> (audioURL: URL, id: UUID?, song: SongMetadata) {
        do {
            let stored = try await library.save(
                result: result,
                song: song,
                maxFret: maxFret,
                capo: capo,
                transpose: transpose,
                voice: .fullMix,
                noteCount: noteCount,
                sourceURL: sourceURL
            )
            // The library copy is durable now; drop the temporary import so a
            // saved tab is not kept twice.
            removeTemporarySource(sourceURL)
            libraryRevision += 1
            if let warning = stored.warning {
                libraryError = warning
            }
            // The save already pruned against the current listing, so apply its
            // post-save state directly instead of scanning the library again.
            apply(stored.listing)
            // The library's copy carries the validated song and artwork name.
            return (stored.tab.audioURL, stored.tab.saved.id, stored.tab.saved.song)
        } catch {
            libraryError = error.localizedDescription
            return (sourceURL, nil, song)
        }
    }

    // MARK: - Song details

    /// Stores a user correction. Only the editable song fields and the cover
    /// change; the transcription, arrangement and source audio are untouched.
    /// Every lookup that already ran is left alone, because a correction must
    /// never be replaced by a machine guess.
    func saveSongDetails(
        title: String,
        artist: String,
        album: String,
        releaseDate: String,
        artworkData: Data?
    ) async throws {
        guard let id = savedTabID, var song = songMetadata else {
            throw SongDetailsSaveError.noSavedTab
        }
        song.title = title
        song.artist = artist
        song.album = album
        song.releaseDate = releaseDate
        song.source = .manual
        song.isUserEdited = true

        // Claim the record before the write. A lookup that is already in flight
        // must lose to this correction, and the library refuses one that tries
        // to land after it.
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionLookup?.cancel()
        recognitionLookup = nil
        recognitionGeneration &+= 1
        isSavingRecognition = false
        isRecognitionTimedOut = false
        isIdentifyingSong = false
        let previous = songMetadata
        songMetadata = song
        recognitionMessage = nil

        do {
            let loaded = try await library.updateSong(
                id,
                song: song,
                artworkData: artworkData
            )
            libraryRevision += 1
            // The cover changed, so the card and the Recent row both move to it.
            applySongRecord(loaded, artwork: artworkData)
        } catch {
            songMetadata = previous
            throw error
        }
    }

    /// Applies a saved record to the model. The tab keeps its identity, so a
    /// rename updates the shared text and the MIDI file name without stopping
    /// playback or moving the playhead.
    private func applySongRecord(_ loaded: LoadedTab, artwork: Data?) {
        songMetadata = loaded.saved.song
        artworkData = artwork
        savedTabID = loaded.saved.id
        lastTitle = loaded.saved.title
        // Replace just this row: re-listing would rescan and prune the whole
        // library every time a title or cover changes.
        if let index = recentTabs.firstIndex(where: { $0.id == loaded.saved.id }) {
            recentTabs[index] = SavedTabSummary(
                saved: loaded.saved,
                byteCount: recentTabs[index].byteCount,
                artworkURL: loaded.artworkURL
            )
        }
        if let current = document, current.title != loaded.saved.title {
            document = current.retitled(loaded.saved.title)
        }
    }

    /// Reads a saved cover for the in-memory result card. Small file, but it is
    /// still read off the main actor so opening a tab cannot stall scrolling.
    private static func readArtwork(at url: URL?) async -> Data? {
        guard let url else { return nil }
        return await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
    }

    /// Deletes an app-owned temporary import after its library copy is ready,
    /// including the now-empty per-import folder. The sample lives in the bundle,
    /// so it is left alone.
    private func removeTemporarySource(_ sourceURL: URL) {
        let temporaryDirectory = FileManager.default.temporaryDirectory.standardizedFileURL
        let source = sourceURL.standardizedFileURL
        guard source.path.hasPrefix(temporaryDirectory.path + "/") else { return }

        try? FileManager.default.removeItem(at: source)
        let parent = source.deletingLastPathComponent().standardizedFileURL
        guard parent.path != temporaryDirectory.path,
              parent.path.hasPrefix(temporaryDirectory.path + "/"),
              let remaining = try? FileManager.default.contentsOfDirectory(atPath: parent.path),
              remaining.isEmpty
        else { return }
        try? FileManager.default.removeItem(at: parent)
    }
}

/// Keeps the picked-file copy failure message the same as it was when the
/// copy happened outside the import task.
private struct PickedFileImportError: LocalizedError {
    let message: String

    var errorDescription: String? {
        "Couldn't open that file. \(message)"
    }
}

/// Raised when a correction has nowhere to go, which can only happen after a
/// library save failed and the result was shown anyway.
enum SongDetailsSaveError: LocalizedError {
    case noSavedTab

    var errorDescription: String? {
        switch self {
        case .noSavedTab:
            return "This tab isn't in the library, so its details can't be saved."
        }
    }
}
