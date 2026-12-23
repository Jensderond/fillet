import Foundation
import simd

/// Where fins go under an overhang: which way they run, and along which lines.
extension SupportPlanner {
    // MARK: Direction

    /// The direction the slicer lays the first layer's lines in over a level overhang, as Bambu
    /// Studio's `detect_bridging_direction`: along the open edge that leaves the fewest line ends in
    /// the air, or the shortest way across without open edges.
    func bridging(_ region: OverhangMap.Region) -> SIMD2<Double> {
        guard !region.open.isEmpty else {
            var middle = SIMD2<Double>.zero
            for i in region.nodes { middle += map.point(map.nodes[Int(i)]) }
            middle /= Double(max(region.nodes.count, 1))
            var spread = SIMD3<Double>.zero
            for i in region.nodes {
                let d = map.point(map.nodes[Int(i)]) - middle
                spread += SIMD3(d.x * d.x, d.x * d.y, d.y * d.y)
            }
            let long = Self.mainAxis(spread).direction
            return SIMD2(-long.y, long.x)
        }
        // Every straight edge's direction is a candidate; without one, on a round outline, every degree
        // of it is.
        func directions(_ perDegree: Double, atLeast length: Double) -> [SIMD2<Double>] {
            var edges: [Int: SIMD2<Double>] = [:]
            for e in region.open {
                var d = e.b - e.a
                if d.y < 0 || (d.y == 0 && d.x < 0) { d = -d }
                let key = Int((atan2(d.y, d.x) * 180 / .pi * perDegree).rounded()) % Int(180 * perDegree)
                edges[key] = edges[key].map { $0 + (simd_dot($0, d) < 0 ? -d : d) } ?? d
            }
            return edges.sorted { $0.key < $1.key }.map(\.value).filter { simd_length($0) >= length }.map(simd_normalize)
        }
        let total = region.open.reduce(0) { $0 + $1.length }
        var candidates = directions(20, atLeast: max(2, total * 0.04))
        if candidates.isEmpty { candidates = directions(1, atLeast: 0) }
        func inTheAir(_ d: SIMD2<Double>) -> Double {
            region.open.reduce(0) { $0 + abs(($1.b.x - $1.a.x) * d.y - ($1.b.y - $1.a.y) * d.x) }
        }
        let costs = candidates.map(inTheAir), least = costs.min() ?? 0
        guard let best = candidates.indices.min(by: { costs[$0] < costs[$1] }) else { return SIMD2(1, 0) }
        // Nearly the same direction isn't a tie.
        let tied = candidates.indices.filter {
            $0 == best || (costs[$0] <= least * 1.03 + 0.5 && abs(simd_dot(candidates[$0], candidates[best])) < 0.9)
        }
        guard tied.count > 1 else { return candidates[best] }
        // On a tie, lines along what holds the overhang: fins then stick out from it and are shortest.
        let held = heldDirections(region)
        let along = tied.map { k in held.reduce(0) { $0 + abs(simd_dot($1, candidates[k])) } }
        return candidates[tied[along.indices.max { along[$0] < along[$1] }!]]
    }

    /// Whether the slicer may as well bridge an overhang across its fins as along them: a round or a square
    /// outline leaves as many line ends in the air either way, and a tooth more or less decides.
    func isAnyWay(_ region: OverhangMap.Region, along: SIMD2<Double>) -> Bool {
        guard region.tilt < OverhangMap.level, !region.open.isEmpty else { return false }
        func inTheAir(_ d: SIMD2<Double>) -> Double {
            region.open.reduce(0) { $0 + abs(($1.b.x - $1.a.x) * d.y - ($1.b.y - $1.a.y) * d.x) }
        }
        let across = inTheAir(SIMD2(-along.y, along.x))
        // The directions of its edges, as the slicer tries them.
        return region.open.contains { e in
            let d = simd_normalize(e.b - e.a)
            return abs(simd_dot(d, along)) > 0.45 && inTheAir(d) <= across * 1.04 + 1
        }
    }

    /// Which way the edges run that hold an overhang, each point of them: only told apart along the
    /// map's own axes, which is enough for a tie.
    private func heldDirections(_ region: OverhangMap.Region) -> [SIMD2<Double>] {
        let held = region.edges.filter(\.border.holds).map(\.point), reach = map.cell * 3
        return held.compactMap { p in
            var count = 0.0, sum = SIMD2<Double>.zero, squares = SIMD3<Double>.zero
            for q in held {
                let d = q - p
                guard abs(d.x) < reach, abs(d.y) < reach, simd_length_squared(d) < reach * reach else { continue }
                count += 1
                sum += d
                squares += SIMD3(d.x * d.x, d.x * d.y, d.y * d.y)
            }
            guard count > 2 else { return nil }
            return Self.mainAxis(squares - SIMD3(sum.x * sum.x, sum.x * sum.y, sum.y * sum.y) / count).direction
        }
    }

