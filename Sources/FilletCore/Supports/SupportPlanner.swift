import FilletKernel
import Foundation
import simd

/// Decides where fins go under the overhangs of an ``OverhangMap`` and what they look like. Pure
/// geometry on meshes; docs/snap-off-supports.md says what it is after and why.
struct SupportPlanner {
    let map: OverhangMap
    let settings: SupportSettings

    private var plan = SupportPlan()
    private var drafts: [Draft] = []

    /// A lip that reaches out less than this prints in the air.
    static let lip = 2.0
    /// Lowest a fin may be.
    static let minimumHeight = 0.6
    /// Every corner of an overhang's outline is to be this near a contact point (Bambu Studio warns past 6.5).
    static let cornerReach = 6.0
    /// Farthest apart the contact points under a fin that stands on the part.
    static let footToothSpacing = 3.0
    static let footHeight = 0.4
    /// How far the contact points at a free end stay back from it. Right at the edge they can turn the
    /// slicer's lines along the fins (measured), and leave their mark where it shows.
    static let toothInset = 1.5
    /// Steeper than this (rise over run, 4°) a tooth touches the overhang's outer wall in layer after
    /// layer and welds to it, so there it only has one edge to touch with.
    static let toothSlope = 0.07

    static func plan(_ map: OverhangMap, _ settings: SupportSettings) -> SupportPlan {
        var planner = SupportPlanner(map: map, settings: settings)
        planner.run()
        return planner.plan
    }

    private init(map: OverhangMap, settings: SupportSettings) {
        self.map = map
        self.settings = settings
    }

    /// The nearest two fins side by side may stand, middle to middle.
    private var closest: Double { settings.thickness + 2 * settings.sideGap }

    private mutating func run() {
        // The biggest overhang first: smaller ones fit their fins around it.
        let order = map.regions.indices.sorted { (map.regions[$1].area, $0) < (map.regions[$0].area, $1) }
        plan.overhangs = map.regions.indices.map { SupportPlan.Overhang(region: $0, outcome: .leftOut(.noRoom)) }
        for r in order {
            let region = map.regions[r]
            if let reason = leftOut(region) {
                plan.overhangs[r].outcome = .leftOut(reason)
                continue
            }
            let count = drafts.count
            support(r)
            if drafts.count > count { plan.overhangs[r].outcome = .carried(fins: drafts.count - count) }
        }
        plan.fins = drafts.indices.map { finished($0) }
    }

    // MARK: What needs none

    private func leftOut(_ region: OverhangMap.Region) -> SupportsReport.LeftOut? {
        if region.islands.isEmpty, region.reach.isFinite {
            if isBridge(region) { return .bridge }
            if region.reach < Self.lip { return .lip }
        }
        return region.isLow ? .tooLow : nil
    }

    /// Whether the slicer can lay lines across it that start and end on something solid, none longer
    /// than the spacing.
    private func isBridge(_ region: OverhangMap.Region) -> Bool {
        if region.reach > settings.spacing / 2 + map.cell { return false }
        let lines = bridging(region), across = SIMD2(-lines.y, lines.x)
        // The overhang as rows of cells along the lines.
        var rows: [Int: [Double]] = [:]
        for i in region.nodes {
            let p = map.point(map.nodes[Int(i)])
            rows[Int((simd_dot(p, across) / map.cell).rounded()), default: []].append(simd_dot(p, lines))
        }
        var ends: [Int: [(Double, Bool)]] = [:]
        for e in region.edges where abs(simd_dot(e.outward, lines)) > 0.5 {
            let row = Int((simd_dot(e.point, across) / map.cell).rounded())
            for r in row - 1...row + 1 { ends[r, default: []].append((simd_dot(e.point, lines), e.border.holds)) }
        }
        var loose = 0, total = 0
        for (row, unsorted) in rows {
            let s = unsorted.sorted()
            var from = s[0]
            for (k, value) in s.enumerated() where k + 1 == s.count || s[k + 1] - value > map.cell * 2.2 {
                total += 1
                func isHeld(_ end: Double) -> Bool {
                    ends[row]?.min { abs($0.0 - end) < abs($1.0 - end) }.map { $0.1 && abs($0.0 - end) < map.cell * 2.5 } ?? false
                }
                if value - from + map.cell > settings.spacing || !isHeld(from) || !isHeld(value) { loose += 1 }
                if k + 1 < s.count { from = s[k + 1] }
            }
        }
        return loose <= total / 20
    }

    // MARK: Direction

    /// The direction the slicer lays the first layer's lines in over a level overhang, as Bambu
    /// Studio's `detect_bridging_direction`: along the open edge that leaves the fewest line ends in
    /// the air, or the shortest way across without open edges.
    private func bridging(_ region: OverhangMap.Region) -> SIMD2<Double> {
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
        // On a tie, lines along what holds the overhang: fins then stick out from it and are shortest.
        func alongHeld(_ d: SIMD2<Double>) -> Double {
            region.edges.reduce(0) { sum, e in
                guard e.border.holds else { return sum }
                return sum + (held(near: e, in: region).map { abs(simd_dot($0, d)) } ?? 0)
            }
        }
        guard let best = candidates.indices.min(by: { costs[$0] < costs[$1] }) else { return SIMD2(1, 0) }
        // Nearly the same direction isn't a tie.
        let tied = candidates.indices.filter {
            $0 == best || (costs[$0] <= least * 1.03 + 0.5 && abs(simd_dot(candidates[$0], candidates[best])) < 0.9)
        }
        return tied.map { candidates[$0] }.max { alongHeld($0) < alongHeld($1) } ?? candidates[best]
    }

