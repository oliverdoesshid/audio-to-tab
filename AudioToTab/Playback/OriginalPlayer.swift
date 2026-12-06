import AVFoundation
import Foundation
import Observation

/// Plays the file the transcription came from, so the tab highlight can be
/// compared with what the model actually heard.
///
/// This is deliberately separate from `TabPlayer`: the original is decoded by
/// AVFoundation at its own sample rate, while the tab synth is rendered from
/// the arranged notes. Both expose the same clock shape, and the result screen
/// picks one at a time.
@MainActor
@Observable
final class OriginalPlayer {
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isReady = false
    private(set) var errorMessage: String?
    /// The file this transport is holding, or last tried. It is the single
    /// source-of-truth for whether the result has original audio at all.
    private(set) var sourceURL: URL?

    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?

    // MARK: - Loading

    /// Opens the source file. Loading is synchronous because AVAudioPlayer only
    /// reads the header and prepares its buffers; the call happens once per
    /// finished transcription, not while the user is dragging a control.
    func load(url: URL) {
        if sourceURL == url, player != nil { return }
        stop()
        sourceURL = url
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            _ = player.prepareToPlay()
            self.player = player
            duration = player.duration
            isReady = true
            errorMessage = nil
        } catch {
            player = nil
            duration = 0
            isReady = false
            errorMessage = "The original audio couldn't be played."
        }
    }

    func unload() {
        stop()
        player = nil
        sourceURL = nil
        duration = 0
        isReady = false
        errorMessage = nil
    }

    // MARK: - Transport

    func toggle() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    private func play() {
        guard let player, isReady else { return }
        // Tapping play at the end starts the comparison again rather than doing
        // nothing.
        if player.currentTime >= duration - 0.05 {
            player.currentTime = 0
            currentTime = 0
        }
        configureSession()
        guard player.play() else {
            errorMessage = "The original audio couldn't start playing."
            return
        }
        isPlaying = true
        errorMessage = nil
        startTicking()
    }

    private func pause() {
        guard let player else { return }
        player.pause()
        currentTime = player.currentTime
        isPlaying = false
        stopTicking()
    }

    /// Moves the source clock without starting playback. Used when the user
    /// switches between the original and the tab at the same spot.
    func seek(to time: Double) {
        guard let player else { return }
        let target = min(max(0, time), duration)
        player.currentTime = target
        currentTime = target
    }

    func stop() {
        player?.stop()
        player?.currentTime = 0
        stopTicking()
        isPlaying = false
        currentTime = 0
    }

    // MARK: - Clock

    private func tick() {
        guard let player else { return }
        currentTime = player.currentTime
        if !player.isPlaying {
            isPlaying = false
            stopTicking()
        }
    }

    /// Moves the playhead at about 30 Hz, matching the tab player's cadence so
    /// the highlight does not stutter when the source changes.
    private func startTicking() {
        stopTicking()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }
}
