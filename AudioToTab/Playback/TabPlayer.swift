import AVFoundation
import Foundation
import Observation

/// Plays the rendered tab and exposes the playhead so the UI can follow along.
///
/// `AVAudioPlayerNode` can only schedule a whole buffer or an `AVAudioFile`
/// segment, so resuming from a paused playhead means handing it a buffer that
/// starts at that sample rather than an offset into the original one.
@MainActor
@Observable
final class TabPlayer {
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var isPreparing = false
    private(set) var duration: Double = 0

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var audio: RenderedAudio?
    private var ticker: Task<Void, Never>?
    private var startedAt: Date?
    private var offset: Double = 0
    private var loadedKey: Int?

    // MARK: - Loading

    /// Renders the tab once per distinct set of pitches. Re-arranging the same
    /// notes onto different strings keeps the existing audio.
    func prepare(notes: [ArrangedNote], duration: Double) async {
        stop()
        self.duration = min(duration, TabAudioRenderer.maximumDuration)

        var hasher = Hasher()
        for note in notes {
            hasher.combine(note.midi)
            hasher.combine(note.start)
            hasher.combine(note.end)
            hasher.combine(note.velocity)
        }
        let key = hasher.finalize()
        if key == loadedKey, audio != nil { return }

        isPreparing = true
        let rendered = await Task.detached(priority: .userInitiated) {
            TabAudioRenderer.render(notes: notes, duration: duration)
        }.value
        isPreparing = false

        audio = rendered
        self.duration = min(rendered.duration, TabAudioRenderer.maximumDuration)
        loadedKey = key
    }

    /// Copies `audio` from `frame` onwards into a fresh PCM buffer.
    private func makeBuffer(from audio: RenderedAudio, startingAt frame: Int) -> AVAudioPCMBuffer? {
        let start = min(max(0, frame), audio.samples.count)
        let count = audio.samples.count - start
        guard count > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: audio.sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let channel = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = AVAudioFrameCount(count)
        audio.samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base + start, count: count)
        }
        return buffer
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
        guard let audio, !audio.samples.isEmpty, duration > 0 else { return }
        guard ensureEngine(), let node else { return }

        let startTime = min(max(0, offset), max(0, duration - 0.05))
        let frame = Int(startTime * audio.sampleRate)
        guard let buffer = makeBuffer(from: audio, startingAt: frame) else { return }

        node.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        node.play()
        startedAt = Date()
        currentTime = startTime
        isPlaying = true
        startTicking()
    }

    private func pause() {
        node?.stop()
        offset = currentTime
        isPlaying = false
        stopTicking()
    }

    func stop() {
        node?.stop()
        stopTicking()
        isPlaying = false
        offset = 0
        currentTime = 0
        startedAt = nil
    }

    private func tick() {
        guard let startedAt else { return }
        let elapsed = offset + Date().timeIntervalSince(startedAt)
        if elapsed >= duration {
            stop()
            return
        }
        currentTime = elapsed
    }

    /// Moves the playhead at about 30 Hz. Cancelling the task is the whole teardown.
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

    // MARK: - Engine

    private func ensureEngine() -> Bool {
        if engine != nil { return true }

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        if let format = AVAudioFormat(standardFormatWithSampleRate: TabAudioRenderer.sampleRate, channels: 1) {
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        do {
            try engine.start()
        } catch {
            return false
        }
        self.engine = engine
        self.node = node
        return true
    }
}