    /// Which way the held edge runs at `e`: only told apart along the map's own axes, which is enough for a tie.
    private func held(near e: OverhangMap.EdgePoint, in region: OverhangMap.Region) -> SIMD2<Double>? {
        let near = region.edges.filter { $0.border.holds && simd_distance($0.point, e.point) < map.cell * 3 }
        guard near.count > 2 else { return nil }
        let middle = near.reduce(SIMD2<Double>.zero) { $0 + $1.point } / Double(near.count)
        var spread = SIMD3<Double>.zero
        for n in near { let d = n.point - middle; spread += SIMD3(d.x * d.x, d.x * d.y, d.y * d.y) }
        return Self.mainAxis(spread).direction
    }

    /// The main axis of a symmetric matrix xx, xy, yy, and how much it stands out: 0 is not at all, 1 fully.
    private static func mainAxis(_ m: SIMD3<Double>) -> (direction: SIMD2<Double>, clarity: Double) {
        let angle = 0.5 * atan2(2 * m.y, m.x - m.z)
        let spread = (((m.x - m.z) / 2) * ((m.x - m.z) / 2) + m.y * m.y).squareRoot()
        return (SIMD2(cos(angle), sin(angle)), spread / max((m.x + m.z) / 2, 1e-12))
    }

    /// The direction the fins under an overhang run in.
    private func direction(_ region: OverhangMap.Region) -> SIMD2<Double> {
        var d: SIMD2<Double>
        if let typed = settings.direction {
            d = SIMD2(cos(typed * .pi / 180), sin(typed * .pi / 180))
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

    // MARK: Lines

    /// Something a row of fins is laid out from: a line that must have a fin, or a wall that needs none.
    private struct Anchor {
        enum Kind { case wall, side, island }
        var offset: Double
        var kind: Kind
        /// How much of the outline it is for.
        var weight = 0.0
    }

    private func lines(_ region: OverhangMap.Region, along: SIMD2<Double>) -> [Double] {
        let across = SIMD2(-along.y, along.x), half = settings.thickness / 2
        var low = Double.infinity, high = -Double.infinity
        for e in region.edges { let t = simd_dot(e.point, across); low = min(low, t); high = max(high, t) }
        for e in region.open { for p in [e.a, e.b] { let t = simd_dot(p, across); low = min(low, t); high = max(high, t) } }
        guard low < high else { return [(low + high) / 2].filter(\.isFinite) }

        var anchors: [Anchor] = []
        // A fin flush under every open side edge, whose line hangs along its whole length otherwise.
        for side in [-1.0, 1.0] {
            let edges = region.open.filter { simd_dot($0.outward, across) * side > cos(25 * .pi / 180) }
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
        // The outermost edges that need no fin of their own: a wall, or a corner that sticks out.
        for (end, inward) in [(low, 1.0), (high, -1.0)] where !anchors.contains(where: { abs($0.offset - end) < half + 1.5 }) {
            let isHeld = region.edges.contains { $0.border.holds && abs(simd_dot($0.point, across) - end) < 1.5 }
            anchors.append(isHeld ? Anchor(offset: end, kind: .wall)
                : Anchor(offset: end + inward * min(3, (high - low) / 2), kind: .side))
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
        var offsets = kept.filter { $0.kind != .wall }.map(\.offset)
        for (a, b) in zip(kept, kept.dropFirst()) {
            let n = Int(((b.offset - a.offset) / settings.spacing - 1e-6).rounded(.up))
            guard n > 1 else { continue }
            offsets += (1..<n).map { a.offset + (b.offset - a.offset) * Double($0) / Double(n) }
        }
        offsets.sort()
        // An island without a line takes the nearest one, when no edge needs it where it is.
        for island in region.islands {
            let t = simd_dot(SIMD2(p: island), across)
            guard let i = offsets.indices.min(by: { abs(offsets[$0] - t) < abs(offsets[$1] - t) }), abs(offsets[i] - t) > 0.05,
                  abs(offsets[i] - t) < closest, !kept.contains(where: { $0.offset == offsets[i] })
            else { continue }
            offsets[i] = t
        }
        return offsets
    }

    /// A line to stand fins along, or the part of it to use.
    private struct Row: Sendable {
        var line: FinLine
        var range = -Double.infinity...Double.infinity
    }

    /// Rays from the middle of an overhang that slopes away from (a belly) or towards (a dome, a
    /// flange that widens upwards) one point, so every fin runs down the slope. More of them further
    /// out, where they would stand too far apart. Nil for any other overhang.
    private func star(_ region: OverhangMap.Region) -> [Row]? {
        guard settings.direction == nil, region.tilt >= OverhangMap.level, Self.mainAxis(region.slopes).clarity < 0.6 else { return nil }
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
        var off = 0.0, farthest = 0.0
        for i in region.nodes {
            let n = map.nodes[Int(i)], g = map.columns.triangles[Int(n.triangle)].slope, steepness = simd_length(g), d = map.point(n) - middle
            farthest = max(farthest, simd_length(d))
            guard steepness > OverhangMap.level, simd_length(d) > map.cell else { continue }
            let sine = (d.x * g.y - d.y * g.x) / (simd_length(d) * steepness)
            off += sine * sine
        }
        // 0.5 is no better than any point.
        guard off / count < 0.12 else { return nil }

        var rows: [Row] = []
        func ray(_ turn: Double, from start: Double) {
            var along = SIMD2(cos(turn), sin(turn))
            if abs(along.x) < 1e-9 { along.x = 0 } else if abs(along.y) < 1e-9 { along.y = 0 }
            let line = FinLine(along: along, offset: simd_dot(middle, SIMD2(-along.y, along.x)))
            rows.append(Row(line: line, range: simd_dot(middle, along) + start...Double.infinity))
        }
        // As many rays as the outside needs, halved inwards while there are more than a handful.
        let outside = max(4, 2 * .pi * farthest / settings.spacing)
        var halvings = 0
        while outside / Double(2 << halvings) >= 5 { halvings += 1 }
        var rays = Int((outside / Double(1 << halvings)).rounded(.up))
        // One right through the middle where the overhang has one, the rest from where they have room
        // beside each other.
        let hasMiddle = region.nodes.contains { simd_distance(map.point(map.nodes[Int($0)]), middle) < map.cell * 2 }
        if hasMiddle {
            rays += rays % 2
            rows.append(Row(line: FinLine(along: SIMD2(1, 0), offset: middle.y)))
        }
        let turn = 2 * Double.pi / Double(rays)
        for k in 0..<rays where !hasMiddle || k % (rays / 2) != 0 { ray(turn * Double(k), from: closest / (2 * sin(turn / 2))) }
        for _ in 0..<halvings {
            let start = settings.spacing * Double(rays) / (2 * .pi)
            if start < farthest - 3 { for k in 0..<rays { ray(2 * .pi * (Double(k) + 0.5) / Double(rays), from: start) } }
            rays *= 2
        }
        return rows
    }

    // MARK: Shaping

    /// A stretch of a fin between two places where its outline may turn.
    private struct Piece: Sendable {
        var from, to: Double
        /// Bottom and top of the fin, and the surfaces below and above it, at both ends.
        var low, high, floor, roof: SIMD2<Double>
        /// Under the overhang it is for, not beside it.
        var isWanted: Bool
        /// Whether the overhang is level enough for teeth that touch all along.
        var isLevel = false

        /// One room from end to end, high enough all along. The two ends may lie in rooms above each other.
        var isPassable: Bool { min(high.x, high.y) - max(low.x, low.y) >= SupportPlanner.minimumHeight }

        func at(_ s: Double, _ value: SIMD2<Double>) -> Double {
            to > from ? value.x + (value.y - value.x) * min(max((s - from) / (to - from), 0), 1) : value.x
        }

        mutating func cut(from a: Double, to b: Double) {
            let old = self
            low = SIMD2(old.at(a, low), old.at(b, low))
            high = SIMD2(old.at(a, high), old.at(b, high))
            floor = SIMD2(old.at(a, floor), old.at(b, floor))
            roof = SIMD2(old.at(a, roof), old.at(b, roof))
            from = a
            to = b
        }
    }

    /// A fin before its outline is drawn.
    private struct Draft: Sendable {
        var region: Int
        var line: FinLine
        var pieces: [Piece]
        var teeth: [Double]
        var footTeeth: [Double]

        var from: Double { pieces[0].from }
        var to: Double { pieces[pieces.count - 1].to }
        var bottom: Double { pieces.reduce(.infinity) { min($0, $1.low.x, $1.low.y) } }
        var top: Double { pieces.reduce(-.infinity) { max($0, $1.high.x, $1.high.y) } }
        /// The part of it under the overhang.
        var wanted: ClosedRange<Double> {
            let under = pieces.filter(\.isWanted)
            return under.isEmpty ? from...to : under[0].from...under[under.count - 1].to
        }

        /// The lowest (`sign` 1) or highest (−1) height of one of the pieces' surfaces over a stretch.
        func nearest(_ surface: KeyPath<Piece, SIMD2<Double>>, from: Double, to: Double, sign: Double) -> Double {
            var nearest = Double.infinity
            for p in pieces where p.to > from + 1e-9 && p.from < to - 1e-9 {
                for s in [max(p.from, from), min(p.to, to)] { nearest = min(nearest, p.at(s, p[keyPath: surface]) * sign) }
            }
            return nearest * sign
        }

        /// Height of one of the pieces' surfaces at `s`; the worst of both where it jumps.
        func value(_ s: Double, _ of: KeyPath<Piece, SIMD2<Double>>, _ worst: (Double, Double) -> Double) -> Double? {
            var found: Double?
            for p in pieces where p.from - 1e-9 <= s && p.to + 1e-9 >= s {
                let z = p.at(s, p[keyPath: of])
                found = found.map { worst($0, z) } ?? z
            }
            return found
        }
    }

    private mutating func support(_ r: Int) {
        let region = map.regions[r], along = direction(region)
        let rows = star(region) ?? lines(region, along: along).map { Row(line: FinLine(along: along, offset: $0)) }
        let standing = drafts
        var found = [[Draft]](repeating: [], count: rows.count)
        found.withUnsafeMutableBufferPointer { buffer in
            let out = Slots(buffer)
            let planner = self
            DispatchQueue.concurrentPerform(iterations: rows.count) { i in
                out.buffer[i] = planner.fins(r, rows[i].line, within: rows[i].range, around: standing)
            }
        }
        for fins in found { drafts += fins }

        // Every lowest point on a tooth, then every corner of the outline near one.
        for island in region.islands where !drafts.contains(where: { $0.region == r && isUnder($0, island) }) {
            addShort(r, along: along, at: island, inset: [0])
        }
        let half = settings.thickness / 2
        var tried: [SIMD3<Double>] = []
        for corner in region.corners.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) where !isHeld(corner, r) {
            // A curved edge has a corner every facet: what failed at one fails at the next.
            if tried.contains(where: { simd_distance($0, corner) < 2 }) { continue }
            if addTooth(near: corner, r) { continue }
            tried.append(corner)
            // Level with the edge first, then further in.
            let across = SIMD2(-along.y, along.x), inside = side(of: corner, region, across)
            addShort(r, along: along, at: corner, inset: [half, half + 0.4, half + 1, half + 2, half + 3].map { $0 * inside })
            if !isHeld(corner, r) { plan.overhangs[r].loose.append(corner) }
        }
    }

    /// Lets `concurrentPerform` write each line's fins to a place of its own.
    private struct Slots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<[Draft]>
        init(_ buffer: UnsafeMutableBufferPointer<[Draft]>) { self.buffer = buffer }
    }

    /// Which way the overhang lies from a point on its outline: 1 or −1 along `across`.
    private func side(of corner: SIMD3<Double>, _ region: OverhangMap.Region, _ across: SIMD2<Double>) -> Double {
        let near = region.open.filter { min(simd_distance($0.a, SIMD2(p: corner)), simd_distance($0.b, SIMD2(p: corner))) < 0.01 }
        return near.reduce(0) { $0 + simd_dot($1.outward, across) * $1.length } > 0 ? -1 : 1
    }

    private func isUnder(_ d: Draft, _ island: SIMD3<Double>) -> Bool {
        let p = SIMD2(p: island), s = simd_dot(p, d.line.along), t = simd_dot(p, d.line.across) - d.line.offset
        return abs(t) <= settings.thickness / 2 && d.teeth.contains { abs($0 - s) <= settings.toothWidth / 2 + 0.05 }
    }

    private func isHeld(_ corner: SIMD3<Double>, _ r: Int) -> Bool {
        let p = SIMD2(p: corner)
        for d in drafts where d.region == r {
            for s in d.teeth where simd_distance(d.line.point(s), p) <= Self.cornerReach { return true }
        }
        return map.node(at: p, z: corner.z).map { map.nodes[$0].reach + map.cell <= Self.cornerReach } ?? false
    }

    /// Gives a fin that already passes near a corner one more tooth there.
    private mutating func addTooth(near corner: SIMD3<Double>, _ r: Int) -> Bool {
        let p = SIMD2(p: corner), half = settings.toothWidth / 2
        for i in drafts.indices where drafts[i].region == r {
            let d = drafts[i], under = d.wanted
            // Back from the end where there is length for it.
            let length = under.upperBound - under.lowerBound, back = half + min(Self.toothInset, max(0, length / 2 - half))
            guard length > settings.toothWidth else { continue }
            let s = min(max(simd_dot(p, d.line.along), under.lowerBound + back), under.upperBound - back)
            guard simd_distance(d.line.point(s), p) <= Self.cornerReach, !d.teeth.contains(where: { abs($0 - s) < settings.toothWidth + 0.4 }),
                  hasContact(d, s)
            else { continue }
            drafts[i].teeth.append(s)
            drafts[i].teeth.sort()
            return true
        }
        return false
    }

    /// Stands a short fin right by a point no other fin reaches, on the first line that has room.
    private mutating func addShort(_ r: Int, along: SIMD2<Double>, at p: SIMD3<Double>, inset: [Double]) {
        let across = SIMD2(-along.y, along.x), s = simd_dot(SIMD2(p: p), along), t = simd_dot(SIMD2(p: p), across)
        for shift in inset {
            let fins = fins(r, FinLine(along: along, offset: t + shift), around: drafts, near: s)
            guard let best = fins.min(by: { gap($0) < gap($1) }), gap(best) < Self.cornerReach / 2 else { continue }
            drafts.append(best)
            return
        }
        func gap(_ d: Draft) -> Double { d.teeth.reduce(.infinity) { min($0, abs($1 - s)) } }
    }

    /// The fins along one line under an overhang: one for every stretch with room. With `near`, only
    /// as long as it takes to stand there.
    private func fins(_ r: Int, _ line: FinLine, within range: ClosedRange<Double> = -Double.infinity...Double.infinity, around others: [Draft],
                      near: Double? = nil) -> [Draft] {
        // Room beside the overhang for a short fin to go on into.
        let margin = max(4, (map.columns.high.z - map.bed) / 7) + 1
        let blocks = others.compactMap { block($0, line) }
        return map.stretches(under: r, along: line, halfWidth: settings.thickness / 2, apart: 2 * margin).flatMap { stretch -> [Draft] in
            let from = max(max(stretch.lowerBound, near.map { $0 - 2 * margin } ?? -.infinity) - margin, range.lowerBound)
            let to = min(min(stretch.upperBound, near.map { $0 + 2 * margin } ?? .infinity) + margin, range.upperBound)
            guard from < to else { return [] }
            let section = FinSection(line: line, from: from, to: to, region: r, map: map, settings: settings, blocks: blocks)
            return fins(r, line, cells: section.cells, near: near)
        }
    }

    private func fins(_ r: Int, _ line: FinLine, cells: [FinSection.Cell], near: Double?) -> [Draft] {
        let region = map.regions[r]

        // Stretches under the overhang that hang together.
        struct Run { var first, last: Int; var pieces: [Piece] }
        var runs: [Run] = []
        for (i, cell) in cells.enumerated() {
            guard let a = cell.start.wanted, let b = cell.end.wanted else { continue }
            let piece = piece(cell, cell.start.rooms[a], cell.end.rooms[b], isWanted: true)
            guard piece.isPassable else { continue }
            if let last = runs.indices.last, runs[last].last == i - 1, joins(runs[last].pieces[runs[last].pieces.count - 1], piece) {
                runs[last].last = i
                runs[last].pieces.append(piece)
            } else {
                runs.append(Run(first: i, last: i, pieces: [piece]))
            }
        }
        // A small hole in the overhang doesn't break the fin.
        var k = 0
        while k + 1 < runs.count {
            let a = runs[k], b = runs[k + 1], end = a.pieces[a.pieces.count - 1]
            var between: [Piece] = []
            var last = end
            let top = min(end.high.y, b.pieces[0].high.x)
            if cells[b.first].start.s - end.to < 3 {
                for i in a.last + 1..<b.first {
                    guard let next = follow(cells[i], from: last, forward: true, top: top) else { break }
                    between.append(next)
                    last = next
                }
            }
            if between.count == b.first - a.last - 1, !between.isEmpty, joins(last, b.pieces[0]) {
                runs[k] = Run(first: a.first, last: b.last, pieces: a.pieces + between + b.pieces)
                runs.remove(at: k + 1)
            } else {
                k += 1
            }
        }

        let islands = region.islands.compactMap { p -> Double? in
            abs(simd_dot(SIMD2(p: p), line.across) - line.offset) <= settings.thickness / 2 ? simd_dot(SIMD2(p: p), line.along) : nil
        }
        var result: [Draft] = []
        for (k, var run) in runs.enumerated() {
            // Keeps off the fin before it on this line, which may have been lengthened, and the next one.
            let earliest = result.last.map { $0.to + settings.sideGap } ?? -.infinity
            let latest = k + 1 < runs.count ? runs[k + 1].pieces[0].from - settings.sideGap : .infinity
            Self.trim(&run.pieces, from: earliest, to: latest)
            guard !run.pieces.isEmpty else { continue }
            let start = run.pieces[0].from, end = run.pieces[run.pieces.count - 1].to
            let below = islands.filter { $0 >= start && $0 <= end }
            if let near, near < start - 3 || near > end + 3 { continue }
            // Nowhere far enough from what holds the overhang: a lip, or the end of a bridge.
            if below.isEmpty, near == nil, reach(line, start, end, run.pieces) < Self.lip { continue }

            // A short fin topples: it goes on beside the overhang.
            var draft = Draft(region: r, line: line, pieces: run.pieces, teeth: [], footTeeth: [])
            let length = max(4, (draft.top - draft.bottom) / 7)
            var isHeldAtStart = map.isHeld(at: line.point(start - 0.05), z: run.pieces[0].roof.x, outward: -line.along)
            var isHeldAtEnd = map.isHeld(at: line.point(end + 0.05), z: run.pieces[run.pieces.count - 1].roof.y, outward: line.along)
            if let near, end - start > length * 1.5 {
                // Only the bit by the point it is for.
                let a = min(max(near - length / 2, start), end - length), b = a + length
                isHeldAtStart = isHeldAtStart || a > start
                isHeldAtEnd = isHeldAtEnd || b < end
                Self.trim(&run.pieces, from: a, to: b)
            } else if end - start < length {
                lengthen(&run.pieces, first: run.first, last: run.last, cells, to: length, within: earliest...latest)
            }
            draft.pieces = run.pieces

            draft.teeth = topTeeth(draft, isHeldAtStart: isHeldAtStart, isHeldAtEnd: isHeldAtEnd, islands: below)
            draft.footTeeth = footTeeth(draft)
            let isOnBed = draft.pieces.contains { $0.low.x == map.bed && $0.to - $0.from > 1e-3 }
            guard !draft.teeth.isEmpty, isOnBed || !draft.footTeeth.isEmpty else { continue }
            result.append(draft)
        }
        return result
    }

    private func piece(_ cell: FinSection.Cell, _ a: FinSection.Room, _ b: FinSection.Room, isWanted: Bool) -> Piece {
        func top(_ room: FinSection.Room, _ cap: Double?) -> Double { min(room.high, cap.map { $0 - settings.gap } ?? .infinity) }
        return Piece(from: cell.start.s, to: cell.end.s, low: SIMD2(a.low, b.low), high: SIMD2(top(a, cell.start.cap), top(b, cell.end.cap)),
                     floor: SIMD2(a.floor, b.floor), roof: SIMD2(a.roof, b.roof), isWanted: isWanted,
                     isLevel: isWanted && max(cell.start.tilt, cell.end.tilt) <= Self.toothSlope)
    }

    /// Whether a fin can go on from `a` into `b`.
    private func joins(_ a: Piece, _ b: Piece) -> Bool {
        min(a.high.y, b.high.x) - max(a.low.y, b.low.x) >= Self.minimumHeight
    }

    /// The fin going on from `last` into a cell that isn't under the overhang, no higher than `top`.
    private func follow(_ cell: FinSection.Cell, from last: Piece, forward: Bool, top: Double) -> Piece? {
        let near = forward ? cell.start : cell.end, far = forward ? cell.end : cell.start
        let low = forward ? last.low.y : last.low.x
        func room(_ place: FinSection.Place, _ low: Double) -> FinSection.Room? {
            place.rooms.filter { min($0.high, top) - max($0.low, low) >= Self.minimumHeight }
                .max { min($0.high, top) - max($0.low, low) < min($1.high, top) - max($1.low, low) }
        }
        guard let a = room(near, low), let b = room(far, a.low) else { return nil }
        var piece = piece(cell, forward ? a : b, forward ? b : a, isWanted: false)
        piece.high = simd_min(piece.high, SIMD2(repeating: top))
        return piece.isPassable ? piece : nil
    }

    private func follow(_ cells: [FinSection.Cell], _ i: Int, from last: Piece, forward: Bool, top: Double) -> Piece? {
        cells.indices.contains(i) ? follow(cells[i], from: last, forward: forward, top: top) : nil
    }

    /// Leaves out what is before `from` and after `to`.
    private static func trim(_ pieces: inout [Piece], from: Double, to: Double) {
        pieces.removeAll { $0.to <= from + 1e-6 || $0.from >= to - 1e-6 }
        guard !pieces.isEmpty else { return }
        if pieces[0].from < from { pieces[0].cut(from: from, to: pieces[0].to) }
        let last = pieces.count - 1
        if pieces[last].to > to { pieces[last].cut(from: pieces[last].from, to: to) }
    }

    /// Makes a fin `length` long, half at each end where both have room, its top level there.
    private func lengthen(_ pieces: inout [Piece], first: Int, last: Int, _ cells: [FinSection.Cell], to length: Double,
                          within range: ClosedRange<Double>) {
        func grow(_ forward: Bool, by amount: Double) -> [Piece] {
            var added: [Piece] = []
            var from = forward ? pieces[pieces.count - 1] : pieces[0]
            let top = forward ? from.high.y : from.high.x
            var i = forward ? last + 1 : first - 1
            var left = min(amount, max(0, forward ? range.upperBound - from.to : from.from - range.lowerBound))
            while left > 1e-6, var next = follow(cells, i, from: from, forward: forward, top: top) {
                let size = next.to - next.from
                if size > left { next.cut(from: forward ? next.from : next.to - left, to: forward ? next.from + left : next.to) }
                left -= min(size, left)
                added.append(next)
                from = next
                i += forward ? 1 : -1
            }
            return added
        }
        let missing = length - (pieces[pieces.count - 1].to - pieces[0].from)
        func total(_ p: [Piece]) -> Double { p.reduce(0) { $0 + $1.to - $1.from } }
        let after = total(grow(true, by: missing)), before = total(grow(false, by: missing))
        // As even as the room allows.
        let forward = min(after, max(missing / 2, missing - before))
        let ahead = grow(true, by: forward), behind = grow(false, by: missing - total(ahead))
        pieces = behind.reversed() + pieces + ahead
    }

    /// The farthest a stretch of a line is from an edge that holds the overhang.
    private func reach(_ line: FinLine, _ from: Double, _ to: Double, _ pieces: [Piece]) -> Double {
        var farthest = 0.0
        let n = max(1, Int((to - from) / map.cell))
        for i in 0...n {
            let s = from + (to - from) * Double(i) / Double(n)
            guard let p = pieces.first(where: { $0.from <= s && $0.to >= s }), p.isWanted,
                  let node = map.node(at: line.point(s), z: p.at(s, p.roof))
            else { continue }
            farthest = max(farthest, map.nodes[node].reach)
        }
        return farthest
    }

    /// Another fin as something in the way along `line`: where it comes within the side gap.
    private func block(_ d: Draft, _ line: FinLine) -> FinSection.Block? {
        let half = settings.thickness / 2, side = settings.sideGap
        var points = [(d.from - side, -1.0), (d.to + side, -1.0), (d.to + side, 1.0), (d.from - side, 1.0)].map { s, t in
            let p = d.line.point(s) + d.line.across * t * (half + side)
            return SIMD2(simd_dot(p, line.along), simd_dot(p, line.across) - line.offset)
        }
        for sign in [1.0, -1.0] {
            var kept: [SIMD2<Double>] = []
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count], da = half - sign * a.y, db = half - sign * b.y
                if da >= 0 { kept.append(a) }
                if (da > 0 && db < 0) || (da < 0 && db > 0) { kept.append(a + (b - a) * (da / (da - db))) }
            }
            points = kept
            if points.isEmpty { return nil }
        }
        let from = points.reduce(.infinity) { min($0, $1.x) }, to = points.reduce(-.infinity) { max($0, $1.x) }
        return to - from > 1e-3 ? FinSection.Block(from: from, to: to, low: d.bottom, high: d.top) : nil
    }

