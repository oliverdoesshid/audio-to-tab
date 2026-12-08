import AVFoundation
import Foundation
import Observation

/// Plays a short, harmonic-rich reference pitch through the speaker.
///
/// The tuner owns the microphone and tears its engine down before this player
/// starts, so the two audio paths never overlap. The harmonics keep the low
/// strings audible on a phone speaker, whose small driver cannot reproduce a
/// low E fundamental at a useful level.
@MainActor
@Observable
final class ReferenceTonePlayer {
    private(set) var isPlaying = false
    private(set) var playingString: GuitarString?

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var sessionActive = false
    private var playbackGeneration = 0
    private var completion: (@MainActor () -> Void)?
    private var watchdog: Task<Void, Never>?

    /// Start a tone and call `completion` once its audio has finished, or once
    /// the watchdog has given up on a stalled engine. A manual `stop()` clears
    /// the completion without calling it.
    func play(
        _ string: GuitarString,
        completion: @escaping @MainActor () -> Void
    ) throws {
        stop()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            sessionActive = true

            let sampleRate = ReferenceTone.sampleRate
            guard let format = AVAudioFormat(
                standardFormatWithSampleRate: sampleRate,
                channels: 1
            ) else {
                throw ReferenceToneError.unavailable
            }

            let samples = ReferenceTone.samples(for: string.frequency)
            guard !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(
                    pcmFormat: format,
                    frameCapacity: AVAudioFrameCount(samples.count)
                  ),
                  let channel = buffer.floatChannelData?[0] else {
                throw ReferenceToneError.unavailable
            }

            buffer.frameLength = AVAudioFrameCount(samples.count)
            for (index, sample) in samples.enumerated() {
                channel[index] = sample
            }

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            self.engine = engine
            self.player = player
            self.completion = completion

            engine.prepare()
            try engine.start()

            playbackGeneration &+= 1
            let generation = playbackGeneration
            isPlaying = true
            playingString = string

            player.scheduleBuffer(
                buffer,
                at: nil,
                options: [],
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.finish(generation: generation)
                }
            }
            player.play()

            // AVAudioPlayerNode completion is normally enough. This watchdog
            // covers an engine that stops without delivering its callback
            // (for example, a route change or interruption).
            watchdog = Task { @MainActor [weak self] in
                do {
                    let nanoseconds = UInt64(
                        (ReferenceTone.duration + 0.5) * 1_000_000_000
                    )
                    try await Task<Never, Never>.sleep(nanoseconds: nanoseconds)
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self?.finish(generation: generation)
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        guard sessionActive || player != nil || engine != nil else { return }

        playbackGeneration &+= 1
        completion = nil
        watchdog?.cancel()
        watchdog = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        sessionActive = false
        isPlaying = false
        playingString = nil
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private func finish(generation: Int) {
        guard generation == playbackGeneration, isPlaying else { return }
        let completion = completion
        stop()
        completion?()
    }
}

private enum ReferenceToneError: Error {
    case unavailable
}
