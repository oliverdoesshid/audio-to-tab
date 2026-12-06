import Foundation

/// Renders arranged notes onto a character grid the way tab paper is laid out:
/// one line per string, highest string on top, `|` every bar, frets at their
/// column.
///
/// Column width comes from the song itself — the median gap between distinct
/// onsets, clamped to a readable range. There is still no beat tracking, so bars
/// are uniform and won't land on the real downbeats, but a slow ballad is no
/// longer squeezed and a fast run no longer collides.
enum TabRenderer {
    static let columnsPerBar = 16
    /// Two bars keeps a system inside a phone's width at a legible font size.
    static let barsPerSystem = 2

    /// Onsets closer together than this are one musical event, so it is also the
    /// narrowest a column can be. It matches the arranger's default chord
    /// tolerance, so a strummed chord contributes one gap rather than four.
    static let onsetMergeTolerance = 0.06
    /// Sparse ballads stop stretching past this, so a bar stays readable.
    static let maximumColumnDuration = 0.5
    static let defaultColumnDuration = 0.125
    /// A note that lands on top of another is nudged at most this many columns
    /// right before it is dropped.
    private static let maximumNudge = 4

    /// Width of one column, taken from the song's own spacing: the median gap
    /// between distinct onsets, so the notes of a chord count as one. A clip with
    /// a single onset has no gap to measure and keeps the default sixteenth.
    static func columnDuration(for notes: [ArrangedNote]) -> Double {
        var distinct: [Double] = []
        for onset in notes.map(\.start).sorted() {
            if let last = distinct.last, onset - last <= onsetMergeTolerance { continue }
            distinct.append(onset)
        }
        guard distinct.count > 1 else { return defaultColumnDuration }

        let gaps = zip(distinct, distinct.dropFirst()).map { $0.1 - $0.0 }.sorted()
        let middle = gaps.count / 2
        let median = gaps.count.isMultiple(of: 2)
            ? (gaps[middle - 1] + gaps[middle]) / 2
            : gaps[middle]
        return min(maximumColumnDuration, max(onsetMergeTolerance, median))
    }

    static func render(
        notes: [ArrangedNote],
        chords: [String],
        fretboard: Fretboard,
        barCount: Int,
        columnDuration: Double
    ) -> [TabSystem] {
        let rowCount = fretboard.stringCount
        let bars = max(1, barCount)
        let totalColumns = bars * columnsPerBar
        let secondsPerBar = columnDuration * Double(columnsPerBar)

        var grid = [[Character]](
            repeating: [Character](repeating: "-", count: totalColumns),
            count: rowCount
        )

        for note in notes.sorted(by: { $0.start == $1.start ? $0.string < $1.string : $0.start < $1.start }) {
            let row = fretboard.displayRow(forString: note.string)
            guard row >= 0, row < rowCount else { continue }

            let digits = Array(String(note.fret))
            guard digits.count <= totalColumns else { continue }

            let limit = totalColumns - digits.count
            let column = min(max(Int((note.start / columnDuration).rounded()), 0), limit)

            // Nudge right on a collision so neighbouring notes stay readable.
            var placement = column
            let stop = min(limit, column + maximumNudge)
            while placement < stop, !isFree(grid[row], at: placement, width: digits.count) {
                placement += 1
            }
            guard isFree(grid[row], at: placement, width: digits.count) else { continue }

            for (offset, digit) in digits.enumerated() {
                grid[row][placement + offset] = digit
            }
        }

        let labels = fretboard.displayLabels
        let labelWidth = labels.map(\.count).max() ?? 1
        let systemCount = (bars + barsPerSystem - 1) / barsPerSystem

        var systems: [TabSystem] = []
        systems.reserveCapacity(systemCount)

        for systemIndex in 0..<systemCount {
            let firstBar = systemIndex * barsPerSystem
            let lastBar = min(bars, firstBar + barsPerSystem)
            guard lastBar > firstBar else { break }

            var lines: [String] = []
            lines.reserveCapacity(rowCount)

            for row in 0..<rowCount {
                var line = padded(labels[row], to: labelWidth) + "|"
                for bar in firstBar..<lastBar {
                    let start = bar * columnsPerBar
                    line += String(grid[row][start..<(start + columnsPerBar)])
                    line.append("|")
                }
                lines.append(line)
            }

            var chordLine = String(repeating: " ", count: labelWidth) + "|"
            for bar in firstBar..<lastBar {
                let label = chords.indices.contains(bar) ? chords[bar] : ""
                chordLine += padded(label, to: columnsPerBar)
                chordLine += "|"
            }

            systems.append(TabSystem(
                id: systemIndex,
                lines: lines,
                chordLine: chordLine,
                startTime: Double(firstBar) * secondsPerBar,
                endTime: Double(lastBar) * secondsPerBar
            ))
        }

        return systems
    }

    private static func isFree(_ row: [Character], at column: Int, width: Int) -> Bool {
        guard column >= 0, width > 0, column + width <= row.count else { return false }
        return row[column..<(column + width)].allSatisfy { $0 == "-" }
    }

    private static func padded(_ text: String, to width: Int) -> String {
        if text.count >= width { return String(text.prefix(width)) }
        return text + String(repeating: " ", count: width - text.count)
    }
}
