import Foundation

/// A barre across a contiguous run of strings, measured from the capo.
struct ChordBarre: Hashable, Sendable {
    let fret: Int
    let firstString: Int
    let lastString: Int
}

/// A six-string chord grip. Frets are measured from the capo: `0` is the capo
/// (or the nut when there is no capo), `nil` is a muted string.
struct ChordDiagram: Identifiable, Hashable, Sendable {
    /// Chord symbols are unique within a document, so the name is a stable id.
    let id: String
    let name: String
    let capo: Int
    /// Low string to high string.
    let frets: [Int?]
    /// The first fret in the displayed window. `1` means the nut/capo is shown.
    let baseFret: Int
    /// Only shapes that actually use a barre carry one; repeated frets alone do
    /// not make a barre chord.
    let barre: ChordBarre?

    var highestFret: Int {
        frets.compactMap { $0 }.max() ?? 0
    }

    /// A capo is visible when the grip's barre starts at the capo rather than
    /// further up the neck.
    var showsCapoBar: Bool {
        capo > 0 && barre?.fret == 0
    }

    var accessibilityLabel: String {
        let capoText = capo > 0 ? ", capo \(capo)" : ""
        let positions = frets.enumerated().map { entry -> String in
            let string = ["low E", "A", "D", "G", "B", "high e"][entry.offset]
            guard let fret = entry.element else { return "\(string) muted" }
            if fret == 0 { return capo > 0 ? "\(string) at capo" : "\(string) open" }
            return "\(string) fret \(fret)"
        }
        return "\(name) chord\(capoText). " + positions.joined(separator: ", ")
    }
}

/// Builds chord diagrams for the labels the transcription already estimated.
/// Open shapes are used only with no capo; above a capo the builder falls back
/// to moveable E- and A-root shapes, so the diagram never asks for an open note
/// that the capo has raised.
enum ChordDiagramBuilder {
    private struct Shape {
        let rootString: Int
        let rootMidi: Int
        let frets: [Int?]
    }

    private struct Root {
        let name: String
        let pitchClass: Int
    }

    private static let roots: [Root] = [
        Root(name: "C#", pitchClass: 1),
        Root(name: "D#", pitchClass: 3),
        Root(name: "F#", pitchClass: 6),
        Root(name: "G#", pitchClass: 8),
        Root(name: "A#", pitchClass: 10),
        Root(name: "C", pitchClass: 0),
        Root(name: "D", pitchClass: 2),
        Root(name: "E", pitchClass: 4),
        Root(name: "F", pitchClass: 5),
        Root(name: "G", pitchClass: 7),
        Root(name: "A", pitchClass: 9),
        Root(name: "B", pitchClass: 11),
    ]

    /// Familiar open-position grips for the no-capo case. The moveable shapes
    /// below cover everything else.
    private static let openShapes: [String: [Int?]] = [
        "C": [nil, 3, 2, 0, 1, 0],
        "D": [nil, nil, 0, 2, 3, 2],
        "E": [0, 2, 2, 1, 0, 0],
        "F": [1, 3, 3, 2, 1, 1],
        "G": [3, 2, 0, 0, 0, 3],
        "A": [nil, 0, 2, 2, 2, 0],
        "B": [nil, 2, 4, 4, 4, 2],
        "Am": [nil, 0, 2, 2, 1, 0],
        "Dm": [nil, nil, 0, 2, 3, 1],
        "Em": [0, 2, 2, 0, 0, 0],
        "A7": [nil, 0, 2, 0, 2, 0],
        "B7": [nil, 2, 1, 2, 0, 2],
        "C7": [nil, 3, 2, 3, 1, 0],
        "D7": [nil, nil, 0, 2, 1, 2],
        "E7": [0, 2, 0, 1, 0, 0],
        "G7": [3, 2, 0, 0, 0, 1],
        "Am7": [nil, 0, 2, 0, 1, 0],
        "Dm7": [nil, nil, 0, 2, 1, 1],
        "Em7": [0, 2, 0, 0, 0, 0],
        "Cmaj7": [nil, 3, 2, 0, 0, 0],
        "Dmaj7": [nil, nil, 0, 2, 2, 2],
        "Fmaj7": [nil, nil, 3, 2, 1, 0],
        "Gmaj7": [3, 2, 0, 0, 0, 2],
        "Amaj7": [nil, 0, 2, 1, 2, 0],
    ]

