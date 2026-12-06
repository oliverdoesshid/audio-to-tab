import Foundation

@main
struct MidiExportTimingTests {
    static func main() {
        do {
            try run()
            print("PASS  MIDI header, fixed tempo, zero offset, note timing and filename")
        } catch {
            fatalError("MIDI export timing failed: \(error)")
        }
    }

    private static func run() throws {
        let notes = [
            ArrangedNote(id: 0, start: 0.0, end: 0.5, midi: 64, string: 0, fret: 0, velocity: 1.0),
            ArrangedNote(id: 1, start: 0.125, end: 0.375, midi: 60, string: 1, fret: 1, velocity: 0.5),
            ArrangedNote(id: 2, start: 1.0, end: 1.25, midi: 67, string: 2, fret: 3, velocity: 0.0),
        ]

        let parsed = try parse(MidiExporter.data(notes: notes))
        try expect(parsed.division == 480, "division should be 480 ticks per quarter")
        try expect(parsed.tempo == 500_000, "fixed tempo should be 500000 microseconds per quarter")
        try expect(parsed.tempoTick == 0, "tempo must be established at tick zero")
        try expect(parsed.endTick == 1200, "end-of-track should follow the last note at tick 1200")
        try expect(MidiExporter.ticksPerSecond == 960, "120 BPM at 480 PPQ should be 960 ticks per second")

        // Times are measured from clip zero, not normalized to the first note.
        try expect(MidiExporter.tick(for: 0.0) == 0, "zero seconds should be tick zero")
        try expect(MidiExporter.tick(for: 0.5) == 480, "0.5 seconds should be 480 ticks")
        try expect(MidiExporter.tick(for: 1.0) == 960, "1 second should be 960 ticks")

        var completed: [Int: (start: Int, end: Int, velocity: Int)] = [:]
        var open: [Int: (start: Int, velocity: Int)] = [:]
        for event in parsed.events {
            switch event.kind {
            case .noteOn(let midi, let velocity):
                open[midi] = (event.tick, velocity)
            case .noteOff(let midi):
                guard let start = open.removeValue(forKey: midi) else {
                    throw TestFailure("note-off without a note-on for MIDI \(midi)")
                }
                completed[midi] = (start.start, event.tick, start.velocity)
            case .tempo:
                break
            }
        }
        try expect(open.isEmpty, "every exported note should be closed")
        try expect(completed.count == notes.count, "all notes should be present exactly once")

        try expectNote(completed[64], start: 0, end: 480, velocity: 127, label: "first note")
        try expectNote(completed[60], start: 120, end: 360, velocity: 64, label: "mid note")
        try expectNote(completed[67], start: 960, end: 1200, velocity: 1, label: "late quiet note")

        // A zero-length arranged note still gets a valid one-tick duration.
        let zeroLength = try parse(MidiExporter.data(notes: [
            ArrangedNote(id: 3, start: 0.25, end: 0.25, midi: 69, string: 0, fret: 0, velocity: 1.0),
        ]))
        var zeroNote: (start: Int, end: Int)?
        for event in zeroLength.events {
            if case .noteOn = event.kind { zeroNote = (event.tick, 0) }
            if case .noteOff = event.kind, let start = zeroNote?.start {
                zeroNote = (start, event.tick)
            }
        }
        try expect(zeroNote?.start == 240 && zeroNote?.end == 241,
                   "zero-length note should start at tick 240 and end at 241")

        // At a shared tick, the old note is released before the next one starts.
        let adjacent = try parse(MidiExporter.data(notes: [
            ArrangedNote(id: 4, start: 0.0, end: 0.5, midi: 60, string: 0, fret: 0, velocity: 1.0),
            ArrangedNote(id: 5, start: 0.5, end: 1.0, midi: 62, string: 1, fret: 0, velocity: 1.0),
        ]))
        let atBoundary = adjacent.events.filter { $0.tick == 480 }
        try expect(atBoundary.count == 2, "one note-off and one note-on should share tick 480")
        if atBoundary.count == 2 {
            guard case .noteOff(60) = atBoundary[0].kind else {
                throw TestFailure("note-off should come first at tick 480")
            }
            guard case .noteOn(62, _) = atBoundary[1].kind else {
                throw TestFailure("note-on should follow the note-off at tick 480")
            }
        }

        try expect(MidiExporter.fileName(for: "Riff / Take 2") == "Riff-Take-2.mid",
                   "filename should be safe and keep the .mid extension")
        try expect(!MidiExporter.fileName(for: "../../etc/passwd").contains("/"),
                   "filename should not carry path separators")

        let clampedPitches = try parse(MidiExporter.data(notes: [
            ArrangedNote(id: 6, start: 0.0, end: 0.1, midi: 200, string: 0, fret: 0, velocity: 1.0),
            ArrangedNote(id: 7, start: 0.2, end: 0.3, midi: -5, string: 1, fret: 0, velocity: 1.0),
        ]))
        var pitches: [Int] = []
        for event in clampedPitches.events {
            if case .noteOn(let midi, _) = event.kind { pitches.append(midi) }
        }
        try expect(pitches.sorted() == [0, 127], "MIDI pitch data must stay in 0...127")
    }

