import Foundation
import simd

/// Something in the way of braces, upright from one height to another: a fin, its foot, a rib.
struct BraceObstacle: Hashable, Sendable {
    /// Seen from above, convex.
    var corners: [SIMD2<Double>]
    var low, high: Double
}

/// How far a texture stands out of a face at most, and how far it goes in, in mm.
struct Relief: Hashable, Sendable {
    var out = 0.0, sunk = 0.0

    init() {}

    /// Of one repeat of a pattern, looked at in a grid. The pattern's own `amplitude` doesn't say which way it goes.
    init(_ pattern: any TexturePattern) {
        let count = 48
        for i in 0..<count {
            for j in 0..<count {
                let height = pattern.height(at: SIMD2((Double(i) + 0.5) / Double(count), (Double(j) + 0.5) / Double(count)) * pattern.cell)
                (out, sunk) = (Swift.max(out, height), Swift.max(sunk, -height))
            }
        }
    }

    static func max(_ a: Relief, _ b: Relief) -> Relief {
        var most = a
        (most.out, most.sunk) = (Swift.max(a.out, b.out), Swift.max(a.sunk, b.sunk))
        return most
    }
}

/// A place on a part's side for a brace: how its inner edge runs along the part and where its teeth go.
///
/// The edge stays outside everything of the part in the brace's strip, at every height, all the way out. So
/// a brace can always be moved straight out, whatever shape the part has. Where the part steps back the
/// edge follows at 45° at most, so it prints without anything below it.
struct BraceStand: Sendable {
    /// Outwards from the part.
    var line: FinLine
    /// Distance along the line per ``step`` of height, from the bed up to ``top``.
    var inner: [Double]
    /// The part's surface there, how far a tooth goes, and the triangle it is on.
    private var face: [Double]
    private var tip: [Double]
    /// How far a texture stands out and goes in there.
    private var relief: [Relief]
    private var triangles: [Int32]
    /// Middles of the teeth, from the top down.
    var teeth: [Double]
    /// How far out something else stands, less the room to keep; infinite when nothing does.
    var limit: [Double]
    /// Gets nearly halfway up at least to where it should.
    let isHigh: Bool
    /// It is low because the part's own foot keeps it away from what is higher.
    let isBehindFoot: Bool
    /// Where a tooth may have its lower end, per ``step``.
    private var fits: [Bool]
    /// Nothing of the part is right beside its upper half on one side at least, so someone can push it that
    /// way to loosen it.
    var isRoomy = true

    static let step = 0.1
    /// The most a tooth sticks out of the edge: further it would hang.
    private static let longestTooth = SupportsReport.Bracing.Reason.mostRelief + BraceForm.gap
    /// The deepest hollows of a texture it reaches into. There it hangs from both ends.
    private static let deepestHollow = SupportsReport.Bracing.Reason.deepestHollow

    /// Its height above the bed.
    var top: Double { Double(inner.count - 1) * Self.step }
    /// Where its foot starts.
    var root: Double { inner[0] }