    /// The two open grips that are real barre chords. Repeated fret numbers in
    /// other open shapes (C, G, Am) are not barres and must not be drawn as one.
    private static let openBarres: [String: ChordBarre] = [
        "F": ChordBarre(fret: 1, firstString: 0, lastString: 5),
        "B": ChordBarre(fret: 2, firstString: 1, lastString: 5),
    ]

    /// Two moveable grips per quality. The E-root shape starts on the low E
    /// string; the A-root shape leaves the low E muted.
    private static let shapes: [String: [Shape]] = [
        "": [
            Shape(rootString: 0, rootMidi: 40, frets: [0, 2, 2, 1, 0, 0]),
            Shape(rootString: 1, rootMidi: 45, frets: [nil, 0, 2, 2, 2, 0]),
        ],
        "m": [
            Shape(rootString: 0, rootMidi: 40, frets: [0, 2, 2, 0, 0, 0]),
            Shape(rootString: 1, rootMidi: 45, frets: [nil, 0, 2, 2, 1, 0]),
        ],
        "7": [
            Shape(rootString: 0, rootMidi: 40, frets: [0, 2, 0, 1, 0, 0]),
            Shape(rootString: 1, rootMidi: 45, frets: [nil, 0, 2, 0, 2, 0]),
        ],
        "m7": [
            Shape(rootString: 0, rootMidi: 40, frets: [0, 2, 0, 0, 0, 0]),
            Shape(rootString: 1, rootMidi: 45, frets: [nil, 0, 2, 0, 1, 0]),
        ],
        "maj7": [
            Shape(rootString: 0, rootMidi: 40, frets: [0, 2, 1, 1, 0, 0]),
            Shape(rootString: 1, rootMidi: 45, frets: [nil, 0, 2, 1, 2, 0]),
        ],
    ]

    /// One diagram per distinct chord symbol, in the order the symbols first
    /// appear in the tab.
    static func diagrams(for labels: [String], capo: Int, maxFret: Int) -> [ChordDiagram] {
        var seen = Set<String>()
        var result: [ChordDiagram] = []
        for label in labels {
            guard let diagram = diagram(for: label, capo: capo, maxFret: maxFret),
                  seen.insert(diagram.name).inserted else { continue }
            result.append(diagram)
        }
        return result
    }

    static func diagram(for label: String, capo: Int, maxFret: Int) -> ChordDiagram? {
        let normalizedCapo = max(0, capo)
        if normalizedCapo == 0, let frets = openShapes[label] {
            return makeDiagram(
                name: label,
                frets: frets,
                capo: 0,
                barre: openBarres[label]
            )
        }

        guard let root = roots.first(where: { label.hasPrefix($0.name) }) else { return nil }
        let suffix = String(label.dropFirst(root.name.count))
        guard let candidates = shapes[suffix] else { return nil }

        var best: (
            frets: [Int?],
            highest: Int,
            fits: Bool,
            position: Int,
            rootString: Int
        )?
        for shape in candidates {
            let position = normalized(
                root.pitchClass - (shape.rootMidi % 12) - normalizedCapo
            )
            let frets: [Int?] = shape.frets.map { fret in
                fret.map { $0 + position }
            }
            let highest = frets.compactMap { $0 }.max() ?? 0
            let fits = normalizedCapo + highest <= maxFret
            if let current = best {
                if (fits && !current.fits)
                    || (fits == current.fits && highest < current.highest)
                    || (fits == current.fits && highest == current.highest
                        && shape.rootString < current.rootString) {
                    best = (frets, highest, fits, position, shape.rootString)
                }
            } else {
                best = (frets, highest, fits, position, shape.rootString)
            }
        }

        guard let chosen = best, chosen.fits else { return nil }
        return makeDiagram(
            name: label,
            frets: chosen.frets,
            capo: normalizedCapo,
            barre: ChordBarre(
                fret: chosen.position,
                firstString: chosen.rootString == 0 ? 0 : 1,
                lastString: 5
            )
        )
    }

    private static func makeDiagram(
        name: String,
        frets: [Int?],
        capo: Int,
        barre: ChordBarre?
    ) -> ChordDiagram {
        let positive = frets.compactMap { $0 }.filter { $0 > 0 }
        let baseFret = positive.min().map { $0 <= 4 ? 1 : $0 } ?? 1
        return ChordDiagram(
            id: name,
            name: name,
            capo: capo,
            frets: frets,
            baseFret: baseFret,
            barre: barre
        )
    }

    private static func normalized(_ value: Int) -> Int {
        let remainder = value % 12
        return remainder < 0 ? remainder + 12 : remainder
    }
}