    /// The main axis of a symmetric matrix xx, xy, yy, and how much it stands out: 0 is not at all, 1 fully.
    static func mainAxis(_ m: SIMD3<Double>) -> (direction: SIMD2<Double>, clarity: Double) {
        let angle = 0.5 * atan2(2 * m.y, m.x - m.z)
        let spread = (((m.x - m.z) / 2) * ((m.x - m.z) / 2) + m.y * m.y).squareRoot()
        return (SIMD2(cos(angle), sin(angle)), spread / max((m.x + m.z) / 2, 1e-12))
    }

    /// The direction the fins under an overhang run in.
    func direction(_ region: OverhangMap.Region) -> SIMD2<Double> {
        var d: SIMD2<Double>
        if let typed = settings.direction {
            d = SIMD2(cos(typed * .pi / 180), sin(typed * .pi / 180))
        } else if region.area < 12, region.islands.count == 1, let fin = nearest(to: SIMD2(p: region.islands[0])) {
            // A single tip: beside a fin that is there already, so the two can be tied.
            d = fin.line.along
        } else if region.area < 60, region.islands.count > 1 {
            // Two lowest points close together: one fin through both.
            let low = region.islands.sorted { $0.z < $1.z }
            d = simd_normalize(SIMD2(p: low[1]) - SIMD2(p: low[0]))
        } else if region.tilt < OverhangMap.level {
            let lines = bridging(region)
            d = SIMD2(-lines.y, lines.x)
        } else {
            d = Self.mainAxis(region.slopes).direction
        }
        // Exactly along an axis where it is meant to be, and one way round.
        if abs(d.x) < 1e-6 { d = SIMD2(0, 1) } else if abs(d.y) < 1e-6 { d = SIMD2(1, 0) }
        return d.y < 0 ? -d : d
    }

    /// The fin nearest to a point, when it is near enough for a tie.
    func nearest(to p: SIMD2<Double>) -> FinDraft? {
        drafts.map { (fin: $0, away: distance(p, $0.line.point($0.from), $0.line.point($0.to))) }
            .filter { $0.away < settings.spacing * 1.7 }.min { $0.away < $1.away }?.fin
    }

    // MARK: Lines

    /// Something a row of fins is laid out from: a line that must have a fin, or a wall that needs none.
    struct Anchor {
        enum Kind { case wall, side, island }
        var offset: Double
        var kind: Kind
        /// How much of the outline it is for.
        var weight = 0.0
    }

    func lines(_ region: OverhangMap.Region, along: SIMD2<Double>) -> [Double] {
        let across = SIMD2(-along.y, along.x), half = settings.thickness / 2
        var low = Double.infinity, high = -Double.infinity
        for e in region.edges { let t = simd_dot(e.point, across); low = min(low, t); high = max(high, t) }
        for e in region.open { for p in [e.a, e.b] { let t = simd_dot(p, across); low = min(low, t); high = max(high, t) } }
        guard low < high else { return [(low + high) / 2].filter(\.isFinite) }

        var anchors: [Anchor] = []
        // A fin flush under every open side edge, whose line hangs along its whole length otherwise.
        for side in [-1.0, 1.0] {
            let edges = region.open.filter { !$0.isRising && simd_dot($0.outward, across) * side > cos(25 * .pi / 180) }
                .map { (outer: max(simd_dot($0.a, across) * side, simd_dot($0.b, across) * side), length: $0.length) }
                .sorted { $0.outer > $1.outer }
            var k = 0
            while k < edges.count {
                var length = edges[k].length, last = edges[k].outer
                let outer = last
                k += 1
                while k < edges.count, last - edges[k].outer < 1 { last = edges[k].outer; length += edges[k].length; k += 1 }
                if length >= Self.lip { anchors.append(Anchor(offset: (outer - half) * side, kind: .side, weight: length)) }
            }
        }
        // The outermost edges without one: a wall needs none, an underside that is rounded up gets it
        // where its level part ends (ribs do the rest), a corner that sticks out just inside.
        let nodes = region.nodes.lazy.map { map.nodes[Int($0)] }
        let core = nodes.filter { map.columns.triangles[Int($0.triangle)].slopeSize < OverhangMap.level }.map(\.z).min() ?? -.infinity
        // All of it that is in the first layer.
        let level = nodes.filter { $0.z < core + 0.18 }.map { simd_dot(map.point($0), across) }
        for (end, inward) in [(low, 1.0), (high, -1.0)] where !anchors.contains(where: { abs($0.offset - end) < half + 1.5 }) {
            if region.edges.contains(where: { $0.border.holds && abs(simd_dot($0.point, across) - end) < 1.5 }) {
                anchors.append(Anchor(offset: end, kind: .wall))
            } else if let last = inward > 0 ? level.min() : level.max(), abs(last - end) < (high - low) / 2,
                      !anchors.contains(where: { abs($0.offset - last) < closest }) {
                anchors.append(Anchor(offset: last + inward * half, kind: .side))
            } else {
                anchors.append(Anchor(offset: end + inward * min(3, (high - low) / 2), kind: .side))
            }
        }
        if let lowest = region.islands.min(by: { $0.z < $1.z }) {
            anchors.append(Anchor(offset: simd_dot(SIMD2(p: lowest), across), kind: .island))
        }

        // Too close together, the one that matters most stays.
        anchors.sort { $0.offset < $1.offset }
        var kept: [Anchor] = []
        for a in anchors {
            guard let last = kept.last, a.offset - last.offset < closest, a.kind != .wall, last.kind != .wall else { kept.append(a); continue }
            if last.kind == .side, a.kind == .side, high - low < closest + settings.thickness {
                kept[kept.count - 1] = Anchor(offset: (low + high) / 2, kind: .side)
            } else if a.kind == .island || (last.kind != .island && a.weight > last.weight) {
                kept[kept.count - 1] = a
            }
        }
        var offsets = Self.divided(kept, by: settings.spacing)
        // An island without a line takes the nearest one, when no edge needs it where it is.
        for island in region.islands {
            let t = simd_dot(SIMD2(p: island), across)
            guard let i = offsets.indices.min(by: { abs(offsets[$0] - t) < abs(offsets[$1] - t) }), abs(offsets[i] - t) > 0.05,
                  abs(offsets[i] - t) < closest, !kept.contains(where: { $0.offset == offsets[i] })
            else { continue }
            offsets[i] = t
        }
        moveToBed(&offsets, of: region, across: across, keeping: kept.map(\.offset))
        return offsets
    }

