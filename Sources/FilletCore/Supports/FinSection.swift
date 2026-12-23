import FilletKernel
import Foundation
import simd

/// A line on the bed that a fin stands along.
struct FinLine: Hashable, Sendable {
    /// Unit direction it runs in.
    var along: SIMD2<Double>
    /// Distance from the origin, to its left.
    var offset: Double

    var across: SIMD2<Double> { SIMD2(-along.y, along.x) }
    func point(_ s: Double) -> SIMD2<Double> { along * s + across * offset }
}

/// The room a fin has along a line: at every place, the free heights over the fin's whole
/// thickness, already less the gaps to keep.
///
/// Exact, not sampled: a mesh cut to the fin's strip is made of flat polygons, so between the
/// corners of those polygons every height runs straight. A cell goes from one corner to the next.
struct FinSection: Sendable {
    /// Free room at one place.
    struct Room: Sendable {
        /// From here a fin may stand; the bed, or a gap above what is below.
        var low: Double
        /// Up to here it may go; infinite with nothing above.
        var high: Double
        /// The surface right below, over the fin's thickness: the bed or the highest of the part.
        var floor: Double
        /// The surface right above, over the fin's thickness; infinite with nothing above.
        var roof: Double

        var height: Double { high - low }
    }

    /// Everything about one place: its rooms from the bottom up, and which is under the overhang.
    struct Place: Sendable {
        var s: Double
        var rooms: [Room] = []
        /// Index in `rooms` of the one right under the overhang; nil when none is.
        var wanted: Int?
        /// A height to stay under, see ``OverhangMap/cap(_:at:)``.
        var cap: Double?
        /// Slope of the overhang here, rise over run.
        var tilt = 0.0
    }

    struct Cell: Sendable {
        var start: Place
        var end: Place
    }

    /// Something in the way besides the bodies: another fin, from `from` to `to` along the line.
    struct Block: Sendable {
        var from, to: Double
        var low, high: Double
    }

    var cells: [Cell] = []

    /// A surface leaning at least this much is a ceiling or a floor and keeps the vertical gap; a
    /// steeper one is a wall and keeps the side gap too.
    private static let flat = 0.7

    /// A piece of the part's surface in the fin's strip, seen from the side.
    private struct Obstacle {
        /// Corners (s, z) in the strip as wide as its gaps ask, `outer`, and as wide as the fin, `inner`.
        var outer: Range<Int>
        var inner: Range<Int>
        /// How much room to keep along the line.
        var side: Double
        var from, to: Double
    }