    // MARK: Teeth

    /// The teeth that touch the overhang: a row under every level stretch and one under every lowest
    /// point. A fin with neither gets a single one near its lowest end, so it isn't a loose piece.
    private func topTeeth(_ d: Draft, isHeldAtStart: Bool, isHeldAtEnd: Bool, islands: [Double]) -> [Double] {
        let under = d.wanted, half = settings.toothWidth / 2
        var level: [(from: Double, to: Double)] = []
        for p in d.pieces where p.isLevel {
            if let last = level.last, p.from - last.to < 0.5 { level[level.count - 1].to = p.to } else { level.append((p.from, p.to)) }
        }
        var result: [Double] = []
        for span in level where span.to - span.from >= settings.toothWidth {
            let isFreeAtStart = !isHeldAtStart && span.from <= under.lowerBound + 1e-6
            let isFreeAtEnd = !isHeldAtEnd && span.to >= under.upperBound - 1e-6
            result += teeth(from: span.from, to: span.to, insetAtStart: isFreeAtStart ? Self.toothInset : 0,
                            insetAtEnd: isFreeAtEnd ? Self.toothInset : 0, through: islands, spacing: settings.toothSpacing)
                .compactMap { contact(d, $0, in: span.from...span.to) }
        }
        for s in islands where !result.contains(where: { abs($0 - s) < settings.toothWidth + 0.4 }) { result.append(s) }
        guard result.isEmpty else { return result.sorted() }
        let start = d.value(under.lowerBound, \.roof, min) ?? .infinity, end = d.value(under.upperBound, \.roof, min) ?? .infinity
        let length = under.upperBound - under.lowerBound, inset = min(half + 0.5, length / 2)
        return contact(d, start <= end ? under.lowerBound + inset : under.upperBound - inset, in: under).map { [$0] } ?? []
    }