    /// The place a brace may reach up to `highest`. Throws where it can't lean on anything: because there is
    /// nothing, or because the part's own foot keeps it away. It may be a low one, see ``isHigh``.
    /// - Parameters:
    ///   - part: per body of the columns, whether it is one of the part's. The others are in the way.
    ///   - relief: of a texture at a triangle. The plate keeps its gap from the highest of it, and its teeth reach
    ///     through to the lowest.
    init(_ line: FinLine, highest: Double, columns: SolidColumns, bed: Double, part: [Bool],
         relief: (SolidColumns.Triangle) -> Relief) throws(SupportsReport.Bracing.Reason) {
        let half = BraceForm.thickness / 2, gap = BraceForm.gap, step = Self.step
        // A bit further up, for what the edge has to keep off there.
        let margin = Int(gap / step) + 1, count = Int((highest / step).rounded(.down)) + 1 + margin
        guard count > margin + 1 else { throw .noSide }
        self.line = line

        /// The outermost surface in the plate's strip with its gaps, and in that of the plate alone.
        var outer = [Double](repeating: -.infinity, count: count), face = outer
        /// The outermost of what is as low as a squashed first layer, and as near as that reaches.
        var lowest = -Double.infinity
        /// The same surface at both sides of a tooth.
        var flanks = [outer, outer]
        var reliefs = [Relief](repeating: Relief(), count: count)
        /// How squarely the plate faces it.
        var square = [Double](repeating: 0, count: count), on = [Int32](repeating: -1, count: count)
        /// The part's outermost surface where a plate goes when someone pushes it to its left or right.
        var pushed = [outer, outer]
        /// Pieces of what else stands there, seen from the side: right behind it, and beside its upper half.
        var beside: [(corners: [SIMD3<Double>], leaves: Bool, isBeside: Bool)] = []
        let ends = [SIMD2(columns.low.x, columns.low.y), SIMD2(columns.high.x, columns.low.y), SIMD2(columns.low.x, columns.high.y),
                    SIMD2(columns.high.x, columns.high.y)].map { simd_dot($0, line.along) }
        let from = ends.min()! - 1, to = ends.max()! + 1, tallest = Double(count) * step

        /// Every place where an edge of a polygon passes one of the heights.
        func trace(_ corners: [SIMD3<Double>], _ body: (Int, Double) -> Void) {
            for i in corners.indices {
                var a = corners[i], b = corners[(i + 1) % corners.count]
                if a.z > b.z { swap(&a, &b) }
                let first = max(Int(((a.z - 1e-6) / step).rounded(.up)), 0), last = min(Int(((b.z + 1e-6) / step).rounded(.down)), count - 1)
                guard first <= last else { continue }
                let slope = b.z > a.z ? (b.x - a.x) / (b.z - a.z) : 0
                for k in first...last { body(k, a.x + min(max(Double(k) * step - a.z, 0), b.z - a.z) * slope) }
                if b.z == a.z { for k in first...last { body(k, b.x) } }
            }
        }
        for i in columns.trianglesNear(from: line.point(from), to: line.point(to), halfWidth: half + BraceForm.sideRoom) {
            let t = columns.triangles[Int(i)], isPart = part[Int(t.body)]
            guard t.lowest - bed < tallest else { continue }
            func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
                let q = SIMD2(p: p)
                return SIMD3(simd_dot(q, line.along), simd_dot(q, line.across) - line.offset, p.z - bed)
            }
            let corners = [local(t.a), local(t.b), local(t.c)], normal = simd_normalize(simd_cross(t.b - t.a, t.c - t.a))
            let facing = simd_dot(SIMD2(p: normal), line.along)
            if isPart {
                // As it is printed: the surface moved out by the height of its texture.
                let texture = relief(t), out = SIMD3(facing, simd_dot(SIMD2(p: normal), line.across), normal.z) * texture.out
                let printed = texture.out > 0 ? corners.map { $0 + out } : corners
                trace(SolidColumns.clipped(printed, to: half + gap)) { k, s in outer[k] = max(outer[k], s) }
                if t.lowest - bed <= BraceForm.bedHeight {
                    trace(SolidColumns.clipped(printed, to: half + BraceForm.clearance)) { k, s in if Double(k) * step <= BraceForm.bedHeight { lowest = max(lowest, s) } }
                }
                trace(SolidColumns.clipped(corners, to: half)) { k, s in
                    // On an edge the side that faces the brace counts.
                    guard s > face[k] + 1e-6 || (s > face[k] - 1e-6 && facing > square[k]) else { return }
                    (face[k], square[k], on[k], reliefs[k]) = (max(face[k], s), facing, i, texture)
                }
                for (side, t) in [half, -half].enumerated() {
                    trace(SolidColumns.clipped(corners.map { $0 - SIMD3(0, t, 0) }, to: 0.01)) { k, s in flanks[side][k] = max(flanks[side][k], s) }
                    let beside = SIMD3(0, t + (t > 0 ? 1 : -1) * BraceForm.sideRoom / 2, 0)
                    trace(SolidColumns.clipped(printed.map { $0 - beside }, to: BraceForm.sideRoom / 2)) { k, s in pushed[side][k] = max(pushed[side][k], s) }
                }
            } else {
                for (room, isBeside) in [(BraceForm.clearance, false), (BraceForm.sideRoom, true)] {
                    let near = SolidColumns.clipped(corners, to: half + room)
                    if !near.isEmpty { beside.append((near, facing > 0.05, isBeside)) }
                }
            }
        }

