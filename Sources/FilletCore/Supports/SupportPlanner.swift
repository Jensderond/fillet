import FilletKernel
import Foundation
import simd

/// Decides where fins go under the overhangs of an ``OverhangMap`` and what they look like. Pure
/// geometry on meshes; docs/snap-off-supports.md says what it is after and why.
struct SupportPlanner {
    let map: OverhangMap
    let settings: SupportSettings
    let sections: SectionCache

    var plan = SupportPlan()
    var drafts: [FinDraft] = []
    /// Blocks on the bed under the middle of pieces, by the fin they belong to.
    var pads: [Int: Pad] = [:]

    /// A lip that reaches out less than this prints in the air.
    static let lip = 3.0
    /// A rounded underside that grows out of something solid prints when no more of it than this lies
    /// so flat that a layer reaches past the one below by a whole line.
    static let gradual = 4.0
    /// Lowest a fin may be.
    static let minimumHeight = 0.6
    /// Every corner of an overhang's outline is to be this near a contact point (Bambu Studio warns past 6.5).
    static let cornerReach = 6.0
    /// The contact points under a fin that stands on the part: size across the fin and distance along
    /// it, and the distance where there is only room for ones as narrow as the fin.
    static let toeWidth = 1.7
    static let toeSpacing = 7.0
    static let narrowToeSpacing = 3.0
    /// A wide toe flares out by this much right above its contact, and has run into the fin this high.
    static let toeFlare = 0.3
    static let toeHeight = 3.2
    static let footHeight = 0.4
    /// A fin goes on under a hole in the overhang up to this wide.
    static let smallHole = 6.0
    /// Between two feet, and a foot and the part: nearer, a squashed first layer joins them.
    static let footGap = 0.8
    /// How far the contact points at a free end stay back from it. Right at the edge they can turn the
    /// slicer's lines along the fins (measured), and leave their mark where it shows.
    static let toothInset = 1.5
    /// Steeper than this (rise over run, 4°) a tooth touches the overhang's outer wall in layer after
    /// layer and welds to it, so there it only has one edge to touch with.
    static let toothSlope = 0.07

    /// - Parameter sections: what an earlier plan on the same map looked at.
    static func plan(_ map: OverhangMap, _ settings: SupportSettings, sections: SectionCache? = nil) -> SupportPlan {
        var planner = SupportPlanner(map: map, settings: settings, sections: sections ?? SectionCache(for: settings))
        planner.run()
        return planner.plan
    }

    private init(map: OverhangMap, settings: SupportSettings, sections: SectionCache) {
        self.sections = sections
        self.map = map
        self.settings = settings
    }

    /// The nearest two fins side by side may stand, middle to middle.
    var closest: Double { settings.thickness + 2 * settings.sideGap }

    mutating func run() {
        // The biggest overhang first: smaller ones fit their fins around it.
        let order = map.regions.indices.sorted { (map.regions[$1].area, $0) < (map.regions[$0].area, $1) }
        plan.overhangs = map.regions.indices.map { SupportPlan.Overhang(region: $0, outcome: .leftOut(.noRoom)) }
        for r in order {
            let region = map.regions[r]
            if let reason = leftOut(region) {
                plan.overhangs[r].outcome = .leftOut(reason)
                continue
            }
            support(r)
        }
        let groups = leaving(steady())
        for r in plan.overhangs.indices {
            let mine = drafts.filter { $0.region == r }
            guard !mine.isEmpty else { continue }
            let standing = mine.count { !$0.isDropped }
            plan.overhangs[r].outcome = standing > 0 ? .carried(fins: standing) : .leftOut(mine.contains(where: \.isEnclosed) ? .enclosed : .unsteady)
            plan.overhangs[r].fallen = mine.filter(\.isDropped).compactMap { d in
                let s = d.teeth.first ?? d.from, p = d.line.point(s)
                return d.value(s, \.roof, min).map { (SIMD3(p.x, p.y, $0), d.isEnclosed) }
            }
            guard standing > 0 else { continue }
            let shaky = mine.filter(\.isShaky)
            plan.overhangs[r].shaky = map.regions[r].islands.filter { island in shaky.contains { isUnder($0, island) } }.map(\.z)
            plan.overhangs[r].bare = bare(r)
            // Another fin may do for one that fell, but not under a lowest point.
            let props = props(r)
            plan.overhangs[r].fallen.removeAll { fin in
                !map.regions[r].islands.contains { simd_distance($0, fin.point) < 1.5 }
                    && props.contains { distance(SIMD2(p: fin.point), $0.a, $0.b) < settings.spacing * Self.coverReach }
            }
        }
        // Numbered again without the ones left out.
        var number: [Int: Int] = [:]
        for k in drafts.indices where !drafts[k].isDropped { number[k] = number.count }
        let feet = feet()
        plan.fins = drafts.indices.filter { !drafts[$0].isDropped }.map { finished($0, feet: feet) }
        plan.pieces = groups.flatMap { parts(of: $0, feet: feet) }.map { group in
            SupportPlan.Piece(fins: group.fins.compactMap { number[$0] }, ties: group.ties.flatMap { ties($0) }, stiffness: stiffness(group),
                              hold: hold(group, feet: feet), footprint: footprint(group, feet: feet))
        }
    }

