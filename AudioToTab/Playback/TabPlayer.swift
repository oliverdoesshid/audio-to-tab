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
    private struct PreparedAudio {
        let key: Int
        let documentID: UUID
        let audio: RenderedAudio
    }

    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var isPreparing = false
    private(set) var duration: Double = 0

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var ticker: Task<Void, Never>?
    private var startedAt: Date?
    private var offset: Double = 0
    /// The rendered buffer and the tab it belongs to. Keeping them together
    /// means a cached buffer can be reused without losing the document check
    /// that keeps a stale voice from playing.
    private var prepared: PreparedAudio?
    /// Every prepare bumps this. A detached render that finishes after a newer
    /// request must not commit its audio or clear the newer request's spinner.
    private var prepareGeneration = 0

    // MARK: - Loading

    /// Renders the tab once per distinct set of notes. A new document stops
    /// playback at 0:00; re-arranging the same notes onto different strings
    /// keeps the existing audio without resuming it.
    func prepare(notes: [ArrangedNote], duration: Double, documentID: UUID) async {
        prepareGeneration &+= 1
        let generation = prepareGeneration
        stop()
        self.duration = min(duration, TabAudioRenderer.maximumDuration)

        let key = cacheKey(for: notes, duration: self.duration)
        if let current = prepared, current.key == key {
            // This generation owns the spinner even though it has no render to
            // do. An older render will be discarded when it lands.
            isPreparing = false
            prepared = PreparedAudio(key: key, documentID: documentID, audio: current.audio)
            return
        }

        isPreparing = true
        let rendered = await Task.detached(priority: .userInitiated) {
            TabAudioRenderer.render(notes: notes, duration: duration)
        }.value
        guard generation == prepareGeneration else { return }
        isPreparing = false

        self.duration = min(rendered.duration, TabAudioRenderer.maximumDuration)
        prepared = PreparedAudio(key: key, documentID: documentID, audio: rendered)
    }

    /// Whether the loaded buffer belongs to this tab. This is what the source
    /// picker checks before allowing a switch back to the tab; a stale buffer
    /// from the previous voice or fret range must not play.
    func isPrepared(for documentID: UUID) -> Bool {
        prepared?.documentID == documentID
    }

    private func cacheKey(for notes: [ArrangedNote], duration: Double) -> Int {
        var hasher = Hasher()
        for note in notes {
            hasher.combine(note.midi)
            hasher.combine(note.start)
            hasher.combine(note.end)
            hasher.combine(note.velocity)
        }
        // The rendered buffer length is part of its identity too; a new tab
        // with the same notes but a different duration must not reuse it.
        hasher.combine(duration)
        return hasher.finalize()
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
        guard !isPreparing, let audio = prepared?.audio,
              !audio.samples.isEmpty, duration > 0 else { return }
        guard ensureEngine(), let node else { return }

        // Match OriginalPlayer: Play at the end starts a new pass rather than
        // scheduling a buffer that the ticker would stop on its first tick.
        let startTime: Double
        if offset >= duration - 0.05 {
            startTime = 0
        } else {
            startTime = min(max(0, offset), max(0, duration - 0.05))
        }
        offset = startTime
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

    /// Moves the playhead without discarding the rendered audio. The caller
    /// resumes explicitly when switching between the tab and the source.
    func seek(to time: Double) {
        guard !isPreparing else { return }
        let target = min(max(0, time), duration)
        node?.stop()
        stopTicking()
        isPlaying = false
        offset = target
        currentTime = target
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
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)

        // The tuner owns the microphone session while its sheet is open and
        // deactivates it on close. An engine left from an earlier play may be
        // running against that stale session (or have stopped), so never trust
        // a cached engine without restarting it against the new session.
        if let engine {
            engine.stop()
            do {
                try engine.start()
                return true
            } catch {
                self.engine = nil
                node = nil
            }
        }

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