    /// Middles of the teeth along a stretch: one at each end, less what to stay back from it, one
    /// through every given place, and no two farther apart than `spacing`.
    private func teeth(from: Double, to: Double, insetAtStart: Double, insetAtEnd: Double, through: [Double], spacing: Double) -> [Double] {
        let width = settings.toothWidth, half = width / 2, length = to - from
        // Too short to stay back from both ends and have two.
        guard length > insetAtStart + insetAtEnd + 2 * width + 0.4 else {
            let middle = (from + to + insetAtStart - insetAtEnd) / 2
            return through.first { $0 > from && $0 < to }.map { [$0] } ?? [min(max(middle, from + half), max(to - half, from + half))]
        }
        let first = from + half + insetAtStart, last = to - half - insetAtEnd
        var fixed = [first, last]
        for s in through where s > from && s < to {
            fixed.removeAll { abs($0 - s) < width + 0.4 }
            fixed.append(s)
        }
        fixed.sort()
        var all = fixed
        for (a, b) in zip(fixed, fixed.dropFirst()) {
            let n = Int(((b - a) / spacing - 1e-6).rounded(.up))
            if n > 1, (b - a) / Double(n) > width + 0.4 { all += (1..<n).map { a + (b - a) * Double($0) / Double(n) } }
        }
        return all.sorted()
    }

