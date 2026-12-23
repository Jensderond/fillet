import Foundation
import simd

/// What of an overhang really rests on its fins. A region with fins under it isn't carried all over:
/// where no fin fits, or the last one fell short, its first layer hangs in the air. That is measured
/// here, first to add what is missing and in the end to say what is left.
extension SupportPlanner {
    /// How far a place may be from a fin or an edge that holds, in spacings. Halfway between two fins it is 0.5.
    static let coverReach = 0.75
    /// How long a free edge may hang between two fins, in spacings.
    static let edgeReach = 1.3
    /// Bare bits smaller than this, in mm², print.
    static let leastBare = 3.0

    /// The top of a fin or a rib where it is under the overhang, seen from above.
    typealias Prop = (a: SIMD2<Double>, b: SIMD2<Double>)

    /// A bit of an overhang too far from anything that holds it.
    struct Bare: Sendable {
        var point: SIMD3<Double>
        var area: Double
        /// A stretch of the outline, not a piece of the surface.
        var isEdge = false
    }

    func props(_ r: Int) -> [Prop] {
        var all: [Prop] = []
        for d in drafts where d.region == r && !d.isDropped {
            for plate in [d] + d.ribs {
                var last: (from: Double, to: Double)?
                for p in plate.pieces where p.isWanted && min(p.roof.x - p.high.x, p.roof.y - p.high.y) < settings.gap + 0.8 {
                    if let l = last, p.from - l.to < 1e-6 { last = (l.from, p.to); continue }
                    if let l = last { all.append((plate.line.point(l.from), plate.line.point(l.to))) }
                    last = (p.from, p.to)
                }
                if let l = last { all.append((plate.line.point(l.from), plate.line.point(l.to))) }
            }
        }
        return all
    }

    /// Everything of an overhang that hangs free, the largest first.
    func bare(_ r: Int) -> [Bare] {
        let props = props(r)
        return (bareSurface(r, props) + bareEdges(r, props)).sorted { $0.area > $1.area }
    }

    private static func away(_ p: SIMD2<Double>, _ props: [Prop]) -> Double { props.reduce(.infinity) { min($0, distance(p, $1.a, $1.b)) } }

    private func bareSurface(_ r: Int, _ props: [Prop]) -> [Bare] {
        let limit = settings.spacing * Self.coverReach
        var left: Set<Int32> = []
        for i in map.regions[r].nodes {
            let node = map.nodes[Int(i)]
            // A steep one's layers carry each other.
            guard node.reach > limit, map.columns.triangles[Int(node.triangle)].slopeSize < OverhangMap.carriesItself, Self.away(map.point(node), props) > limit else { continue }
            left.insert(i)
        }
        var found: [Bare] = []
        while let first = left.first {
            var strip = [first], k = 0
            left.remove(first)
            while k < strip.count {
                let next = map.nodes[Int(strip[k])].next
                for n in 0..<4 where next[n] >= 0 && left.remove(next[n]) != nil { strip.append(next[n]) }
                k += 1
            }
            let area = Double(strip.count) * map.cell * map.cell
            guard area >= Self.leastBare else { continue }
            // The place in it that is farthest off.
            let worst = strip.map { map.nodes[Int($0)] }.max { Self.away(map.point($0), props) < Self.away(map.point($1), props) }!
            let p = map.point(worst)
            found.append(Bare(point: SIMD3(p.x, p.y, worst.z), area: area))
        }
        return found
    }

    /// Stretches of the free outline that nothing carries for too long: the outer walls follow it.
    private func bareEdges(_ r: Int, _ props: [Prop]) -> [Bare] {
        let edges = map.regions[r].open.filter { !$0.isRising }
        func key(_ p: SIMD2<Double>) -> SIMD2<Int> { SIMD2(Int((p.x * 500).rounded()), Int((p.y * 500).rounded())) }
        var starts: [SIMD2<Int>: Int] = [:], ends: Set<SIMD2<Int>> = []
        for (i, e) in edges.enumerated() { starts[key(e.a)] = i; ends.insert(key(e.b)) }
        var left = Set(edges.indices), found: [Bare] = []
        func isHeld(_ e: OverhangMap.OpenEdge) -> Bool {
            let m = (e.a + e.b) / 2
            return Self.away(m, props) <= settings.thickness / 2 + 0.6 || (map.node(at: m - e.outward * map.cell, z: e.z).map { map.nodes[$0].reach < 1.2 } ?? false)
        }
        func close(_ run: [Int]) {
            let length = run.reduce(0) { $0 + edges[$1].length }
            // Straight across: what the walls bridge.
            guard length > settings.spacing * Self.edgeReach, let first = run.first, let last = run.last,
                  simd_distance(edges[first].a, edges[last].b) > settings.spacing * Self.edgeReach || length > settings.spacing * 2 else { return }
            let m = edges[run[run.count / 2]], p = (m.a + m.b) / 2
            // Two walls wide.
            found.append(Bare(point: SIMD3(p.x, p.y, m.z), area: length * 0.84, isEdge: true))
        }
        while let any = left.min(by: { (ends.contains(key(edges[$0].a)) ? 1 : 0, $0) < (ends.contains(key(edges[$1].a)) ? 1 : 0, $1) }) {
            var chain = [any]
            left.remove(any)
            while let next = starts[key(edges[chain[chain.count - 1]].b)], left.remove(next) != nil { chain.append(next) }
            let isClosed = key(edges[chain[chain.count - 1]].b) == key(edges[chain[0]].a)
            let held = chain.map { isHeld(edges[$0]) }
            // A ring starts where it is held.
            if isClosed, let k = held.firstIndex(of: true) {
                let turned = Array(chain[k...] + chain[..<k]), heldTurned = Array(held[k...] + held[..<k])
                split(turned, heldTurned)
            } else {
                split(chain, held)
            }
        }
        func split(_ chain: [Int], _ held: [Bool]) {
            var run: [Int] = []
            for (i, isHeld) in zip(chain, held) {
                if isHeld { close(run); run = [] } else { run.append(i) }
            }
            close(run)
        }
        return found
    }

    /// Adds ribs, or else short fins, under what hangs free, the largest bit first.
    mutating func patch(_ r: Int, along: SIMD2<Double>, isStar: Bool) {
        var tried: [SIMD3<Double>] = []
        for _ in 0..<40 {
            guard let bit = bare(r).first(where: { b in !tried.contains { simd_distance($0, b.point) < 1.5 } }) else { return }
            tried.append(bit.point)
            let p = SIMD2(p: bit.point), half = settings.thickness / 2
            // From the nearest fin it lies beside.
            let beside = drafts.indices.compactMap { k -> (fin: Int, s: Double, t: Double)? in
                let d = drafts[k], s = simd_dot(p, d.line.along), t = simd_dot(p, d.line.across) - d.line.offset
                guard d.region == r, s > d.from + half, s < d.to - half, abs(t) < 2.5 * settings.spacing else { return nil }
                return (k, s, t)
            }.sorted { abs($0.t) < abs($1.t) }
            var isDone = false
            for b in beside.prefix(2) where !isDone {
                let before = drafts[b.fin].ribs.count
                addRib(to: b.fin, at: b.s, side: b.t > 0 ? 1 : -1, reach: abs(b.t) + map.cell)
                isDone = drafts[b.fin].ribs.count > before && Self.away(p, props(r)) < settings.spacing * Self.coverReach * (bit.isEdge ? 0.4 : 1)
            }
            if !isDone { addShort(r, along: heading(at: bit.point, along, isStar: isStar), at: bit.point, inset: [0, half, half + 1]) }
        }
    }
}
