import SwiftUI

/// A compact chord grid. Strings run low E on the left to high e on the right,
/// and every fret is relative to the capo.
struct ChordDiagramView: View {
    let diagram: ChordDiagram

    private let stringCount = 6
    private let visibleFrets = 5

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Text(diagram.name)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if diagram.capo > 0 {
                    Text("capo \(diagram.capo)")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(in: &context, size: size)
                }
                .frame(height: 94)

                if diagram.baseFret > 1 {
                    Text("\(diagram.baseFret)fr")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                        .padding(.top, 2)
                }
            }
        }
        .padding(8)
        .frame(width: 92)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(diagram.accessibilityLabel))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let left: CGFloat = 10
        let right = size.width - 8
        let top: CGFloat = 14
        let bottom = size.height - 5
        let stringGap = (right - left) / CGFloat(stringCount - 1)
        let fretGap = (bottom - top) / CGFloat(visibleFrets)
        let color = Color.secondary

        // Frets.
        for fret in 0...visibleFrets {
            let y = top + CGFloat(fret) * fretGap
            var path = Path()
            path.move(to: CGPoint(x: left, y: y))
            path.addLine(to: CGPoint(x: right, y: y))
            context.stroke(
                path,
                with: .color(color.opacity(fret == 0 ? 0.75 : 0.45)),
                lineWidth: fret == 0 ? 1.4 : 0.7
            )
        }

        // Strings.
        for string in 0..<stringCount {
            let x = left + CGFloat(string) * stringGap
            var path = Path()
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: bottom))
            context.stroke(path, with: .color(color.opacity(0.55)), lineWidth: 0.8)
        }

        let capoY = top
        if diagram.showsCapoBar {
            let rect = CGRect(x: left - 2, y: capoY - 2, width: right - left + 4, height: 4)
            context.fill(
                Path(roundedRect: rect, cornerRadius: 2),
                with: .color(Color.accentColor)
            )
        }

        // A real barre is supplied by the shape model. Repeated fret numbers
        // alone (open G, open Am) are separate fingertips, not a barre.
        if let barre = diagram.barre, barre.fret > 0 {
            let y = top + (CGFloat(barre.fret - diagram.baseFret) + 0.5) * fretGap
            let rect = CGRect(
                x: left + CGFloat(barre.firstString) * stringGap - 3,
                y: y - 3,
                width: CGFloat(barre.lastString - barre.firstString) * stringGap + 6,
                height: 6
            )
            context.fill(
                Path(roundedRect: rect, cornerRadius: 3),
                with: .color(Color.accentColor)
            )
        }

        for (string, fret) in diagram.frets.enumerated() {
            let x = left + CGFloat(string) * stringGap
            switch fret {
            case .none:
                var path = Path()
                path.move(to: CGPoint(x: x - 3, y: top - 10))
                path.addLine(to: CGPoint(x: x + 3, y: top - 4))
                path.move(to: CGPoint(x: x + 3, y: top - 10))
                path.addLine(to: CGPoint(x: x - 3, y: top - 4))
                context.stroke(path, with: .color(color), lineWidth: 1.1)

            case .some(let fret) where fret == 0 && diagram.capo == 0:
                let rect = CGRect(x: x - 3, y: top - 10, width: 6, height: 6)
                context.stroke(
                    Path(ellipseIn: rect),
                    with: .color(color),
                    lineWidth: 1.1
                )

            case .some(let fret) where fret == 0:
                // Relative fret 0 is clamped by the capo. The capo bar already
                // marks it; an open-string circle would be the wrong symbol.
                break

            case .some(let fret):
                let y = top + (CGFloat(fret - diagram.baseFret) + 0.5) * fretGap
                let rect = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                context.fill(Path(ellipseIn: rect), with: .color(Color.accentColor))
            }
        }
    }
}
