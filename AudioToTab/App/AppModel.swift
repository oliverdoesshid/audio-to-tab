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
    let recorder = Recorder()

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
        guard let result = lastResult else { return }
        self.maxFret = maxFret
        let rebuilt = TabDocumentBuilder.build(result: result, title: lastTitle, maxFret: maxFret)
        guard rebuilt.noteCount > 0 else { return }
        document = rebuilt
    }

    func reset() {
        job?.cancel()
        job = nil
        player.stop()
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
                self.finish(result, title: acquired.title)
            } catch is CancellationError {
                self.phase = .idle
            } catch {
                self.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func finish(_ result: TranscriptionResult, title: String) {
        lastResult = result
        lastTitle = title

        let built = TabDocumentBuilder.build(result: result, title: title, maxFret: maxFret)
        guard built.noteCount > 0 else {
            phase = .failed("Notes were transcribed, but none fit the guitar neck in a \(maxFret)-fret range. Try a wider fret range.")
            return
        }
        document = built
        phase = .idle
    }
}