        // What of the part's side is worth reaching for: steep, square to the plate over all of its width,
        // and not so far behind the rest of it that the edge would run into a window.
        let slant = BraceForm.thickness * (1 / (BraceForm.squarely * BraceForm.squarely) - 1).squareRoot()
        let isSide = (0..<count).map { face[$0] > -.infinity && square[$0] >= BraceForm.squarely && min(flanks[0][$0], flanks[1][$0]) > face[$0] - slant - 0.1 }
        guard let outermost = zip(face, isSide).filter(\.1).map(\.0).max() else { throw .noSide }
        let halfway = Int(highest * 0.45 / step)
        let deepest = outermost - highest / 3
        let counts = (0..<count).map { isSide[$0] && face[$0] >= deepest }
        // The gap, all round a corner as well.
        let round = (-margin...margin).map { j in gap * (1 - min(pow(Double(j) * step / (gap + step / 2), 2), 1)).squareRoot() }
        func clear(_ k: Int) -> Double {
            (-margin...margin).reduce(-.infinity) { k + $1 >= 0 && k + $1 < count ? max($0, outer[k + $1] + round[$1 + margin]) : $0 }
        }
        var edge = (0..<count - margin).map(clear)
        // Past a window or a hollow the edge goes straight on, to what comes first above or below it.
        var below = [Double?](repeating: nil, count: edge.count), above = below, last: Double?
        for k in edge.indices { if counts[k] { last = edge[k] }; below[k] = last }
        last = nil
        for k in edge.indices.reversed() { if counts[k] { last = edge[k] }; above[k] = last }
        for k in edge.indices where !counts[k] {
            guard let fill = [below[k], above[k]].compactMap(\.self).min() else { throw .noSide }
            edge[k] = max(edge[k], fill)
        }
        // Near the bed as much room as a foot keeps.
        let low = min(Int((BraceForm.bedHeight / step).rounded()), edge.count - 1)
        let foot = lowest + BraceForm.clearance
        for k in 0...low { edge[k] = max(edge[k], foot) }
        for k in edge.indices.dropFirst() { edge[k] = max(edge[k], edge[k - 1] - step) }

        // Teeth: one as high as it goes, one near the bed, the others in between.
        let tall = Int((BraceForm.toothHeight / step).rounded()), end = Int((BraceForm.lastTooth / step).rounded())
        let touches = edge.indices.map { k in counts[k] && edge[k] - face[k] < Self.longestTooth && reliefs[k].sunk <= Self.deepestHollow }
        /// Whether a tooth fits with its lower end at a height.
        var fits = [Bool](repeating: false, count: edge.count), run = 0
        for k in edge.indices {
            run = touches[k] ? run + 1 : 0
            if run > tall, Double(k - tall) * step >= min(BraceForm.firstTooth, highest / 4) - 1e-9 { fits[k - tall] = true }
        }
        guard let highestTooth = fits.indices.last(where: { fits[$0] && $0 + tall + end < edge.count }),
              Double(highestTooth + tall + end) * step >= min(BraceForm.lowest, highest * 0.8), let lowestTooth = fits.firstIndex(of: true)
        else {
            let isTextured = zip(isSide, reliefs).contains { $0 && ($1.out + gap >= Self.longestTooth || $1.sunk > Self.deepestHollow) }
            throw isTextured ? .relief : isSide[halfway...].contains(true) ? .foot : .noSide
        }
        isHigh = highestTooth > halfway
        isBehindFoot = !isHigh && isSide[halfway...].contains(true)
        self.fits = fits
        let gaps = max(1, Int((Double(highestTooth - lowestTooth) * step / BraceForm.toothSpacing).rounded(.up)))
        var places = [highestTooth]
        for n in 1...gaps {
            let wish = highestTooth - (highestTooth - lowestTooth) * n / gaps, reach = (highestTooth - lowestTooth) / (2 * gaps)
            let near = (0...reach).lazy.flatMap { [wish - $0, wish + $0] }.first { $0 >= 0 && fits[$0] }
            if let near, places[places.count - 1] - near >= 2 * tall { places.append(near) }
        }
        teeth = places.map { (Double($0) + Double(tall) / 2) * step }
        let height = highestTooth + tall + end
        inner = Array(edge[...height])
        self.face = Array(face[...height])
        self.relief = Array(reliefs[...height])
        tip = (0...height).map { k in Self.tip(from: face[k], to: min(face[k], flanks[0][k], flanks[1][k]), reliefs[k]) }
        triangles = Array(on[...height])

