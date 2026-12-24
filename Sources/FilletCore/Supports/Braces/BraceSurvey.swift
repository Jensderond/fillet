import Foundation
import simd
import Synchronization

/// What braces can lean on: the sides of a part, looked at once. It knows nothing of fins, so changing those
/// doesn't look at the part again.
final class BraceSurvey: Sendable {
    /// A place along the part's side.
    struct Place: Sendable {
        /// How far along.
        var at: Double
        /// Against the side that faces the braces' way, and against the opposite one, or why a brace can't lean
        /// on it.
        var stands: [Result<BraceStand, SupportsReport.Bracing.Reason>]
    }

    /// Something low seen from above, convex, and the box around it.
    struct Shadow: Sendable {
        let corners: [SIMD2<Double>]
        let low, high: SIMD2<Double>

        init(_ corners: [SIMD2<Double>]) {
            self.corners = corners
            low = corners.reduce(SIMD2(repeating: .infinity), simd_min)
            high = corners.reduce(SIMD2(repeating: -.infinity), simd_max)
        }

        /// Two convex shapes are apart when some side of one of them lies between them.
        func isApart(from other: Shadow) -> Bool {
            // Most of a fine mesh is somewhere else altogether.
            if any(low .>= other.high) || any(high .<= other.low) { return true }
            return [corners, other.corners].contains { shape in
                shape.indices.contains { i in
                    let side = shape[(i + 1) % shape.count] - shape[i], axis = SIMD2(-side.y, side.x)
                    guard simd_length(side) > 1e-9 else { return false }
                    let a = corners.map { simd_dot($0, axis) }, b = other.corners.map { simd_dot($0, axis) }
                    return a.max()! <= b.min()! || b.max()! <= a.min()!
                }
            }
        }
    }

    let columns: SolidColumns
    /// Per body of the columns, whether it is one of the part's. The rest is in the way.
    let isPart: [Bool]
    /// Per body, of its faces with a texture.
    let reliefs: [[Int: Relief]]
    /// How high braces go at most, above the bed.
    let reach: Double
    let bed: Double
    /// The way braces do best, and the ways the part's flat sides face.
    let way: SIMD2<Double>
    let faces: [SIMD2<Double>]
    /// That way and what to try after it: square to it, along the bed's axes, and at 45°.
    var ways: [SIMD2<Double>] {
        let turned = [way, SIMD2(-way.y, way.x), SIMD2(0, 1), SIMD2(1, 0), simd_normalize(SIMD2(way.x - way.y, way.x + way.y)), simd_normalize(SIMD2(way.x + way.y, way.y - way.x))]
        return turned.indices.filter { i in !turned[..<i].contains { abs(simd_dot($0, turned[i])) > 0.999 } }.map { turned[$0] }
    }
    /// Seen from above, everything that is lower than `lowTop`, where rails are: of the part, and of the rest.
    let low: [Shadow]
    let lowOthers: [Shadow]
    let lowTop: Double

    private let known = Mutex<[SIMD2<Double>: [Place]]>([:])

    init(columns: SolidColumns, isPart: [Bool], reliefs: [[Int: Relief]] = [], reach: Double) {
        self.columns = columns
        self.isPart = isPart
        self.reliefs = reliefs
        bed = columns.low.z
        self.reach = reach
        (way, faces) = Self.ways(of: isPart, in: columns, below: columns.low.z + reach)
        lowTop = columns.low.z + BraceForm.innerRailHeight + BraceForm.clearance
        low = Self.shadows(of: isPart, in: columns, below: lowTop)
        lowOthers = Self.shadows(of: isPart.map(!), in: columns, below: lowTop)
    }

    /// The room a frame around the part would like to have, seen from above: feet as deep as they get by themselves
    /// on both sides, all round when the part is slim both ways, and a rail around the ends.
    var wanted: Shadow {
        let along = SIMD2(-way.y, way.x), corners = low.flatMap(\.corners)
        func extent(_ d: SIMD2<Double>) -> (from: Double, to: Double) {
            corners.reduce((.infinity, -.infinity)) { (min($0.0, simd_dot($1, d)), max($0.1, simd_dot($1, d))) }
        }
        let a = extent(along), b = extent(way), foot = reach * BraceForm.depth
        let end = a.to - a.from < BracePlanner.shortRow ? foot : BraceForm.endRoom + BraceForm.railWidth
        return Shadow(BraceFrame.Rail(from: along * a.from + way * (b.from + b.to) / 2, to: along * a.to + way * (b.from + b.to) / 2, width: b.to - b.from + 2 * (foot - end))
            .corners(room: end + BraceForm.clearance / 2))
    }

