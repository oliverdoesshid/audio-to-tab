import Foundation

/// A single transcribed note, in seconds from the start of the audio.
struct NoteEvent: Codable, Hashable, Identifiable, Sendable {
    /// Stable index, assigned when the transcription is finished.
    let id: Int
    var start: Double
    var end: Double
    /// MIDI note number (69 = A4 = 440 Hz).
    var midi: Int
    /// Model activation strength, 0...1.
    var velocity: Double
}

enum NoteName {
    static func pitchClass(_ midi: Int) -> Int {
        let pc = midi % 12
        return pc < 0 ? pc + 12 : pc
    }
}

/// Audio decoded to mono float samples at a known sample rate.
struct MonoAudio: Sendable {
    var samples: [Float]
    var sampleRate: Double

    var duration: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }

    var peakLevel: Float { samples.reduce(0) { max($0, abs($1)) } }
}

/// Which engine produced a transcription, for display in the UI.
struct TranscriptionEngineInfo: Codable, Sendable {
    var name: String
    var detail: String
}

struct TranscriptionResult: Codable, Sendable {
    var notes: [NoteEvent]
    var duration: Double
    var engine: TranscriptionEngineInfo
}
