import Foundation

/// A guitar neck: open-string pitches plus the highest physical fret we allow.
struct Fretboard: Hashable, Sendable {
    struct OpenString: Hashable, Sendable {
        var name: String
        var midi: Int
    }

    /// Ordered from lowest to highest pitch (index 0 is the 6th string).
    var strings: [OpenString]
    /// Highest fret measured from the nut, not from the capo. A 17-fret neck
    /// with a capo at 12 still has only five frets above the capo.
    var maxFret: Int
    /// The fret the capo is clamped at. Tab and `Placement.fret` are relative to
    /// this position: fret 0 means the capo, not an open string.
    var capo: Int

    static func standard(maxFret: Int = 17, capo: Int = 0) -> Fretboard {
        Fretboard(
            strings: [
                OpenString(name: "E", midi: 40),   // 6th, low E
                OpenString(name: "A", midi: 45),
                OpenString(name: "D", midi: 50),
                OpenString(name: "G", midi: 55),
                OpenString(name: "B", midi: 59),
                OpenString(name: "e", midi: 64)    // 1st, high E
            ],
            maxFret: max(0, maxFret),
            capo: max(0, capo)
        )
    }

    var stringCount: Int { strings.count }

    /// Labels as they appear on tab paper: highest string on the top line.
    var displayLabels: [String] { strings.reversed().map(\.name) }

    var tuningDescription: String {
        strings.map(\.name).joined(separator: " ")
    }

    var lowestSoundingMidi: Int {
        (strings.first?.midi ?? 0) + capo
    }

    var highestSoundingMidi: Int {
        (strings.last?.midi ?? 0) + maxFret
    }

    /// Fret numbers printed in the tab are relative to the capo. This is the
    /// highest relative fret the physical neck still leaves available.
    var relativeMaxFret: Int {
        max(0, maxFret - capo)
    }

    /// Every (string, fret) that produces `midi` on this neck. The fret is
    /// measured from the capo, so a capo at 2 makes a low E-string F# a fret 0.
    func placements(for midi: Int) -> [Placement] {
        var result: [Placement] = []
        result.reserveCapacity(strings.count)
        for (index, open) in strings.enumerated() {
            let fret = midi - (open.midi + capo)
            if fret >= 0, fret <= relativeMaxFret {
                result.append(Placement(string: index, fret: fret))
            }
        }
        return result
    }

    func isPlayable(_ midi: Int) -> Bool {
        !placements(for: midi).isEmpty
    }

    /// Converts a `(string, fret)` pair to the row index used by tab renderers.
    func displayRow(forString string: Int) -> Int {
        stringCount - 1 - string
    }
}

struct Placement: Hashable, Sendable {
    /// 0 = lowest-pitched string.
    var string: Int
    /// Fret measured from the capo; 0 is the capo itself.
    var fret: Int
}

/// A note that has been assigned a string and fret.
struct ArrangedNote: Hashable, Identifiable, Sendable {
    let id: Int
    var start: Double
    var end: Double
    /// Sounding MIDI pitch, after any upward transpose.
    var midi: Int
    /// 0 = lowest-pitched string.
    var string: Int
    /// Fret measured from the capo.
    var fret: Int
    var velocity: Double
}