    /// Moves lines that run over the part a little aside when they then run over the bed, where a fin
    /// has a foot to stand on instead of toes.
    private func moveToBed(_ offsets: inout [Double], of region: OverhangMap.Region, across: SIMD2<Double>, keeping fixed: [Double]) {
        // Cells over the bed and in all, per 0.25 mm.
        var strips: [Int: (bed: Int, all: Int)] = [:]
        for i in region.nodes {
            let node = map.nodes[Int(i)]
            strips[Int((simd_dot(map.point(node), across) * 4).rounded()), default: (0, 0)].all += 1
            if node.isOverBed { strips[Int((simd_dot(map.point(node), across) * 4).rounded())]!.bed += 1 }
        }
        /// The share of a line over the bed, with room to the part beside it.
        func share(_ offset: Double) -> Double {
            let reach = settings.thickness / 2 + settings.sideGap
            let near = Int(((offset - reach) * 4).rounded(.down))...Int(((offset + reach) * 4).rounded(.up))
            return near.compactMap { strips[$0] }.map { Double($0.bed) / Double($0.all) }.min() ?? 0
        }
        for i in offsets.indices where !fixed.contains(offsets[i]) {
            let now = share(offsets[i])
            guard now < 0.9 else { continue }
            let low = i > 0 ? offsets[i - 1] : -.infinity, high = i + 1 < offsets.count ? offsets[i + 1] : .infinity
            let better = [0.5, -0.5, 1, -1, 1.5, -1.5, 2, -2].map { offsets[i] + $0 }.first {
                min($0 - low, high - $0) >= closest && max($0 - low, high - $0) <= max(settings.spacing * 1.25, high - low - settings.spacing)
                    && share($0) > now + 0.4
            }
            if let better { offsets[i] = better }
        }
    }

    /// A line to stand fins along, or the part of it to use.
    struct Row: Sendable {
        var line: FinLine
        var range = -Double.infinity...Double.infinity
        /// Meets the others in the middle of the star.
        var isCore = false
    }

