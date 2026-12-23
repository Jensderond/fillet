import FilletAgent
import FilletCore
import SwiftUI

/// One fin under an overhang with its parts named, for someone who meets the words tooth, gap and
/// foot for the first time. Drawn like the viewport shows it, in the same greens and greys, but with
/// the small things large: a real tooth is a fifth of a millimetre high.
struct FinDrawing: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in draw(in: &context, size) }
            .frame(height: 120)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
            // Its names sit at fixed places, so they stop growing before they meet.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityElement()
            .accessibilityLabel("A fin stands on its foot on the bed. Teeth on its top edge bridge the gap to the part.")
    }

    // MARK: Drawing

    /// A point in the drawing's own millimetres: x along the fin, y across it (away from the
    /// viewer), z up, seen from a little above.
    private struct Point { var x, y, z: Double }

    private static let length = 58.0, thickness = 2.6, height = 19.0, foot = 10.0, gap = 5.0
    private static let teeth = [4.0, 26.5, 49.0], tooth = 5.0
    /// Points a millimetre of the drawing takes.
    private static let scale = 2.6

    private func draw(in context: inout GraphicsContext, _ size: CGSize) {
        let l = Self.length, t = Self.thickness, h = Self.height, w = Self.foot, g = Self.gap, scale = Self.scale
        // The fin's front bottom corner. The names take the room on the right.
        let origin = CGPoint(x: (size.width - l * scale - 62) / 2, y: size.height - 18)
        func at(_ p: Point) -> CGPoint {
            CGPoint(x: origin.x + (p.x + p.y * 0.55) * scale, y: origin.y - (p.z + p.y * 0.42) * scale)
        }
        let ink = Theme.ink.opacity(colorScheme == .dark ? 0.5 : 0.75)
        func box(_ a: Point, _ b: Point, _ color: Color) {
            func face(_ corners: [Point], shade: Double) {
                var path = Path()
                path.addLines(corners.map(at))
                path.closeSubpath()
                context.fill(path, with: .color(color))
                context.fill(path, with: .color(.black.opacity(shade)))
                context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            }
            face([Point(x: a.x, y: a.y, z: b.z), Point(x: b.x, y: a.y, z: b.z), Point(x: b.x, y: b.y, z: b.z), Point(x: a.x, y: b.y, z: b.z)], shade: 0)
            face([Point(x: b.x, y: a.y, z: a.z), Point(x: b.x, y: b.y, z: a.z), Point(x: b.x, y: b.y, z: b.z), Point(x: b.x, y: a.y, z: b.z)], shade: 0.24)
            face([Point(x: a.x, y: a.y, z: a.z), Point(x: b.x, y: a.y, z: a.z), Point(x: b.x, y: a.y, z: b.z), Point(x: a.x, y: a.y, z: b.z)], shade: 0.1)
        }
        let green = Color(bodyHex: EvaluatedBody.supportColor) ?? Theme.supports, grey = Color(hex: 0xBAC3D3)  // the viewport's own

        // The bed, a line to stand on.
        var bed = Path()
        bed.move(to: CGPoint(x: Theme.Space.m, y: origin.y + 5))
        bed.addLine(to: CGPoint(x: size.width - Theme.Space.m, y: origin.y + 5))
        context.stroke(bed, with: .color(Theme.hairlineStrong), lineWidth: 1)

        box(Point(x: 0, y: -(w - t) / 2, z: 0), Point(x: l, y: (w + t) / 2, z: 2), green)
        box(Point(x: 0, y: 0, z: 2), Point(x: l, y: t, z: h), green)
        for x in Self.teeth { box(Point(x: x, y: 0, z: h), Point(x: x + Self.tooth, y: t, z: h + g), green) }
        box(Point(x: -3, y: -1, z: h + g), Point(x: l, y: t + 7, z: h + g + 7), grey)

        // The two big ones carry their names, dark on light in either appearance.
        func inside(_ text: String, _ p: Point) {
            context.draw(Text(text).font(Theme.label.weight(.semibold)).foregroundStyle(Color(hex: 0x1D2B45)), at: at(p))
        }
        inside("Part", Point(x: l / 2, y: -1, z: h + g + 3.5))
        inside("Fin", Point(x: l / 2, y: 0, z: h / 2 + 1))

        // The small ones have a line to them.
        let column = at(Point(x: l, y: t + 7, z: 0)).x + 16
        func outside(_ text: String, height y: Double, to p: Point) {
            let end = at(p)
            var line = Path()
            line.move(to: CGPoint(x: column - 4, y: y)); line.addLine(to: end)
            context.stroke(line, with: .color(Theme.inkSecondary), lineWidth: 1)
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2, y: end.y - 2, width: 4, height: 4)), with: .color(Theme.ink))
            context.draw(Text(text).font(Theme.label).foregroundStyle(Theme.ink), at: CGPoint(x: column, y: y), anchor: .leading)
        }
        let middle = at(Point(x: 0, y: 0, z: h + g / 2)).y
        outside("Gap", height: middle - 8, to: Point(x: 42, y: 0, z: h + g / 2 + 0.8))
        outside("Tooth", height: middle + 9, to: Point(x: 51.5, y: 0, z: h + g / 2 - 0.8))
        outside("Foot", height: origin.y - 6, to: Point(x: l, y: -1, z: 1))
    }
}

#if DEBUG
#Preview { FinDrawing().padding().frame(width: 320) }
#endif