    /// Whether a tooth at `s` would touch the overhang, not stick up into a hole beside it.
    private func hasContact(_ d: Draft, _ s: Double) -> Bool {
        let half = settings.toothWidth / 2
        let above = [s - half, s, s + half].compactMap { p -> Double? in
            guard let roof = d.value(p, \.roof, min), let high = d.value(p, \.high, min) else { return nil }
            return roof - high
        }
        return above.contains { $0 <= settings.gap + 0.8 }
    }

    /// `s`, or the nearest place to it with something to touch.
    private func contact(_ d: Draft, _ s: Double, in range: ClosedRange<Double>) -> Double? {
        for shift in [0, 0.4, -0.4, 0.8, -0.8, 1.2, -1.2, 1.6, -1.6] where range.contains(s + shift) && hasContact(d, s + shift) { return s + shift }
        return nil
    }

    /// Teeth under the parts of a fin that stand on the part. None on a steep slope, which they would
    /// slide off, nor close to where the fin stands on the bed, which carries it.
    private func footTeeth(_ d: Draft) -> [Double] {
        var spans: [(from: Double, to: Double)] = []
        for p in d.pieces where p.low.x > map.bed + 1e-6 || p.low.y > map.bed + 1e-6 {
            if let last = spans.last, p.from - last.to < 1e-6 { spans[spans.count - 1].to = p.to } else { spans.append((p.from, p.to)) }
        }
        let half = settings.toothWidth / 2, near = 3.0
        var result: [Double] = []
        for span in spans {
            let isByBedAtStart = span.from > d.from + 1e-6, isByBedAtEnd = span.to < d.to - 1e-6
            if (isByBedAtStart || isByBedAtEnd), span.to - span.from < near { continue }
            result += teeth(from: span.from + (isByBedAtStart ? near : 0), to: span.to - (isByBedAtEnd ? near : 0), insetAtStart: 0,
                            insetAtEnd: 0, through: [], spacing: min(Self.footToothSpacing, settings.toothSpacing)).filter { s in
                let floors = [s - half, s, s + half].compactMap { d.value($0, \.floor, max) }, lows = [s - half, s, s + half].compactMap { d.value($0, \.low, max) }
                guard floors.count == 3, lows.count == 3 else { return false }
                return floors.max()! - floors.min()! <= settings.toothWidth * tan(50 * .pi / 180)
                    && zip(lows, floors).allSatisfy { $0 - $1 <= settings.gap + 0.8 }
            }
        }
        return result
    }