    init(line: FinLine, from: Double, to: Double, region: Int, map: OverhangMap, settings: SupportSettings, blocks: [Block]) {
        let half = settings.thickness / 2, columns = map.columns, along = line.along, across = line.across
        var corners: [SIMD2<Double>] = []
        var obstacles: [Obstacle] = []
        var breaks = [from, to]

        func clip(_ polygon: [SIMD3<Double>], _ limit: Double) -> [SIMD3<Double>] {
            let low = min(polygon[0].y, polygon[1].y, polygon[2].y), high = max(polygon[0].y, polygon[1].y, polygon[2].y)
            if low >= -limit, high <= limit { return polygon }
            if low > limit || high < -limit { return [] }
            var points = polygon
            for side in [1.0, -1.0] {
                var kept: [SIMD3<Double>] = []
                for i in points.indices {
                    let a = points[i], b = points[(i + 1) % points.count]
                    let da = limit - side * a.y, db = limit - side * b.y
                    if da >= 0 { kept.append(a) }
                    if (da > 0 && db < 0) || (da < 0 && db > 0) { kept.append(a + (b - a) * (da / (da - db))) }
                }
                points = kept
                if points.isEmpty { return [] }
            }
            return points
        }

        // A hair narrower than asked: a fin stands exactly the side gap from the wall beside it.
        let slack = 1e-4
        for i in columns.trianglesNear(from: line.point(from), to: line.point(to), halfWidth: half + settings.sideGap) {
            let t = columns.triangles[Int(i)]
            guard t.highest > map.bed else { continue }
            func local(_ p: SIMD3<Double>) -> SIMD3<Double> {
                let q = SIMD2(p: p)
                return SIMD3(simd_dot(q, along), simd_dot(q, across) - line.offset, t.level ?? p.z)
            }
            let shape = [local(t.a), local(t.b), local(t.c)]
            let isWall = abs(t.up) < Self.flat
            let outer = clip(shape, half + (isWall ? settings.sideGap : 0) - slack)
            guard !outer.isEmpty else { continue }
            let side = isWall ? settings.sideGap - slack : 0
            let lowest = outer.reduce(.infinity) { min($0, $1.x) } - side, highest = outer.reduce(-.infinity) { max($0, $1.x) } + side
            guard lowest < to, highest > from else { continue }
            let inner = isWall ? clip(shape, half - slack) : outer
            let start = corners.count
            corners += outer.map { SIMD2($0.x, $0.z) }
            let middle = corners.count
            if isWall { corners += inner.map { SIMD2($0.x, $0.z) } }
            obstacles.append(Obstacle(outer: start..<middle, inner: isWall ? middle..<corners.count : start..<middle,
                                      side: side, from: lowest, to: highest))
            for p in outer { breaks.append(p.x - side); if isWall { breaks.append(p.x + side) } }
            if isWall { for p in inner { breaks.append(p.x) } }
            // Where the fin's middle passes from one triangle to the next.
            for k in 0..<3 {
                let a = shape[k], b = shape[(k + 1) % 3]
                if (a.y > 0) != (b.y > 0) { breaks.append(a.x + (b.x - a.x) * a.y / (a.y - b.y)) }
            }
        }
        for b in blocks where b.from < to && b.to > from {
            let start = corners.count
            corners += [SIMD2(b.from, b.low), SIMD2(b.to, b.low), SIMD2(b.to, b.high), SIMD2(b.from, b.high)]
            obstacles.append(Obstacle(outer: start..<corners.count, inner: start..<start, side: 0, from: b.from, to: b.to))
            breaks += [b.from, b.to]
        }
        obstacles.sort { $0.from < $1.from }
        breaks = breaks.filter { $0 >= from && $0 <= to }.sorted()

        /// The heights polygon `corners[range]` spans within `side` of `s`.
        func span(_ range: Range<Int>, _ s: Double, _ side: Double) -> (Double, Double)? {
            var low = Double.infinity, high = -Double.infinity
            let s0 = s - side, s1 = s + side
            for i in range {
                let a = corners[i], b = corners[i + 1 < range.upperBound ? i + 1 : range.lowerBound]
                guard max(a.x, b.x) >= s0, min(a.x, b.x) <= s1 else { continue }
                var from = a.y, to = b.y
                if abs(b.x - a.x) > 1e-12 {
                    let slope = (b.y - a.y) / (b.x - a.x)
                    from = a.y + (min(max(a.x, s0), s1) - a.x) * slope
                    to = a.y + (min(max(b.x, s0), s1) - a.x) * slope
                }
                low = min(low, from, to)
                high = max(high, from, to)
            }
            return low <= high ? (low, high) : nil
        }

        // The slicer cuts at the middle of a layer, and a fin whose top or bottom lies exactly there
        // comes out in shreds. The part often does (25.3 mm at 0.2 mm layers), so a fin stays a hair
        // off: on the side that leaves one empty layer (sliced at heights 0.02 mm apart).
        let hair = 1e-4, below = settings.gap - hair, above = settings.gap + hair
        // Kept between places, so they only grow once.
        var blocked: [(low: Double, high: Double)] = []
        var surfaces: [(low: Double, high: Double)] = []

        /// Takes a stretch of heights out: what is blocked stays sorted, with nothing touching.
        func block(_ low: Double, _ high: Double) {
            var first = blocked.count
            while first > 0, blocked[first - 1].high >= low { first -= 1 }
            var end = first
            while end < blocked.count, blocked[end].low <= high { end += 1 }
            guard end > first else { blocked.insert((low, high), at: first); return }
            blocked[first] = (min(low, blocked[first].low), max(high, blocked[end - 1].high))
            if end > first + 1 { blocked.removeSubrange(first + 1..<end) }
        }

        func place(_ s: Double, _ active: [Int]) -> Place {
            let p = line.point(s), free = columns.freeStretches(at: p)
            blocked.removeAll(keepingCapacity: true)
            surfaces.removeAll(keepingCapacity: true)
            blocked.append((-.infinity, map.bed))
            for i in active {
                let o = obstacles[i]
                if let (low, high) = span(o.outer, s, o.side) { block(low - below, high + above) }
                if let inner = span(o.inner, s, 0) { surfaces.append(inner) }
            }
            for (lower, upper) in zip(free, free.dropFirst()) {
                block((lower.ceiling?.z ?? -.infinity) - below, (upper.floor?.z ?? .infinity) + above)
            }
            var result = Place(s: s)
            var top = -Double.infinity
            func close(_ high: Double) {
                guard high > top else { return }
                var room = Room(low: top, high: high, floor: map.bed, roof: .infinity)
                for surface in surfaces {
                    if surface.low >= high - 1e-6 { room.roof = min(room.roof, surface.low) }
                    if surface.high <= top + 1e-6 { room.floor = max(room.floor, surface.high) }
                }
                result.rooms.append(room)
            }
            for b in blocked {
                if b.low > top { close(b.low) }
                top = max(top, b.high)
            }
            close(.infinity)
            for stretch in free {
                guard let c = stretch.ceiling, map.isOverhang(c, at: p), stretch.height(above: map.bed) >= OverhangMap.minimumRoom,
                      map.region(at: p, z: c.z) == region
                else { continue }
                if let i = result.rooms.lastIndex(where: { $0.high <= c.z + 1e-6 }), c.z - result.rooms[i].high < 2.5 + settings.gap {
                    result.wanted = i
                    result.cap = map.cap(c, at: p)
                    result.tilt = columns.triangles[Int(c.triangle)].slopeSize
                }
                break
            }
            return result
        }

        // Corners a hair apart are one, or a fine mesh would make thousands of cells.
        let finest = min(max(0.004, (to - from) / 1000), 0.03)
        // Except the lowest points, where the overhang turns the sharpest.
        let tips = map.regions[region].islands.map { simd_dot(SIMD2(p: $0), along) }
        var active: [Int] = []
        var next = 0
        var last = from
        for b in breaks.dropFirst() {
            guard b - last > finest || (b - last > 1e-6 && (b == to || tips.contains { abs($0 - b) < 1e-6 })) else { continue }
            let inset = min(1e-5, (b - last) / 4)
            active.removeAll { obstacles[$0].to < last }
            while next < obstacles.count, obstacles[next].from <= b {
                active.append(next)
                next += 1
            }
            var start = place(last + inset, active), end = place(b - inset, active)
            start.s = last
            end.s = b
            cells.append(Cell(start: start, end: end))
            last = b
        }
    }
}
