import FilletAgent
import FilletCore
import SwiftUI

/// How braces come off: the drawing, and the same in words with its numbers. In the panel of their step, and in the
/// print check, for whoever stands there with the print in hand.
struct BracesOff: View {
    let ways: WaysOff

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            BraceDrawing(snaps: ways.snaps, oneSided: ways.oneSided)
            ForEach(ways.steps) { step in
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Image(systemName: symbol(step.mark)).foregroundStyle(step.mark == .not ? Theme.dangerInk : Theme.inkSecondary).accessibilityHidden(true)
                    Text(step.text).foregroundStyle(step.mark == .not ? Theme.ink : Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(Theme.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .automationFrame("braces-off")
    }

    private func symbol(_ mark: WaysOff.Step.Mark) -> String {
        switch mark {
        case .first: "1.circle.fill"
        case .second: "2.circle.fill"
        case .only: "arrow.left.and.right"
        case .not: "xmark.circle.fill"
        }
    }
}

/// A thin part between its braces, with how they come off: first the frame breaks at the thin spots in its ends,
/// then each brace is pushed sideways near its top. Not straight off. In the viewport's greens and greys, like
/// ``FinDrawing``.
struct BraceDrawing: View {
    /// The frame goes around the part's ends, with thin spots that snap. Without, its two sides stand apart.
    var snaps = true
    /// There are none behind the part.
    var oneSided = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in draw(in: &context, size) }
            .frame(height: 160)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.raised.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.hairline))
            // Its names sit at fixed places, so they stop growing before they meet.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityElement()
            .accessibilityLabel("Braces stand on \(oneSided ? "one side" : "both sides") of the part, tied together on the bed. \(snaps ? "First their frame breaks at its thin spots, then each" : "Each") brace is pushed sideways near its top. An arrow straight away from the part is crossed out.")
    }

    /// In the drawing's own millimetres: x along the part, y across it (away from the viewer), z up.
    private struct Point { var x, y, z: Double }

    /// The part's length, half its thickness and its height; where the braces stand, how far out they reach,
    /// how high and how thick they are; how high the frame's rails are and how far its ends are off the part.
    private static let length = 62.0, half = 3.5, height = 43.0
    private static let braces = [11.0, 44], reach = 23.0, top = 27.0, plate = 2.4, rail = 4.0, end = 7.0
    private static let scale = 2.1

    private func draw(in context: inout GraphicsContext, _ size: CGSize) {
        let (length, half, height, reach, top, plate, rail) = (Self.length, Self.half, Self.height, Self.reach, Self.top, Self.plate, Self.rail)
        let scale = Self.scale, dark = Color(hex: 0x1D2B45)
        // Left of the middle, as the ends' name takes room on the right.
        let origin = CGPoint(x: (size.width - (length + 28) * scale) / 2 + 12, y: size.height - 52)
        func at(_ p: Point) -> CGPoint { CGPoint(x: origin.x + (p.x + p.y * 0.45) * scale, y: origin.y - (p.z + p.y * 0.3) * scale) }
        let ink = Theme.ink.opacity(colorScheme == .dark ? 0.5 : 0.75)
        func face(_ corners: [Point], _ color: Color, shade: Double) {
            var path = Path()
            path.addLines(corners.map(at))
            path.closeSubpath()
            context.fill(path, with: .color(color))
            context.fill(path, with: .color(.black.opacity(shade)))
            context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
        }
        func box(_ a: Point, _ b: Point, _ color: Color) {
            face([Point(x: a.x, y: a.y, z: b.z), Point(x: b.x, y: a.y, z: b.z), Point(x: b.x, y: b.y, z: b.z), Point(x: a.x, y: b.y, z: b.z)], color, shade: 0)
            face([Point(x: b.x, y: a.y, z: a.z), Point(x: b.x, y: b.y, z: a.z), Point(x: b.x, y: b.y, z: b.z), Point(x: b.x, y: a.y, z: b.z)], color, shade: 0.24)
            face([Point(x: a.x, y: a.y, z: a.z), Point(x: b.x, y: a.y, z: a.z), Point(x: b.x, y: a.y, z: b.z), Point(x: a.x, y: a.y, z: b.z)], color, shade: 0.1)
        }
        let green = Color(bodyHex: EvaluatedBody.supportColor) ?? Theme.supports, grey = Color(hex: 0xBAC3D3)  // the viewport's own
        /// A plate leaning on the part, in front of it (-1) or behind it (1).
        func brace(_ side: Double, x: Double) {
            let near = side * (half + 0.8), tip = side * (half + 3.2), foot = side * reach
            func outline(_ x: Double) -> [Point] {
                [Point(x: x, y: near, z: 0), Point(x: x, y: foot, z: 0), Point(x: x, y: foot, z: rail), Point(x: x, y: tip, z: top), Point(x: x, y: near, z: top)]
            }
            let left = outline(x), right = outline(x + plate)
            if side < 0 { face([left[2], right[2], right[3], left[3]], green, shade: 0.05) }
            face([left[3], right[3], right[4], left[4]], green, shade: 0)
            face(right, green, shade: 0.2)
        }
        /// An end of the frame, with its thin spot in the middle.
        func frameEnd(x: Double) {
            box(Point(x: x, y: 2, z: 0), Point(x: x + plate, y: reach, z: rail), green)
            box(Point(x: x + 0.6, y: -2, z: 0), Point(x: x + plate - 0.6, y: 2, z: 1.2), green)
            box(Point(x: x, y: -reach, z: 0), Point(x: x + plate, y: -2, z: rail), green)
        }

        // From the back to the front, and from left to right.
        let left = -Self.end - plate, right = length + Self.end
        if !oneSided {
            box(Point(x: left, y: reach, z: 0), Point(x: right + plate, y: reach + plate, z: rail), green)
            for x in Self.braces { brace(1, x: x) }
        }
        if snaps { frameEnd(x: left) }
        box(Point(x: 0, y: -half, z: 0), Point(x: length, y: half, z: height), grey)
        for x in Self.braces { brace(-1, x: x) }
        if snaps { frameEnd(x: right) }
        box(Point(x: left, y: -reach - plate, z: 0), Point(x: right + plate, y: -reach, z: rail), green)

        // The way off, in the order it goes.
        func arrow(from: CGPoint, to: CGPoint, _ color: Color) {
            let length = hypot(to.x - from.x, to.y - from.y), way = CGVector(dx: (to.x - from.x) / length, dy: (to.y - from.y) / length)
            func barb(_ side: CGFloat) -> CGPoint { CGPoint(x: to.x - way.dx * 6 - way.dy * side, y: to.y - way.dy * 6 + way.dx * side) }
            var line = Path()
            line.move(to: from); line.addLine(to: to)
            line.move(to: barb(-5)); line.addLine(to: to)
            line.addLine(to: barb(5))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        func name(_ text: String, _ place: CGPoint, _ color: Color, anchor: UnitPoint) {
            context.draw(Text(text).font(Theme.label.weight(.semibold)).foregroundStyle(color), at: place, anchor: anchor)
        }
        name("Part", at(Point(x: length / 2, y: -half, z: height - 5)), dark, anchor: .center)
        for x in Self.braces {
            let from = at(Point(x: x + plate + 1, y: -half - 3.5, z: top * 0.78))
            arrow(from: from, to: CGPoint(x: from.x + 26, y: from.y), dark)
            if x == Self.braces.first { name(snaps ? "2  Push" : "Push", CGPoint(x: from.x + 7, y: from.y + 13), dark, anchor: .leading) }
        }
        for (x, way) in snaps ? [(left, -1.0), (right + plate, 1)] : [] {
            let from = at(Point(x: x + way * 1.5, y: 0, z: 1.5)), to = CGPoint(x: from.x + way * 18, y: from.y)
            arrow(from: from, to: to, Theme.ink)
            if way > 0 { name("1  Snap", CGPoint(x: to.x - 8, y: to.y + 14), Theme.ink, anchor: .center) }
        }
        // And the way everybody tries first: straight off.
        let from = at(Point(x: 30, y: -reach - plate, z: rail / 2)), to = at(Point(x: 30, y: -reach - plate - 34, z: rail / 2))
        arrow(from: from, to: to, Theme.ink)
        let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
        var cross = Path()
        for side in [-1.0, 1] {
            cross.move(to: CGPoint(x: middle.x - 6, y: middle.y - 6 * side))
            cross.addLine(to: CGPoint(x: middle.x + 6, y: middle.y + 6 * side))
        }
        context.stroke(cross, with: .color(Theme.dangerInk), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        name("Don't pull", CGPoint(x: middle.x + 14, y: middle.y + 5), Theme.dangerInk, anchor: .leading)
    }
}

#if DEBUG
#Preview { VStack { BraceDrawing(); BraceDrawing(snaps: false, oneSided: true) }.padding().frame(width: 320) }
#endif