    /// Everything of these bodies that is lower than `top`, seen from above.
    private static func shadows(of bodies: [Bool], in columns: SolidColumns, below top: Double) -> [Shadow] {
        // Laid on its side, cutting off what is higher is cutting off what is beside a strip.
        let half = (top - columns.low.z + 1) / 2, middle = top - half
        return columns.triangles.filter { bodies[Int($0.body)] && $0.lowest < top }.compactMap { t in
            let corners = SolidColumns.clipped([t.a, t.b, t.c].map { SIMD3($0.x, $0.z - middle, $0.y) }, to: half)
            return corners.isEmpty ? nil : Shadow(corners.map { SIMD2($0.x, $0.z) })
        }
    }

    // MARK: Which way

    /// Area of the part's sides by the way they face, a bin for every 5° of a full turn.
    private typealias Bins = [(area: Double, sum: SIMD2<Double>)]
    private static let turn = 72

    private static func way(_ k: Int) -> SIMD2<Double> {
        // Exact along the axes.
        [0: SIMD2(1, 0), turn / 4: SIMD2(0, 1), turn / 2: SIMD2(-1, 0), 3 * turn / 4: SIMD2(0, -1)][k]
            ?? SIMD2(cos(Double(k) * 2 * .pi / Double(turn)), sin(Double(k) * 2 * .pi / Double(turn)))
    }

    private static func bin(_ v: SIMD2<Double>) -> Int { (Int((atan2(v.y, v.x) * Double(turn) / (2 * .pi)).rounded()) + turn) % turn }

    /// Straight along an axis when it is meant to be.
    private static func snapped(_ v: SIMD2<Double>) -> SIMD2<Double> {
        let d = simd_normalize(v)
        return abs(d.x) < 1e-6 ? SIMD2(0, d.y < 0 ? -1 : 1) : abs(d.y) < 1e-6 ? SIMD2(d.x < 0 ? -1 : 1, 0) : d
    }

    /// The way braces do best, both to it and against it: square to a long side of the part's outline as a
    /// whole, with sides to lean on. A fluted panel is one long side, whichever way its flutes face; the hollow
    /// of an angle has a long side with nothing on it. Along an axis when it hardly matters, as on a round part.
    ///
    /// `faces` are the ways the part's flat sides face, for one that has none opposite each other.
    private static func ways(of isPart: [Bool], in columns: SolidColumns, below top: Double) -> (best: SIMD2<Double>, faces: [SIMD2<Double>]) {
        var sides = Bins(repeating: (0, .zero), count: turn)
        for t in columns.triangles where isPart[Int(t.body)] && abs(t.up) < 0.5 && t.lowest < top {
            // About as much of it as is low enough.
            let n = SIMD2(p: simd_cross(t.b - t.a, t.c - t.a)) / 2 * min((top - t.lowest) / max(t.highest - t.lowest, 1e-9), 1), area = simd_length(n)
            guard area > 1e-9 else { continue }
            sides[bin(n)].area += area
            sides[bin(n)].sum += n
        }
        var outline = Bins(repeating: (0, .zero), count: turn)
        let hull = Footprint.hull(of: shadows(of: isPart, in: columns, below: top).flatMap(\.corners))
        for i in hull.indices {
            // Counter-clockwise, so outwards is to the right.
            let edge = hull[(i + 1) % hull.count] - hull[i], out = SIMD2(edge.y, -edge.x)
            outline[bin(out)].area += simd_length(edge)
            outline[bin(out)].sum += out
        }
        /// What of `bins` faces this way or the opposite one, within `width` bins.
        func facing(_ bins: Bins, _ k: Int, within width: Int) -> Double {
            (-width...width).reduce(0) { $0 + bins[(k + $1 + turn) % turn].area + bins[(k + $1 + turn + turn / 2) % turn].area }
        }
        // As far as a tooth still touches squarely: 37° is 7 bins.
        let scores = (0..<turn / 2).map { facing(outline, $0, within: 1) * facing(sides, $0, within: 7) }
        let axesFirst = [0, turn / 4] + Array(1..<turn / 2)
        let best = axesFirst.reduce(0) { scores[$1] > scores[$0] * 1.05 ? $1 : $0 }
        /// The exact way of a bin, where something flat faces it.
        func exact(_ bins: Bins, _ k: Int) -> SIMD2<Double>? {
            let near = (-1...1).map { (k + $0 + turn) % turn }.max { bins[$0].area < bins[$1].area }!
            let sum = bins[near].sum, total = bins.reduce(0) { $0 + $1.area }
            // Round, there is as much beside it: a cone may have a few big triangles.
            let beside = [-3, -2, 2, 3].reduce(0) { $0 + bins[(near + $1 + turn) % turn].area }
            return bins[near].area > max(0.08 * total, beside) ? snapped(sum) : nil
        }
        /// The flat side that is most of what a tooth there touches. A boss in the middle of a plate makes the outline
        /// lean, and not the plate.
        func flat(near k: Int) -> SIMD2<Double>? {
            let near = (-7...7).map { (k + $0 + turn) % turn }.max { facing(sides, $0, within: 0) < facing(sides, $1, within: 0) }!
            return facing(sides, near, within: 0) > facing(sides, k, within: 7) / 2 ? exact(sides, near) ?? exact(sides, (near + turn / 2) % turn).map(-) : nil
        }
        let total = sides.reduce(0) { $0 + $1.area }
        let faces = sides.indices.filter { sides[$0].area > 0.1 * total }.map { snapped(sides[$0].sum) }
        // With nothing flat, on a round part, the best one is only how its mesh happens to lie.
        return (exact(sides, best) ?? flat(near: best) ?? exact(outline, best) ?? way(scores[turn / 4] > scores[0] * 1.25 ? turn / 4 : 0), faces)
    }

