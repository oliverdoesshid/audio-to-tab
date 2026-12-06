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
    /// True when a render interrupted playback and should resume when it lands.
    /// The source switch reads this so it can carry the play intent over to the
    /// original file while the tab is silent.
    private(set) var isAwaitingPlayback = false
    private(set) var duration: Double = 0

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var audio: RenderedAudio?
    private var ticker: Task<Void, Never>?
    private var startedAt: Date?
    private var offset: Double = 0
    private var loadedKey: Int?
    /// The tab this buffer was prepared for. It lets the source picker reject a
    /// synth buffer left over from the previous voice or fret range without
    /// re-hashing every note on each redraw.
    private(set) var preparedDocumentID: UUID?
    /// Every prepare bumps this. A detached render that finishes after a newer
    /// request must not commit its audio or clear the newer request's spinner.
    private var prepareGeneration = 0
    /// Stop and New bump this, so a prepare that was in flight cannot restore an
    /// old playhead or start playing after the user has left the tab.
    private var transportGeneration = 0

    // MARK: - Loading

    /// Renders the tab once per distinct set of notes. Re-arranging the same
    /// notes onto different strings keeps the existing audio.
    func prepare(notes: [ArrangedNote], duration: Double, documentID: UUID) async {
        let resumeTime = currentTime
        let wasPlaying = isPlaying || isAwaitingPlayback
        prepareGeneration &+= 1
        let generation = prepareGeneration
        stop()
        isAwaitingPlayback = wasPlaying
        let request = transportGeneration
        self.duration = min(duration, TabAudioRenderer.maximumDuration)

        // Keep the visible clock where it was while the detached render runs.
        // Nothing is audible, but the highlight and a switch to the original
        // must not jump to 0:00. Stop/New still resets this because
        // restorePlayback is invalidated by transportGeneration.
        offset = min(max(0, resumeTime), self.duration)
        currentTime = offset

        let key = cacheKey(for: notes)
        if key == loadedKey, audio != nil {
            // This generation owns the spinner even though it has no render to
            // do. An older render will be discarded when it lands.
            isPreparing = false
            preparedDocumentID = documentID
            restorePlayback(at: resumeTime, wasPlaying: wasPlaying, request: request)
            return
        }

        isPreparing = true
        let rendered = await Task.detached(priority: .userInitiated) {
            TabAudioRenderer.render(notes: notes, duration: duration)
        }.value
        guard generation == prepareGeneration else { return }
        isPreparing = false

        audio = rendered
        self.duration = min(rendered.duration, TabAudioRenderer.maximumDuration)
        loadedKey = key
        preparedDocumentID = documentID
        restorePlayback(at: resumeTime, wasPlaying: wasPlaying, request: request)
    }

    /// Whether the loaded buffer belongs to this tab. This is what the source
    /// picker checks before allowing a switch back to the tab; a stale buffer
    /// from the previous voice or fret range must not play.
    func isPrepared(for documentID: UUID) -> Bool {
        audio != nil && preparedDocumentID == documentID
    }

    private func cacheKey(for notes: [ArrangedNote]) -> Int {
        var hasher = Hasher()
        for note in notes {
            hasher.combine(note.midi)
            hasher.combine(note.start)
            hasher.combine(note.end)
            hasher.combine(note.velocity)
        }
        return hasher.finalize()
    }

    /// Puts the transport back where it was before a rebuild. A voice switch
    /// should not drop the listener at 0:00, but Stop or New must win over an
    /// older prepare that was still rendering.
    private func restorePlayback(at time: Double, wasPlaying: Bool, request: Int) {
        guard request == transportGeneration else {
            isAwaitingPlayback = false
            return
        }
        offset = min(max(0, time), duration)
        currentTime = offset
        if wasPlaying {
            play()
        } else {
            isAwaitingPlayback = false
        }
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
        guard !isPreparing, let audio, !audio.samples.isEmpty, duration > 0 else { return }
        isAwaitingPlayback = false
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
        isAwaitingPlayback = false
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
        isAwaitingPlayback = false
        offset = target
        currentTime = target
    }

    func stop() {
        transportGeneration &+= 1
        node?.stop()
        stopTicking()
        isPlaying = false
        isAwaitingPlayback = false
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
