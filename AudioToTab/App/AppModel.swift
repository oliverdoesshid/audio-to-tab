import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case idle
        case working(String)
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

    /// Editing is offered only when there is a record to update.
    var canEditSongDetails: Bool { savedTabID != nil && songMetadata != nil }

    /// Recognition is best-effort and must not hold a finished tab hostage, so
    /// the whole lookup runs against this deadline.
    private static let recognitionTimeout: UInt64 = 25_000_000_000

    private var lastResult: TranscriptionResult?
    private var lastTitle = ""
    private var job: Task<Void, Never>?

    var isWorking: Bool {
        if case .working = phase { return true }
        return false
    }

    var workingLabel: String? {
        if case .working(let label) = phase { return label }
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
    func importPickedFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: copy)
            importFile(copy)
        } catch {
            reportError("Couldn't open that file. \(error.localizedDescription)")
        }
    }

    func reportError(_ message: String) {
        phase = .failed(message)
    }

    func importFile(_ url: URL) {
        run { try await AudioAcquirer.acquire(fromFile: url) }
    }

    /// Picks up a file another app shared into the extension, if one is waiting.
    func importPendingShare() {
        guard !isWorking, let file = ShareInbox.takePendingFile() else { return }
        importFile(file)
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
        job?.cancel()
        job = nil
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
        songMetadata = nil
        artworkData = nil
        isIdentifyingSong = false
        recognitionMessage = nil
        savedTabID = nil
    }

    func dismissError() {
        if case .failed = phase { phase = .idle }
    }

    // MARK: - Pipeline

    private func run(
        _ firstStep: String = "Opening audio…",
        _ acquire: @escaping @Sendable () async throws -> AcquiredAudio
    ) {
        guard !isWorking else { return }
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
        phase = .working(firstStep)
        job?.cancel()

        job = Task { [weak self] in
            guard let self else { return }
            do {
                let acquired = try await acquire()
                try Task.checkCancellation()

                self.phase = .working("Listening for notes…")
                let audio = acquired.audio
                let result = try await Task.detached(priority: .userInitiated) {
                    try BasicPitchPipeline.transcribe(audio)
                }.value
                try Task.checkCancellation()

                self.phase = .working("Writing the tab…")
                await self.finish(
                    result,
                    fallbackTitle: acquired.title,
                    sourceURL: acquired.sourceURL
                )
            } catch is CancellationError {
                // A superseded job must not clear the phase of the import that
                // replaced it.
                if !self.isWorking { self.phase = .idle }
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func finish(
        _ result: TranscriptionResult,
        fallbackTitle: String,
        sourceURL: URL
    ) async {
        // The tab is written before any network work, so a slow or failed
        // lookup can never cost the transcription. The song is named afterwards,
        // and a filename can dwarf the stored limit, so it is clamped first.
        let song = SongMetadata(title: fallbackTitle, source: .filename).clamped()
        cancelScrub()
        lastResult = result
        lastTitle = song.title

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
        phase = .working("Saving tab…")
        let saved = await saveFinishedTab(
            result,
            song: song,
            sourceURL: sourceURL,
            noteCount: built.noteCount,
            capo: capo,
            transpose: transpose
        )
        // A superseded job must not put its tab over the one that replaced it.
        // The save above still stands, so the work is not lost.
        guard !Task.isCancelled else { return }

        originalPlayer.load(url: saved.audioURL)
        playbackMode = .tab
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

    /// Names a tab that is already on disk. Nothing waits on this: the song card
    /// shows an identifying line until the lookup settles, and the tab stays
    /// usable throughout. A match is written back through the library, so it
    /// survives relaunch just like a manual correction.
    private func identifySong(for id: UUID, audioURL: URL) {
        recognitionTask?.cancel()
        isIdentifyingSong = true
        recognitionMessage = nil

        recognitionTask = Task { [weak self] in
            let lookup = Task { try await SongRecognitionService.identify(audioURL: audioURL) }
            // A one-shot ShazamKit match cannot be cancelled, so the watchdog
            // clears the card itself instead of waiting for the lookup to notice.
            let watchdog = Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.recognitionTimeout)
                guard !Task.isCancelled else { return }
                lookup.cancel()
                await self?.timeOutRecognition(for: id)
            }
            defer { watchdog.cancel() }

            let outcome: Result<RecognizedSong?, Error>
            do {
                outcome = .success(try await lookup.value)
            } catch {
                outcome = .failure(error)
            }
            await self?.applyRecognition(outcome, to: id)
        }
    }

    /// Shows the deadline even when the catalog never answers.
    private func timeOutRecognition(for id: UUID) async {
        guard savedTabID == id, isIdentifyingSong else { return }
        isIdentifyingSong = false
        recognitionMessage = SongRecognitionError.timedOut.localizedDescription
    }

    /// Writes a finished match into the saved record. A newer tab, a reopened
    /// record or a manual correction always wins over a late machine guess.
    private func applyRecognition(
        _ outcome: Result<RecognizedSong?, Error>,
        to id: UUID
    ) async {
        guard savedTabID == id,
              let current = songMetadata,
              !current.isUserEdited
        else { return }

        isIdentifyingSong = false
        switch outcome {
        case .success(let recognized):
            guard let recognized else {
                recognitionMessage = "No song match. Add the details yourself."
                return
            }
            do {
                let loaded = try await library.updateSong(
                    id,
                    song: recognized.metadata.clamped(),
                    artworkData: recognized.artworkData,
                    replacingUserEdit: false
                )
                guard savedTabID == id else { return }
                recognitionMessage = nil
                applySongRecord(loaded, artwork: recognized.artworkData)
            } catch TabLibraryError.songWasEdited {
                // The user corrected the details while this lookup was running.
                return
            } catch {
                recognitionMessage = "Matched \(recognized.metadata.title), but the details couldn't be saved."
            }
        case .failure(let error):
            // The watchdog has already explained a timeout, and a superseded tab
            // has nothing to say.
            if error is CancellationError { return }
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
        phase = .working("Opening tab…")
        job?.cancel()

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
            } catch is CancellationError {
                if !self.isWorking { self.phase = .idle }
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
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