    /// Rays from the middle of an overhang that slopes away from (a belly) or towards (a dome, a
    /// flange that widens upwards) one point, so every fin runs down the slope. More of them further
    /// out, where they would stand too far apart. Nil for any other overhang.
    func star(_ region: OverhangMap.Region) -> [Row]? {
        guard settings.direction == nil else { return nil }
        if region.tilt < OverhangMap.level { return round(region).map { star(region, around: $0) } }
        guard Self.mainAxis(region.slopes).clarity < 0.6 else { return nil }
        // The point all slopes point at best: each says which line it lies on.
        var m = simd_double2x2(0), b = SIMD2<Double>.zero, count = 0.0
        for i in region.nodes {
            let n = map.nodes[Int(i)], g = map.columns.triangles[Int(n.triangle)].slope, steepness = simd_length(g)
            guard steepness > OverhangMap.level else { continue }
            let side = SIMD2(-g.y, g.x) / steepness, p = map.point(n)
            let square = simd_double2x2(columns: (side * side.x, side * side.y))
            m += square
            b += square * p
            count += 1
        }
        guard count > 0, abs(m.determinant) > 1e-3 * count * count else { return nil }
        var middle = m.inverse * b
        if let lowest = region.islands.min(by: { $0.z < $1.z }), simd_distance(SIMD2(p: lowest), middle) < settings.spacing { middle = SIMD2(p: lowest) }
        var off = 0.0
        for i in region.nodes {
            let n = map.nodes[Int(i)], g = map.columns.triangles[Int(n.triangle)].slope, steepness = simd_length(g), d = map.point(n) - middle
            guard steepness > OverhangMap.level, simd_length(d) > map.cell else { continue }
            let sine = (d.x * g.y - d.y * g.x) / (simd_length(d) * steepness)
            off += sine * sine
        }
        // 0.5 is no better than any point.
        return off / count < 0.12 ? star(region, around: middle) : nil
    }

    /// The middle of a level overhang that is round: a wheel on its hub, a boss that hangs, the rim of a
    /// jar. The slicer may bridge it any way, so its fins point outwards and have arms (see `addArms`).
    private func round(_ region: OverhangMap.Region) -> SIMD2<Double>? {
        let edges = region.open.filter { !$0.isRising }, length = edges.reduce(0) { $0 + $1.length }
        guard length > 0 else { return nil }
        // Of the outline; a hole in it, or the hub, has the same middle.
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for e in edges { low = simd_min(low, simd_min(e.a, e.b)); high = simd_max(high, simd_max(e.a, e.b)) }
        let middle = (low + high) / 2
        // All of it as far out, and all round.
        var outer = edges.filter { simd_dot(($0.a + $0.b) / 2 - middle, $0.outward) > 0 }
        if outer.isEmpty { outer = edges }
        let away = outer.map { simd_distance(($0.a + $0.b) / 2, middle) }
        guard let least = away.min(), let most = away.max(), most < least * 1.1, outer.reduce(0, { $0 + $1.length }) > 2 * .pi * most * 0.75 else { return nil }
        return middle
    }

    private func star(_ region: OverhangMap.Region, around middle: SIMD2<Double>) -> [Row] {
        let farthest = region.nodes.reduce(0) { max($0, simd_distance(map.point(map.nodes[Int($1)]), middle)) }
        var rows: [Row] = []
        func ray(_ turn: Double, from start: Double, isCore: Bool = false) {
            var along = SIMD2(cos(turn), sin(turn))
            if abs(along.x) < 1e-9 { along.x = 0 } else if abs(along.y) < 1e-9 { along.y = 0 }
            let line = FinLine(along: along, offset: simd_dot(middle, SIMD2(-along.y, along.x)))
            rows.append(Row(line: line, range: simd_dot(middle, along) + start...Double.infinity, isCore: isCore))
        }
        // As many rays as the outside needs, halved inwards while there are more than a handful.
        let outside = max(4, 2 * .pi * farthest / settings.spacing)
        var halvings = 0
        while outside / Double(2 << halvings) >= 5 { halvings += 1 }
        var rays = Int((outside / Double(1 << halvings)).rounded(.up))
        // Through the middle where the overhang has one, crossing there: a star stands by itself.
        // Elsewhere from where they have room beside each other.
        let hasMiddle = region.nodes.contains { simd_distance(map.point(map.nodes[Int($0)]), middle) < max(map.cell * 2, Self.smallHole / 2 + map.cell) }
        if hasMiddle, rays <= 4 {
            // Straight through, both ways, also under a pilot hole.
            return [SIMD2(1, 0), SIMD2(0, 1)].map { Row(line: FinLine(along: $0, offset: simd_dot(middle, SIMD2(-$0.y, $0.x))), isCore: true) }
        }
        if hasMiddle {
            rays += rays % 2
            rows.append(Row(line: FinLine(along: SIMD2(1, 0), offset: middle.y), isCore: true))
        }
        let turn = 2 * Double.pi / Double(rays)
        for k in 0..<rays where !hasMiddle || k % (rays / 2) != 0 {
            ray(turn * Double(k), from: hasMiddle ? 0 : closest / (2 * sin(turn / 2)), isCore: hasMiddle)
        }
        for _ in 0..<halvings {
            let start = settings.spacing * Double(rays) / (2 * .pi)
            if start < farthest - 3 { for k in 0..<rays { ray(2 * .pi * (Double(k) + 0.5) / Double(rays), from: start) } }
            rays *= 2
        }
        return rows
    }
}
