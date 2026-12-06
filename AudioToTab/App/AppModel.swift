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
    let player = TabPlayer()
    let originalPlayer = OriginalPlayer()
    let recorder = Recorder()

    private(set) var playbackMode: PlaybackMode = .tab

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
        switch playbackMode {
        case .tab:
            return player.isPlaying || player.isAwaitingPlayback
        case .original:
            return originalPlayer.isPlaying
        }
    }

    var isPlaybackPreparing: Bool {
        playbackMode == .tab && (player.isPreparing || !isTabPrepared)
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
        await player.prepare(
            notes: document.notes,
            duration: document.duration,
            documentID: document.id
        )
    }

    func togglePlayback() {
        switch playbackMode {
        case .tab:
            guard isTabPrepared, !player.isPreparing else { return }
            player.toggle()
        case .original:
            guard originalPlayer.isReady else { return }
            originalPlayer.toggle()
        }
    }

    func stopPlayback() {
        player.stop()
        originalPlayer.stop()
    }

    /// Changes which audio is playing at the same point in the clip. Original
    /// is available during a tab render; Tab waits until the current document's
    /// synth buffer exists. Both transports stop first so only one can be heard.
    func setPlaybackMode(_ newMode: PlaybackMode) {
        guard newMode != playbackMode else { return }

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
        guard let currentVoice = document?.voice,
              let rebuilt = rebuild(maxFret: maxFret, voice: currentVoice) else { return }
        self.maxFret = maxFret
        document = rebuilt
    }

    /// Rebuilds the tab from the note events already in hand. Switching voices
    /// never runs the model again, and leaves the transcription untouched.
    func setVoice(_ newVoice: TabVoice) {
        guard newVoice != document?.voice,
              let rebuilt = rebuild(maxFret: maxFret, voice: newVoice) else { return }
        document = rebuilt
    }

    /// The document is the one owner of the selected voice; this is the only
    /// place the existing note events are re-arranged for a new one.
    private func rebuild(maxFret: Int, voice: TabVoice) -> TabDocument? {
        guard let result = lastResult else { return nil }
        let built = TabDocumentBuilder.build(
            result: result,
            title: lastTitle,
            maxFret: maxFret,
            voice: voice
        )
        return built.noteCount > 0 ? built : nil
    }

    func reset() {
        job?.cancel()
        job = nil
        player.stop()
        originalPlayer.unload()
        playbackMode = .tab
        document = nil
        phase = .idle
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
        player.stop()
        originalPlayer.unload()
        playbackMode = .tab
        // A share can arrive while an older tab is on screen; drop it so the
        // working card is what the user sees.
        document = nil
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
                self.finish(result, title: acquired.title, sourceURL: acquired.sourceURL)
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func finish(_ result: TranscriptionResult, title: String, sourceURL: URL) {
        lastResult = result
        lastTitle = title

        let built = TabDocumentBuilder.build(
            result: result,
            title: title,
            maxFret: maxFret,
            voice: .fullMix
        )
        guard built.noteCount > 0 else {
            phase = .failed("Notes were transcribed, but none fit the guitar neck in a \(maxFret)-fret range. Try a wider fret range.")
            return
        }
        originalPlayer.load(url: sourceURL)
        playbackMode = .tab
        document = built
        phase = .idle
    }
}