    // MARK: Drawing

    private func finished(_ i: Int) -> SupportPlan.Fin {
        let d = drafts[i]
        func tooth(_ s: Double, _ surface: KeyPath<Piece, SIMD2<Double>>, _ sign: Double) -> SupportPlan.Tooth {
            let p = d.line.point(s), half = settings.toothWidth / 2
            return SupportPlan.Tooth(s: s, width: settings.toothWidth, point: SIMD3(p.x, p.y, d.nearest(surface, from: s - half, to: s + half, sign: sign)))
        }
        return SupportPlan.Fin(
            line: d.line, thickness: settings.thickness, outline: outline(d, teeth: d.teeth, footTeeth: d.footTeeth),
            body: outline(d, teeth: [], footTeeth: []), teeth: d.teeth.map { tooth($0, \.roof, 1) },
            footTeeth: d.footTeeth.map { tooth($0, \.floor, -1) }, feet: feet(i), overhang: d.region)
    }

    private func outline(_ d: Draft, teeth: [Double], footTeeth: [Double]) -> [SIMD2<Double>] {
        let bottom = edge(d, teeth: footTeeth, \.low, \.floor, sign: -1), top = edge(d, teeth: teeth, \.high, \.roof, sign: 1)
        return Self.cleaned(bottom + top.reversed())
    }