    private static func expectNote(
        _ note: (start: Int, end: Int, velocity: Int)?,
        start: Int,
        end: Int,
        velocity: Int,
        label: String
    ) throws {
        guard let note else { throw TestFailure("missing \(label)") }
        try expect(note.start == start, "\(label) start \(note.start), expected \(start)")
        try expect(note.end == end, "\(label) end \(note.end), expected \(end)")
        try expect(note.velocity == velocity, "\(label) velocity \(note.velocity), expected \(velocity)")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw TestFailure(message) }
    }

    private struct TestFailure: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }

    private enum ParsedKind {
        case noteOn(Int, Int)
        case noteOff(Int)
        case tempo(Int)
    }

    private struct ParsedEvent {
        let tick: Int
        let kind: ParsedKind
    }

    private struct ParsedFile {
        let division: Int
        let tempo: Int?
        let tempoTick: Int?
        let endTick: Int?
        let events: [ParsedEvent]
    }

    private static func parse(_ data: Data) throws -> ParsedFile {
        let bytes = [UInt8](data)
        try expect(bytes.count >= 22, "file is too short")
        try expect(Array(bytes[0..<4]) == Array("MThd".utf8), "missing MThd")
        try expect(readUInt32(bytes, 4) == 6, "header length should be 6")
        try expect(readUInt16(bytes, 8) == 0, "format should be 0")
        try expect(readUInt16(bytes, 10) == 1, "track count should be 1")
        let division = readUInt16(bytes, 12)
        try expect(Array(bytes[14..<18]) == Array("MTrk".utf8), "missing MTrk")
        let trackLength = readUInt32(bytes, 18)
        let trackStart = 22
        let trackEnd = trackStart + trackLength
        try expect(trackEnd == bytes.count, "track length \(trackLength) does not match file")

        var cursor = trackStart
        var tick = 0
        var tempo: Int?
        var tempoTick: Int?
        var endTick: Int?
        var events: [ParsedEvent] = []
        var sawEnd = false

        while cursor < trackEnd {
            tick += try readVariableLength(bytes, &cursor, limit: trackEnd)
            guard cursor < trackEnd else { throw TestFailure("event is missing a status byte") }
            let status = bytes[cursor]
            cursor += 1

            if status == 0xFF {
                guard cursor < trackEnd else { throw TestFailure("meta event is truncated") }
                let type = bytes[cursor]
                cursor += 1
                let length = try readVariableLength(bytes, &cursor, limit: trackEnd)
                guard cursor + length <= trackEnd else { throw TestFailure("meta payload is truncated") }
                if type == 0x51 {
                    try expect(length == 3, "tempo meta event should carry three bytes")
                    let value = (Int(bytes[cursor]) << 16)
                        | (Int(bytes[cursor + 1]) << 8)
                        | Int(bytes[cursor + 2])
                    tempo = value
                    tempoTick = tick
                    events.append(ParsedEvent(tick: tick, kind: .tempo(value)))
                }
                cursor += length
                if type == 0x2F {
                    try expect(length == 0, "end-of-track meta event should be empty")
                    endTick = tick
                    sawEnd = true
                    break
                }
                continue
            }

            guard cursor + 2 <= trackEnd else { throw TestFailure("note event is truncated") }
            let midi = Int(bytes[cursor])
            let velocity = Int(bytes[cursor + 1])
            cursor += 2
            switch status & 0xF0 {
            case 0x90 where velocity > 0:
                events.append(ParsedEvent(tick: tick, kind: .noteOn(midi, velocity)))
            case 0x80, 0x90:
                events.append(ParsedEvent(tick: tick, kind: .noteOff(midi)))
            default:
                throw TestFailure("unexpected MIDI status \(status)")
            }
        }

        try expect(sawEnd, "missing end-of-track event")
        return ParsedFile(
            division: division,
            tempo: tempo,
            tempoTick: tempoTick,
            endTick: endTick,
            events: events
        )
    }

    private static func readVariableLength(
        _ bytes: [UInt8],
        _ cursor: inout Int,
        limit: Int
    ) throws -> Int {
        var value = 0
        for count in 0..<4 {
            guard cursor < limit else { throw TestFailure("truncated variable-length number") }
            let byte = bytes[cursor]
            cursor += 1
            value = (value << 7) | Int(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
            if count == 3 { throw TestFailure("variable-length number exceeds four bytes") }
        }
        throw TestFailure("invalid variable-length number")
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> Int {
        (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> Int {
        (Int(bytes[offset]) << 24)
            | (Int(bytes[offset + 1]) << 16)
            | (Int(bytes[offset + 2]) << 8)
            | Int(bytes[offset + 3])
    }
}
