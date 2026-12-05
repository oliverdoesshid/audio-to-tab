import Foundation

/// A guitar neck: open-string pitches plus the highest fret we allow.
struct Fretboard: Hashable, Sendable {
    struct OpenString: Hashable, Sendable {
        var name: String
        var midi: Int
    }

    /// Ordered from lowest to highest pitch (index 0 is the 6th string).
    var strings: [OpenString]
    var maxFret: Int

    static func standard(maxFret: Int = 17) -> Fretboard {
        Fretboard(
            strings: [
                OpenString(name: "E", midi: 40),   // 6th, low E
                OpenString(name: "A", midi: 45),
                OpenString(name: "D", midi: 50),
                OpenString(name: "G", midi: 55),
                OpenString(name: "B", midi: 59),
                OpenString(name: "e", midi: 64)    // 1st, high E
            ],
            maxFret: maxFret
        )
    }

    var stringCount: Int { strings.count }

    /// Labels as they appear on tab paper: highest string on the top line.
    var displayLabels: [String] { strings.reversed().map(\.name) }

    var tuningDescription: String {
        strings.map(\.name).joined(separator: " ")
    }

    /// Every (string, fret) that produces `midi` on this neck.
    func placements(for midi: Int) -> [Placement] {
        var result: [Placement] = []
        result.reserveCapacity(strings.count)
        for (index, open) in strings.enumerated() {
            let fret = midi - open.midi
            if fret >= 0, fret <= maxFret {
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
    var fret: Int
}

/// A note that has been assigned a string and fret.
struct ArrangedNote: Hashable, Identifiable, Sendable {
    let id: Int
    var start: Double
    var end: Double
    var midi: Int
    /// 0 = lowest-pitched string.
    var string: Int
    var fret: Int
    var velocity: Double
}
