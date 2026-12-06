import Foundation

/// Writes the arranged notes as a single-track Standard MIDI File.
///
/// The export deliberately does not guess a beat grid: it uses a fixed 120 BPM
/// tempo and maps the document's seconds directly onto ticks, with tick 0 at the
/// start of the clip. There is no lead-in or other offset.
enum MidiExporter {
    static let tempoBPM = 120
    static let ticksPerQuarterNote = 480
    static let microsecondsPerQuarterNote = 500_000
    /// The largest delta a four-byte variable-length quantity can carry.
    static let maximumTick = 0x0FFF_FFFF

    static var ticksPerSecond: Double {
        Double(ticksPerQuarterNote) * Double(tempoBPM) / 60
    }

    /// Converts a clip time to a MIDI tick. Negative and non-finite times map to
    /// zero so malformed input cannot produce an invalid delta time.
    static func tick(for seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        let ticks = max(0, seconds) * ticksPerSecond
        guard ticks < Double(maximumTick) else { return maximumTick }
        return Int(ticks.rounded())
    }

    /// A portable filename for the share sheet. Repeated punctuation is collapsed
    /// so a title made mostly of separators still produces a sensible name.
    static func fileName(for title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var safe = ""
        var lastWasDash = false
        for character in trimmed {
            if character.isLetter || character.isNumber || character == "_" || character == "-" {
                safe.append(character)
                lastWasDash = false
            } else if !lastWasDash {
                safe.append("-")
                lastWasDash = true
            }
        }
        let base = safe.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return "\(base.isEmpty ? "tab" : String(base.prefix(48))).mid"
    }

    static func data(notes: [ArrangedNote]) -> Data {
        var events: [Event] = []
        events.reserveCapacity(notes.count * 2)

        for note in notes {
            // Leave room for the mandatory one-tick minimum duration while keeping
            // every delta encodable as a four-byte variable-length quantity.
            let start = min(tick(for: note.start), maximumTick - 1)
            let end = min(maximumTick, max(start + 1, tick(for: note.end)))
            let pitch = UInt8(min(max(note.midi, 0), 127))
            let velocity = UInt8(max(1, Int((clampedVelocity(note.velocity) * 127).rounded())))

            events.append(Event(tick: start, order: .noteOn, bytes: [0x90, pitch, velocity]))
            events.append(Event(tick: end, order: .noteOff, bytes: [0x80, pitch, 0]))
        }

        // A note-off comes before a note-on at the same tick, so adjacent notes
        // and a changed pitch do not overlap in the exported track.
        events.sort { lhs, rhs in
            if lhs.tick != rhs.tick { return lhs.tick < rhs.tick }
            if lhs.order != rhs.order { return lhs.order.rawValue < rhs.order.rawValue }
            return lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
        }

        var track = Data()
        appendVariableLength(0, to: &track)
        track.append(contentsOf: [UInt8]([0xFF, 0x51, 0x03]))
        appendUInt24(UInt32(microsecondsPerQuarterNote), to: &track)

        var lastTick = 0
        for event in events {
            appendVariableLength(event.tick - lastTick, to: &track)
            track.append(contentsOf: event.bytes)
            lastTick = event.tick
        }

        appendVariableLength(0, to: &track)
        track.append(contentsOf: [UInt8]([0xFF, 0x2F, 0x00]))

        var file = Data()
        file.append(contentsOf: Array("MThd".utf8))
        appendUInt32(6, to: &file)
        appendUInt16(0, to: &file) // format 0: one track
        appendUInt16(1, to: &file)
        appendUInt16(UInt16(ticksPerQuarterNote), to: &file)

        file.append(contentsOf: Array("MTrk".utf8))
        appendUInt32(UInt32(track.count), to: &file)
        file.append(contentsOf: track)
        return file
    }

    private enum EventOrder: Int {
        case noteOff = 0
        case noteOn = 1
    }

    private struct Event {
        let tick: Int
        let order: EventOrder
        let bytes: [UInt8]
    }

    private static func clampedVelocity(_ velocity: Double) -> Double {
        guard velocity.isFinite else { return 0 }
        return min(max(velocity, 0), 1)
    }

    private static func appendVariableLength(_ value: Int, to data: inout Data) {
        var remaining = max(0, value)
        var bytes = [UInt8(remaining & 0x7F)]
        remaining >>= 7
        while remaining > 0 {
            bytes.append(UInt8(remaining & 0x7F) | 0x80)
            remaining >>= 7
        }
        data.append(contentsOf: bytes.reversed())
    }

    private static func appendUInt24(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }
}