    /// The top (`sign` 1) or bottom (−1) edge of a fin from start to end, reaching the surface at each tooth.
    private func edge(_ d: Draft, teeth: [Double], _ plain: KeyPath<Piece, SIMD2<Double>>, _ surface: KeyPath<Piece, SIMD2<Double>>,
                      sign: Double) -> [SIMD2<Double>] {
        let half = settings.toothWidth / 2
        var points: [SIMD2<Double>] = []
        func add(_ from: Double, _ to: Double, _ value: KeyPath<Piece, SIMD2<Double>>, atLeast: Double? = nil) {
            guard to - from > 1e-6 else { return }
            var part: [SIMD2<Double>] = []
            for p in d.pieces where p.to > from + 1e-9 && p.from < to - 1e-9 {
                let a = max(p.from, from), b = min(p.to, to)
                func height(_ s: Double) -> Double {
                    let z = p.at(s, p[keyPath: value])
                    return atLeast.map { max(z * sign, $0 * sign) * sign } ?? z
                }
                let start = SIMD2(a, height(a))
                if part.last.map({ abs($0.y - start.y) > 1e-6 }) ?? true { part.append(start) }
                // Where the tooth's level top runs into the fin's sloping one.
                if let atLeast {
                    let za = (p.at(a, p[keyPath: value]) - atLeast) * sign, zb = (p.at(b, p[keyPath: value]) - atLeast) * sign
                    if za * zb < 0 { part.append(SIMD2(a + (b - a) * za / (za - zb), atLeast)) }
                }
                part.append(SIMD2(b, height(b)))
            }
            // A steep step stays as it is: its smallest shift sideways would be a big one in height.
            var first = 0
            for i in part.indices.dropFirst() where abs(part[i].y - part[i - 1].y) > max(0.02, 3 * (part[i].x - part[i - 1].x)) {
                points += Self.simplified(Array(part[first..<i]), sign: sign)
                first = i
            }
            points += Self.simplified(Array(part[first...]), sign: sign)
        }
        var s = d.from
        for t in teeth.sorted() {
            let a = max(t - half, d.from), b = min(t + half, d.to)
            guard a >= s - 1e-9 else { continue }
            add(s, a, plain)
            // As high as the surface is nearest, and no higher: level under a slope, where only its
            // upper edge touches, and not up the side of a horn or into a hole.
            add(a, b, plain, atLeast: d.nearest(surface, from: a, to: b, sign: sign))
            s = b
        }
        add(s, d.to, plain)
        return points
    }