    // MARK: What needs none

    func leftOut(_ region: OverhangMap.Region) -> SupportsReport.LeftOut? {
        if region.islands.isEmpty, region.reach.isFinite {
            if isBridge(region) { return .bridge }
            if region.reach < Self.lip { return .lip }
            // Resting on what is below it, or rounded up from it.
            if region.isLow, region.lowest < map.bed + 0.3 { return .gradual }
            if region.tilt > OverhangMap.level, region.flatReach < Self.gradual { return .gradual }
        }
        return region.isLow ? .tooLow : nil
    }

    /// Whether the slicer can lay lines across it that start and end on something solid, none longer
    /// than the spacing.
    func isBridge(_ region: OverhangMap.Region) -> Bool {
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
                /// Where the row ends exactly, when something holds it there.
                func hold(_ end: Double) -> Double? {
                    ends[row]?.min { abs($0.0 - end) < abs($1.0 - end) }.flatMap { $0.1 && abs($0.0 - end) < map.cell * 2.5 ? $0.0 : nil }
                }
                if let start = hold(from), let end = hold(value), end - start <= settings.spacing * 1.05 {} else { loose += 1 }
                if k + 1 < s.count { from = s[k + 1] }
            }
        }
        return loose <= total / 20
    }

    // MARK: Holding one up

    mutating func support(_ r: Int) {
        let region = map.regions[r], along = direction(region)
        let star = star(region), isStar = star != nil
        let rows = star ?? lines(region, along: along).map { Row(line: FinLine(along: along, offset: $0)) }
        let standing = drafts
        var found = [(fins: [FinDraft], stubs: [Stub])](repeating: ([], []), count: rows.count)
        found.withUnsafeMutableBufferPointer { buffer in
            let out = Slots(buffer)
            let planner = self
            DispatchQueue.concurrentPerform(iterations: rows.count) { i in
                out.buffer[i] = planner.fins(r, rows[i].line, within: rows[i].range, around: standing, leavesStubs: true)
            }
        }
        for (row, line) in zip(rows, found) {
            drafts += line.fins.map { fin in
                var fin = fin
                if row.isCore { fin.star = r }
                return fin
            }
        }
        hold(found.flatMap(\.stubs), r)
        if !isStar { fillGaps(r, along: along, tried: rows.map(\.line.offset)) }
        addRibs(r, along: along)
        addEdgeRibs(r, along: along)

        // Every lowest point on a tooth, then every corner of the outline near one.
        for island in region.islands where !drafts.contains(where: { $0.region == r && isUnder($0, island) }) {
            addShort(r, along: heading(at: island, along, isStar: isStar), at: island, inset: [0])
        }
        let half = settings.thickness / 2
        var tried: [SIMD3<Double>] = []
        for corner in region.corners.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) where !isHeld(corner, r) {
            // A curved edge has a corner every facet: what failed at one fails at the next.
            if tried.contains(where: { simd_distance($0, corner) < 2 }) { continue }
            if addTooth(near: corner, r) { continue }
            tried.append(corner)
            // Level with the edge first, then further in.
            let along = heading(at: corner, along, isStar: isStar), inside = side(of: corner, region, SIMD2(-along.y, along.x))
            addShort(r, along: along, at: corner, inset: [half, half + 0.4, half + 1, half + 2, half + 3].map { $0 * inside })
            if !isHeld(corner, r) { plan.overhangs[r].loose.append(corner) }
        }
        patch(r, along: along, isStar: isStar)
        if region.tilt < OverhangMap.level, isStar || isAnyWay(region, along: along) { addArms(r) }
    }

    /// The way a fin added at `p` runs: beside the nearest ray of a star, so the two can be tied.
    func heading(at p: SIMD3<Double>, _ along: SIMD2<Double>, isStar: Bool) -> SIMD2<Double> {
        isStar ? nearest(to: SIMD2(p: p))?.line.along ?? along : along
    }

    /// Lets `concurrentPerform` write each line's fins to a place of its own.
    struct Slots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<(fins: [FinDraft], stubs: [Stub])>
        init(_ buffer: UnsafeMutableBufferPointer<(fins: [FinDraft], stubs: [Stub])>) { self.buffer = buffer }
    }

    /// Tries other places where a line of the row came out empty: a fin often finds its footing a
    /// few millimetres on.
    private mutating func fillGaps(_ r: Int, along: SIMD2<Double>, tried: [Double]) {
        let across = SIMD2(-along.y, along.x), farthest = settings.spacing * 1.3
        let extent = map.regions[r].edges.map { simd_dot($0.point, across) }
        guard let low = extent.min(), let high = extent.max(), tried.count > 1 else { return }
        var left = 3 * tried.count
        var from = low
        while left > 0 {
            let offsets = drafts.filter { $0.region == r && simd_dot($0.line.along, along) > 0.999 }.map(\.line.offset).sorted()
            let to = offsets.first { $0 > from + 1e-6 } ?? high
            guard to > from else { return }
            guard to - from > farthest else { from = to; if to == high { return }; continue }
            // The middle first, then ever further from it.
            let middle = (from + to) / 2, room = (to - from) / 2 - max(closest, settings.spacing * 0.45)
            var filled: Double?
            for k in 1..<Int(room) * 2 + 2 where filled == nil && left > 0 {
                let offset = middle + Double(k / 2) * (k % 2 == 0 ? 1 : -1)
                guard !tried.contains(where: { abs($0 - offset) < 0.3 }) else { continue }
                left -= 1
                let fins = fins(r, FinLine(along: along, offset: offset), around: drafts, leavesStubs: true).fins
                if !fins.isEmpty { drafts += fins; filled = offset }
            }
            if filled == nil { from = to; if to == high { return } }
        }
    }

    /// Holds up the strips too narrow for the fins across them: neighbours with the same open edge
    /// together, by a fin along it. A strip too short for that gets fins that stick out after all.
    private mutating func hold(_ stubs: [Stub], _ r: Int) {
        func isOpenAtEnd(_ s: Stub) -> Bool { s.open > s.held }
        var left = stubs.sorted { $0.line.offset < $1.line.offset }
        while let first = left.first {
            var strip: [Stub] = []
            for stub in left where isOpenAtEnd(stub) == isOpenAtEnd(first) && stub.line.along == first.line.along {
                let last = strip.last ?? first
                if abs(stub.open - last.open) < 1, stub.line.offset - last.line.offset < settings.spacing * 1.5 { strip.append(stub) }
            }
            left.removeAll { s in strip.contains { $0.line == s.line && $0.open == s.open } }
            if strip.count > 1, holdStrip(r, strip, around: strip[0].line.offset...strip[strip.count - 1].line.offset) { continue }
            for stub in strip {
                let middle = (stub.open + stub.held) / 2
                drafts += fins(r, stub.line, within: middle - 30...middle + 30, around: drafts).fins.filter { $0.from <= middle && $0.to >= middle }
            }
        }
    }

    /// Which way the overhang lies from a point on its outline: 1 or −1 along `across`.
    func side(of corner: SIMD3<Double>, _ region: OverhangMap.Region, _ across: SIMD2<Double>) -> Double {
        let near = region.open.filter { min(simd_distance($0.a, SIMD2(p: corner)), simd_distance($0.b, SIMD2(p: corner))) < 0.01 }
        return near.reduce(0) { $0 + simd_dot($1.outward, across) * $1.length } > 0 ? -1 : 1
    }

    func isUnder(_ d: FinDraft, _ island: SIMD3<Double>) -> Bool {
        let p = SIMD2(p: island), s = simd_dot(p, d.line.along), t = simd_dot(p, d.line.across) - d.line.offset
        return abs(t) <= settings.thickness / 2 && d.teeth.contains { abs($0 - s) <= settings.toothWidth / 2 + 0.05 }
    }

    func isHeld(_ corner: SIMD3<Double>, _ r: Int) -> Bool {
        let p = SIMD2(p: corner)
        for d in drafts where d.region == r {
            for s in d.teeth where simd_distance(d.line.point(s), p) <= Self.cornerReach { return true }
        }
        return map.node(at: p, z: corner.z).map { map.nodes[$0].reach + map.cell <= Self.cornerReach } ?? false
    }

    /// Gives a fin that already passes near a corner one more tooth there.
    mutating func addTooth(near corner: SIMD3<Double>, _ r: Int) -> Bool {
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
    mutating func addShort(_ r: Int, along: SIMD2<Double>, at p: SIMD3<Double>, inset: [Double]) {
        let across = SIMD2(-along.y, along.x), s = simd_dot(SIMD2(p: p), along), t = simd_dot(SIMD2(p: p), across)
        for shift in inset {
            let fins = fins(r, FinLine(along: along, offset: t + shift), around: drafts, near: s).fins
            guard let best = fins.min(by: { gap($0) < gap($1) }), gap(best) < Self.cornerReach / 2 else { continue }
            drafts.append(best)
            return
        }
        func gap(_ d: FinDraft) -> Double { d.teeth.reduce(.infinity) { min($0, abs($1 - s)) } }
    }
}