    // MARK: Where

    /// Places all along the part for braces against its sides that face `way` and away from it.
    func places(across way: SIMD2<Double>) -> [Place] {
        if let found = known.withLock({ $0[way] }) { return found }
        let along = SIMD2(-way.y, way.x)
        var from = Double.infinity, to = -Double.infinity
        for t in columns.triangles where isPart[Int(t.body)] && t.lowest - bed < reach {
            for p in [t.a, t.b, t.c] { let s = simd_dot(SIMD2(p: p), along); from = min(from, s); to = max(to, s) }
        }
        // Every millimetre, a bit coarser along a long part.
        let count = min(max(Int((to - from).rounded(.down)), 1), 80), step = (to - from) / Double(count)
        var found = [Place?](repeating: nil, count: count)
        found.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: count) { i in
                let at = from + (Double(i) + 0.5) * step
                out[i] = Place(at: at, stands: [way, -way].map { side in
                    Result { () throws(SupportsReport.Bracing.Reason) in
                        try BraceStand(FinLine(along: side, offset: simd_dot(along * at, SIMD2(-side.y, side.x))), highest: reach, columns: columns, bed: bed, part: isPart) { t in
                            self.reliefs.isEmpty ? Relief() : self.reliefs[Int(t.body)][Int(t.face)] ?? Relief()
                        }
                    }
                })
            }
        }
        let places = found.compactMap(\.self)
        known.withLock { $0[way] = places }
        return places
    }

    // MARK: How slim

    enum Build { case solid, thin, slim }

    /// Whether a big tooth is too much for the part behind a brace at a height: a thin wall, or a rod or leg that
    /// is slim both ways.
    func build(behind line: FinLine, at z: Double) -> Build {
        let inward = passes(from: line.point(0), along: -line.along, at: z)
        guard inward.count > 1 else { return .solid }
        // From the outermost surface to the next: the wall the tooth is on.
        let depth = inward[1] - inward[0]
        if depth < BraceForm.thin - 0.01 { return .thin }
        guard depth < BraceForm.slim else { return .solid }
        let middle = line.point(0) - line.along * ((inward[0] + inward[1]) / 2), across = passes(from: middle, along: line.across, at: z)
        guard let left = across.filter({ $0 > 0 }).min(), let right = across.filter({ $0 < 0 }).max() else { return .solid }
        return left - right < BraceForm.slim ? .slim : .solid
    }

    /// How far out the part comes at a height, `aside` of the middle of a brace: as a distance along its line.
    func outermost(_ line: FinLine, aside: Double, at z: Double) -> Double? {
        passes(from: line.point(0) + line.across * aside, along: line.along, at: z).last
    }

    /// Where a level line passes the part's surface, `z` above the bed, in order.
    private func passes(from p: SIMD2<Double>, along way: SIMD2<Double>, at z: Double) -> [Double] {
        let corners = [columns.low.x, columns.high.x].flatMap { x in [columns.low.y, columns.high.y].map { simd_dot(SIMD2(x, $0) - p, way) } }
        let origin = SIMD3(p, bed + z + 1.3e-6), d = SIMD3(way, 0)
        var found: [Double] = []
        for i in columns.trianglesNear(from: p + way * (corners.min()! - 1), to: p + way * (corners.max()! + 1), halfWidth: 0.01) {
            let t = columns.triangles[Int(i)]
            guard isPart[Int(t.body)], t.lowest <= origin.z, t.highest >= origin.z else { continue }
            // Möller and Trumbore.
            let u = t.b - t.a, v = t.c - t.a, h = simd_cross(d, v), det = simd_dot(u, h)
            guard abs(det) > 1e-12 else { continue }
            let s = origin - t.a, x = simd_dot(s, h) / det, q = simd_cross(s, u), y = simd_dot(d, q) / det
            guard x >= -1e-9, y >= -1e-9, x + y <= 1 + 1e-9 else { continue }
            found.append(simd_dot(v, q) / det)
        }
        found.sort()
        // On the edge between two triangles it passes both.
        return found.enumerated().filter { $0.offset == 0 || $0.element - found[$0.offset - 1] > 1e-6 }.map(\.element)
    }
}