    /// Fewer points along an edge, never closer to the part than it was: moved away by what
    /// simplifying brought it nearer.
    private static func simplified(_ points: [SIMD2<Double>], sign: Double) -> [SIMD2<Double>] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            var farthest = 0.0, at = a
            for i in a + 1..<b {
                let d = distance(points[i], points[a], points[b])
                if d > farthest { farthest = d; at = i }
            }
            guard farthest > 0.01 else { continue }
            keep[at] = true
            stack += [(a, at), (at, b)]
        }
        var result = points.indices.filter { keep[$0] }.map { points[$0] }
        var nearer = 0.0, k = 0
        for p in points {
            while k + 2 < result.count, result[k + 1].x < p.x { k += 1 }
            let a = result[k], b = result[k + 1]
            let z = b.x - a.x > 1e-12 ? a.y + (b.y - a.y) * min(max((p.x - a.x) / (b.x - a.x), 0), 1) : a.y
            nearer = max(nearer, (z - p.y) * sign)
        }
        if nearer > 1e-9 { for i in result.indices { result[i].y -= nearer * sign } }
        return result
    }

    /// Without repeated points and points on a straight line.
    private static func cleaned(_ points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        var result: [SIMD2<Double>] = []
        for p in points where result.last.map({ simd_distance($0, p) > 1e-4 }) ?? true { result.append(p) }
        while result.count > 1, simd_distance(result[0], result[result.count - 1]) <= 1e-4 { result.removeLast() }
        var i = 0
        while result.count > 3, i < result.count {
            let a = result[(i + result.count - 1) % result.count], b = result[i], c = result[(i + 1) % result.count]
            if distance(b, a, c) < 1e-6 { result.remove(at: i) } else { i += 1 }
        }
        return result
    }

    // MARK: Feet

    /// Strips on the bed along the stretches of a fin that stand on it, as wide as asked and as the
    /// part and the other fins leave room for.
    private func feet(_ i: Int) -> [SupportPlan.Foot] {
        let d = drafts[i], half = settings.thickness / 2
        let wanted = (settings.foot ?? min(max((d.top - map.bed) / 6, 3), 6)) / 2
        guard wanted > half + 0.2 else { return [] }
        let others = drafts.indices.filter { $0 != i && drafts[$0].bottom < map.bed + Self.footHeight + settings.sideGap }.map { drafts[$0] }
        /// How far to the side a foot can go at `s`.
        func room(_ s: Double) -> Double {
            let p = d.line.point(s)
            var width = wanted
            for o in others {
                // Half the way to the other's middle each, less half a side gap.
                width = min(width, (distance(p, o.line.point(o.from), o.line.point(o.to)) - settings.sideGap) / 2)
            }
            // Also ahead and behind: a foot's corner may be nearer to a round part than its side.
            let around = [0, settings.sideGap - 0.01, 0.01 - settings.sideGap].map { d.line.along * $0 }
            for side in [1.0, -1.0] {
                var t = half
                while t < width + settings.sideGap {
                    t += 0.2
                    let q = p + d.line.across * side * t
                    guard around.allSatisfy({ map.columns.isFree(at: q + $0, from: map.bed + 1e-3, to: map.bed + Self.footHeight + settings.gap) })
                    else { width = min(width, t - 0.2 - settings.sideGap); break }
                }
            }
            return width
        }
        var feet: [SupportPlan.Foot] = []
        var spans: [(from: Double, to: Double)] = []
        for p in d.pieces where p.low.x <= map.bed + 1e-6 && p.low.y <= map.bed + 1e-6 {
            if let last = spans.last, p.from - last.to < 1e-6 { spans[spans.count - 1].to = p.to } else { spans.append((p.from, p.to)) }
        }
        for span in spans where span.to - span.from > 0.5 {
            // Parts of the span with about the same room, each as wide as its narrowest place.
            let n = max(1, Int((span.to - span.from) / 0.5))
            let step = (span.to - span.from) / Double(n)
            let widths = (0...n).map { room(span.from + step * Double($0)) }
            var k = 0
            while k < n {
                var width = min(widths[k], widths[k + 1]), end = k + 1
                guard width > half + 0.2 else { k += 1; continue }
                while end < n, min(widths[end], widths[end + 1]) > width * 0.75 {
                    end += 1
                    width = min(width, widths[end])
                }
                feet.append(SupportPlan.Foot(from: span.from + step * Double(k), to: span.from + step * Double(end), halfWidth: width,
                                             height: Self.footHeight))
                k = end
            }
        }
        return feet
    }
}
