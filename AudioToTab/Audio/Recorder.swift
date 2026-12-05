import AVFoundation
import Foundation
import Observation

/// Records a clip from the microphone into the app's temporary directory.
///
/// A clean solo instrument held close to the phone is the case the note model handles
/// best, so this is the shortest path from playing something to seeing the tab. The
/// clip is written as AAC/m4a and then goes through the same `AudioAcquirer` →
/// `BasicPitchPipeline` path as an imported file: nothing in the transcription side is
/// special-cased for it.
@MainActor
@Observable
final class Recorder {
    enum State: Equatable {
        case idle
        case recording
        case denied
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Seconds since recording began, for the timer.
    private(set) var elapsed: Double = 0
    /// Input level, 0...1, mapped from the recorder's dB metering.
    private(set) var level: Double = 0

    private var recorder: AVAudioRecorder?
    private var ticker: Task<Void, Never>?
    private var startedAt: Date?
    private var fileURL: URL?

    var isRecording: Bool { state == .recording }

    // MARK: - Transport

    func start() async {
        guard state != .recording else { return }

        guard await Self.requestAccess() else {
            state = .denied
            return
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
        } catch {
            state = .failed("The microphone couldn't be opened. \(error.localizedDescription)")
            return
        }

        do {
            // Its own folder, named for the title the tab will get rather than for the
            // file system, so the pipeline's filename-derived title reads "Recording".
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("recording-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("Recording.m4a")

            let recorder = try AVAudioRecorder(url: url, settings: Self.settings)
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
                state = .failed("Recording couldn't start.")
                return
            }

            self.recorder = recorder
            fileURL = url
            startedAt = Date()
            elapsed = 0
            level = 0
            state = .recording
            startTicking()
        } catch {
            state = .failed("Recording couldn't start. \(error.localizedDescription)")
        }
    }

    /// Stops and hands back the file, or `nil` when nothing was captured.
    func stop() -> URL? {
        guard state == .recording else { return nil }
        recorder?.stop()
        recorder = nil
        stopTicking()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        state = .idle
        let url = fileURL
        fileURL = nil
        return url
    }

    /// Drops a denial or failure notice — called when the app becomes active, so
    /// returning from Settings with the microphone granted doesn't leave the old
    /// message on the card.
    func clearMessage() {
        switch state {
        case .denied, .failed:
            state = .idle
        case .idle, .recording:
            break
        }
    }

    // MARK: - Metering

    private static let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44_100,
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
    ]

    /// Drives the timer label and the meter. A cancellable task needs no run-loop
    /// mode to keep firing while the screen scrolls, so there is no `Timer` to
    /// invalidate or hop back to the main actor from.
    private func startTicking() {
        stopTicking()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    private func tick() {
        guard let recorder, let startedAt else { return }
        recorder.updateMeters()
        // averagePower is -160 dB (silence) to 0 dB (full scale); map the top 50 dB.
        let decibels = Double(recorder.averagePower(forChannel: 0))
        level = max(0, min(1, (decibels + 50) / 50))
        elapsed = Date().timeIntervalSince(startedAt)
    }

    private static func requestAccess() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        default:
            return await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
    }
}