        // The nearest other thing further out, per height.
        var nearest = [(s: Double, leaves: Bool)](repeating: (.infinity, false), count: height + 1)
        for piece in beside {
            var spans: [Int: (Double, Double)] = [:]
            trace(piece.corners) { k, s in
                guard k <= height, !piece.isBeside || k > height / 2 else { return }
                spans[k] = spans[k].map { (min($0.0, s), max($0.1, s)) } ?? (s, s)
            }
            for (k, span) in spans where span.1 > edge[k] - BraceForm.clearance {
                // Around the edge itself, or right behind it: no room at all.
                if span.0 <= edge[k] - BraceForm.clearance { nearest[k] = (-.infinity, true) } else if span.0 < nearest[k].s { nearest[k] = (span.0, piece.leaves) }
            }
        }
        limit = nearest.map { $0.leaves ? -.infinity : $0.s - BraceForm.clearance }
        // A side that curves a little towards the plate gives way enough.
        isRoomy = pushed.contains { side in (height / 2...height).allSatisfy { side[$0] < edge[$0] + 0.5 } }
    }

    /// How far a tooth goes into a surface that is `nearest` and `farthest` over its width: until all of it touches,
    /// also in the hollows of a texture.
    private static func tip(from nearest: Double, to farthest: Double, _ relief: Relief) -> Double {
        max(farthest - BraceForm.toothDepth - max(relief.out, relief.sunk), nearest - max(BraceForm.deepestTooth, relief.sunk + BraceForm.toothDepth))
    }

    /// Moves its teeth half a step down, between those on the other side of a thin wall.
    mutating func staggerTeeth() {
        func nearest(_ z: Double, within reach: Double) -> Double? {
            let half = BraceForm.toothHeight / 2, wish = Int(((z - half) / Self.step).rounded()), far = Int(reach / Self.step)
            return (0...far).lazy.flatMap { [wish - $0, wish + $0] }.first { fits.indices.contains($0) && fits[$0] }.map { Double($0) * Self.step + half }
        }
        let between = zip(teeth, teeth.dropFirst()).compactMap { a, b in nearest((a + b) / 2, within: (a - b) / 6) }
        // A single one goes a bit lower, if it can.
        teeth = between.isEmpty ? [nearest(teeth[0] - 2.5 * BraceForm.toothHeight, within: BraceForm.toothHeight) ?? teeth[0]] : between
    }

    /// Keeps it clear of what stands there besides the bodies. What is `inTheWay` may not stand anywhere further
    /// out either.
    mutating func avoid(_ obstacles: [BraceObstacle], bed: Double, inTheWay: Bool = false) {
        let nearest = inner.min()! - BraceForm.clearance
        for o in obstacles where o.low - bed < top + BraceForm.clearance {
            // Most of them stand somewhere else altogether.
            var low = SIMD2(repeating: Double.infinity), high = -low
            for p in o.corners { let q = SIMD2(simd_dot(p, line.along), simd_dot(p, line.across) - line.offset); low = simd_min(low, q); high = simd_max(high, q) }
            for (room, start) in [(BraceForm.clearance, 0), (BraceForm.sideRoom, inner.count / 2)] {
                let half = BraceForm.thickness / 2 + room
                guard high.x > nearest, low.y < half, high.y > -half else { continue }
                let corners = o.corners.map { SIMD3(simd_dot($0, line.along), simd_dot($0, line.across) - line.offset, 0) }
                // Convex, so a fan of triangles is all of it.
                let near = corners.indices.dropFirst().dropLast().flatMap { SolidColumns.clipped([corners[0], corners[$0], corners[$0 + 1]], to: half) }.map(\.x)
                guard let a = near.min(), let b = near.max() else { continue }
                let first = max(Int((o.low - bed - BraceForm.clearance) / Self.step), start), last = min(Int((o.high - bed + BraceForm.clearance) / Self.step), inner.count - 1)
                guard first <= last else { continue }
                for k in first...last where b > inner[k] - BraceForm.clearance {
                    limit[k] = min(limit[k], a > inner[k] - BraceForm.clearance && !inTheWay ? a - BraceForm.clearance : -.infinity)
                }
            }
        }
    }

    /// The height at `z` as an index.
    private func index(_ z: Double) -> Int { min(max(Int((z / Self.step).rounded()), 0), inner.count - 1) }

    /// Where a tooth touches the part, with heights above the bed.
    func contact(_ z: Double) -> BraceFrame.Contact {
        let p = line.point(face[index(z)])
        return BraceFrame.Contact(point: SIMD3(p.x, p.y, z), triangle: triangles[index(z)])
    }

    // MARK: Outline

    /// How far out a brace is at its top when its rail, `rail` wide, ends `foot` out at the bed. From inside
    /// the rail its outer edge runs straight up to the part. Nil when it can't be that shallow, or something is in the way.
    private func shoulder(at foot: Double, rail: Double) -> Double? {
        let base = foot - rail, low = index(BraceForm.railHeight), rise = top - BraceForm.railHeight, least = BraceForm.thickness
        // A hair more, or rounding decides at its nearest.
        guard rise > 0, inner[...low].allSatisfy({ $0 + least <= base + 1e-6 }) else { return nil }
        var out = inner[inner.count - 1] + BraceForm.top
        for k in low + 1..<inner.count { out = max(out, base + (inner[k] + least - base) * rise / (Double(k - low) * Self.step)) }
        // Leaning out more than 45° it would hang.
        guard out - base <= rise else { return nil }
        for k in inner.indices where k <= low ? foot > limit[k] : base + (out - base) * Double(k - low) * Self.step / rise > limit[k] { return nil }
        return out
    }

    /// The nearest its rail may end: with room for the plate and the rail beside each other.
    func leastFoot(rail: Double = BraceForm.railWidth) -> Double {
        inner.max()! + max(top * BraceForm.leastDepth, BraceForm.thickness + rail)
    }

    /// Whether a brace fits here whose rail ends this far out.
    func fits(_ foot: Double, rail: Double = BraceForm.railWidth) -> Bool { shoulder(at: foot, rail: rail) != nil }

    /// The brace as (along its line, height): counter-clockwise, with or without teeth.
    func outline(foot: Double, rail: Double, bed: Double, withTeeth: Bool) -> [SIMD2<Double>] {
        let base = foot - rail, out = shoulder(at: foot, rail: rail) ?? base, half = BraceForm.toothHeight / 2
        var side: [SIMD2<Double>] = [], from = 0
        for z in withTeeth ? teeth.reversed() : [] {
            let a = index(z - half), b = index(z + half)
            side += edge(from, a) + [SIMD2(tip[a], Double(a) * Self.step), SIMD2(tip[b], Double(b) * Self.step)]
            from = b
        }
        side += edge(from, inner.count - 1)
        let outside = [SIMD2(base, 0), SIMD2(base, BraceForm.railHeight), SIMD2(out, top)]
        return SupportPlanner.cleaned(outside + side.reversed()).map { SIMD2($0.x, $0.y + bed) }
    }

    /// Narrow teeth as outlines of their own: each from the part to the plate's edge, which it touches exactly.
    /// They go as far as the part is where they are, which in a hollow is further than it is beside them.
    func narrowTeeth(on survey: BraceSurvey) -> [[SIMD2<Double>]] {
        let side = edge(0, inner.count - 1), half = BraceForm.slimToothHeight / 2
        return teeth.map { z in
            let a = index(z - half), b = index(z + half), low = Double(a) * Self.step, high = Double(b) * Self.step
            func root(_ z: Double) -> SIMD2<Double> {
                let k = side.indices.dropLast().first { side[$0].y <= z && side[$0 + 1].y >= z && side[$0 + 1].y > side[$0].y } ?? 0
                let p = side[k], q = side[k + 1]
                return SIMD2(p.x + (q.x - p.x) * (z - p.y) / (q.y - p.y), z)
            }
            func reach(_ k: Int) -> Double {
                let there = [-0.5, 0, 0.5].compactMap { survey.outermost(line, aside: $0 * BraceForm.slimToothWidth, at: Double(k) * Self.step) }
                guard let nearest = there.max(), let farthest = there.min() else { return tip[k] }
                return Self.tip(from: nearest, to: farthest, relief[k])
            }
            return ([SIMD2(reach(a), low), root(low)] + side.filter { $0.y > low + 1e-9 && $0.y < high - 1e-9 } + [root(high), SIMD2(reach(b), high)])
                .map { SIMD2($0.x, $0.y + survey.bed) }
        }
    }

    /// The inner edge between two heights with fewer points, never nearer to the part than it was.
    private func edge(_ from: Int, _ to: Int) -> [SIMD2<Double>] {
        guard to > from else { return [] }
        return SupportPlanner.simplified((from...to).map { SIMD2(Double($0) * Self.step, inner[$0]) }, sign: -1).map { SIMD2($0.y, $0.x) }
    }
}
