import Foundation
import simd

/// Whether what stands on the bed stays put until its top is printed, and what makes it.
///
/// The nozzle pushes sideways with a few tenths of a newton. Seen from above a fin is a thin strip,
/// so it bends about its own length: k = 3·E·I / H³ is how hard its top pushes back. It also tips over
/// the edge of its foot (see `hold`). Fins too weak alone are tied to their neighbours, in groups small
/// enough to break off by hand; one without neighbours gets a wall across it. What still can't stand
/// is left out.
extension SupportPlanner {
    /// Stiffness of PLA, N/mm².
    static let modulus = 3000.0
    /// What the top of anything has to push back with, N/mm.
    static let leastStiffness = 0.15
    /// Ties stop this far below a fin's top, so the last stretch flexes and its teeth snap.
    static let freeTop = 9.0
    /// Height from one tie to the next.
    static let storey = 15.0
    /// Height of a tie's arch, which someone has to break: pulling two fins apart at the foot bends it
    /// until it snaps, at some 8 N. 3 mm takes twice that.
    static let tieHeight = 2.0
    /// More fins in one piece than this, or teeth, are hard to break off as a block.
    static let largestGroup = 3
    static let mostTeeth = 12

    /// Fins that come off in one piece.
    struct Group: Sendable {
        var fins: [Int]
        var ties: [FinTie] = []
    }

    /// The rays of a star around a stem don't meet in its middle: they are one piece only where ties or feet join
    /// them. Everything of a group that touches, seen from above.
    func parts(of group: Group, feet: [Int: [SupportPlan.Foot]]) -> [Group] {
        guard group.fins.count > 1 else { return [group] }
        let shadows = group.fins.map { k in
            let d = drafts[k]
            func block(_ line: FinLine, _ from: Double, _ to: Double, _ width: Double) -> BraceSurvey.Shadow {
                BraceSurvey.Shadow(BraceFrame.Rail(from: line.point(from), to: line.point(to), width: width).corners(room: 0.01))
            }
            return ([d] + d.ribs).map { block($0.line, $0.from, $0.to, settings.thickness) } + (feet[k] ?? []).map { foot in
                let side = foot.outline.reduce(0) { $0 + $1.x } / Double(foot.outline.count)
                return block(FinLine(along: d.line.along, offset: d.line.offset + side), foot.from, foot.to, foot.width)
            }
        }
        var part = Array(group.fins.indices)
        for i in part.indices {
            for j in part.indices where j > i && part[i] != part[j] {
                let isTied = group.ties.contains { Set([$0.a, $0.b]) == [group.fins[i], group.fins[j]] }
                guard isTied || shadows[i].contains(where: { a in shadows[j].contains { !$0.isApart(from: a) } }) else { continue }
                let (kept, gone) = (min(part[i], part[j]), max(part[i], part[j]))
                for k in part.indices where part[k] == gone { part[k] = kept }
            }
        }
        return Set(part).sorted().map { p in
            let fins = part.indices.filter { part[$0] == p }.map { group.fins[$0] }
            return Group(fins: fins, ties: group.ties.filter { fins.contains($0.a) })
        }
    }

    /// Ties, braces or drops every fin that can't stand by itself, and returns the pieces.
    mutating func steady() -> [Group] {
        // Rays that meet in the middle of a star are one piece already.
        var groups: [Group] = []
        for k in drafts.indices {
            if let star = drafts[k].star, let g = groups.firstIndex(where: { drafts[$0.fins[0]].star == star }) {
                groups[g].fins.append(k)
            } else {
                groups.append(Group(fins: [k]))
            }
        }
        for g in groups where g.fins.count > 1 { addPad(g) }
        var steady: [Group] = [], weak: [Group] = []
        for g in groups { if stands(g) { steady.append(g) } else { weak.append(g) } }

        // Weak neighbours in a row, or round a ring, lean on each other.
        for chain in chains(weak.filter { $0.fins.count == 1 }.map { $0.fins[0] }) {
            let count = chain.ends.count, teeth = chain.ends.reduce(0) { max($0, drafts[$1].teeth.count) }
            let size = min(max(Self.mostTeeth / max(teeth, 1), 2), Self.largestGroup)
            // One left over joins the last pair.
            let pieces = size == 2 ? max(1, count / 2) : (count + size - 1) / size
            for p in 0..<pieces {
                let range = p * count / pieces..<(p + 1) * count / pieces
                let group = Group(fins: Array(chain.ends[range]), ties: range.dropLast().map { chain.ties[$0] })
                if stands(group) { steady.append(group) } else { lean(group, on: &steady) }
            }
        }
        for g in weak where g.fins.count > 1 { lean(g, on: &steady) }
        return steady
    }

    /// Makes a group that is still too weak stand: by a wall across it, or else on a neighbour. Or drops it.
    private mutating func lean(_ group: Group, on steady: inout [Group]) {
        let ribs = group.fins.map { drafts[$0].ribs }
        for k in group.fins {
            brace(k)
            if stands(group) { steady.append(group); return }
        }
        for (k, ribs) in zip(group.fins, ribs) { drafts[k].ribs = ribs }
        // Tied fins don't bend over their own toes, so those can be as wide as there is room for.
        for k in group.fins { widenToes(k) }
        if stands(group) { steady.append(group); return }
        for k in group.fins {
            for g in steady.indices where sticks(steady[g]) + sticks(group) <= Self.largestGroup + 2 {
                for other in steady[g].fins {
                    guard let tie = tie(k, other) else { continue }
                    let joined = Group(fins: steady[g].fins + group.fins, ties: steady[g].ties + group.ties + [tie])
                    guard stands(joined) else { continue }
                    steady[g] = joined
                    return
                }
            }
        }
        // Where printing starts in the air a shaky fin beats none, which fails for certain.
        let islands = group.fins.flatMap { k in map.regions[drafts[k].region].islands.filter { isUnder(drafts[k], $0) } }
        let held = steady.flatMap(\.fins)
        if islands.contains(where: { island in !held.contains { isUnder(drafts[$0], island) } }), stands(group, share: Self.shakiest) {
            for k in group.fins { drafts[k].isShaky = true }
            steady.append(group)
            return
        }
        for k in group.fins { drafts[k].isDropped = true }
    }

    /// The least of both rules that a fin under an island may have when nothing better fits. One with
    /// less is as good as loose.
    static let shakiest = 0.5

    /// How many things that stand apart a group has: a star is one, however many rays it has.
    private func sticks(_ group: Group) -> Int { Set(group.fins.map { drafts[$0].star.map { -1 - $0 } ?? $0 }).count }

    /// Whether a group is stiff enough and holds on to what it stands on. Gives it a wider foot when
    /// that is all it lacks. With `share` only that much of both rules counts.
    private mutating func stands(_ group: Group, share: Double = 1) -> Bool {
        guard stiffness(group) >= Self.leastStiffness * share else { return false }
        // Someone who sets the feet's width gets that.
        if settings.foot != nil && group.fins.contains(where: { drafts[$0].bottom <= map.bed }) { return true }
        if hold(group) >= share { return true }
        func isHeld() -> Bool { hold(group, feet: Dictionary(uniqueKeysWithValues: group.fins.map { ($0, feet($0)) })) >= share }
        if isHeld() { return true }
        guard group.ties.isEmpty else { return false }
        addPad(group)
        return isHeld()
    }

    // MARK: Stiffness

    /// N/mm at the top of a group: how it bends as a whole, how its fins and ties bend between each
    /// other, and how the free end of the weakest one does.
    func stiffness(_ group: Group) -> Double {
        let height = group.fins.map { drafts[$0].top - drafts[$0].bottom }.max() ?? 0
        guard height > 0 else { return .infinity }
        let moments = Self.inertia(group.fins.flatMap { plates($0) }).moments
        let spread = (((moments.x - moments.z) / 2) * ((moments.x - moments.z) / 2) + moments.y * moments.y).squareRoot()
        let whole = (moments.x + moments.z) / 2 - spread, t = settings.thickness
        var give = height * height * height / (3 * Self.modulus * max(whole, 1e-9))
        let alone = group.fins.map { standing(drafts[$0]).length * t * t * t / 12 }
        if !group.ties.isEmpty {
            // Like a ladder: its uprights bend from rung to rung, and so do the rungs, along their slope.
            let storey = group.ties.map(\.widestStorey).max() ?? 0, rung = Self.tieHeight / 2.0.squareRoot()
            let rungs = group.ties.reduce(0) { $0 + t * rung * rung * rung / 12 / ($1.length * 2.0.squareRoot()) }
            give += height * storey / (12 * Self.modulus) * (storey / max(alone.reduce(0, +), 1e-9) + 1 / rungs)
        }
        if !group.ties.isEmpty || group.fins.contains(where: { !braces($0).isEmpty }) {
            let free = Self.freeTop
            give += free * free * free / (3 * Self.modulus * max(alone.min() ?? 0, 1e-9))
        }
        return 1 / give
    }

    /// The part of a fin that goes down far enough to carry it.
    private func standing(_ d: FinDraft) -> (middle: Double, length: Double) {
        let deep = d.bottom + (d.top - d.bottom) * 0.4
        let pieces = d.pieces.filter { max($0.low.x, $0.low.y) <= deep }
        let length = pieces.reduce(0) { $0 + $1.to - $1.from }
        return (pieces.reduce(0) { $0 + ($1.to * $1.to - $1.from * $1.from) / 2 } / max(length, 1e-9), length)
    }

    /// The ribs of a fin that go down as far as it does.
    private func braces(_ k: Int) -> [FinDraft] {
        let d = drafts[k]
        return d.ribs.filter { $0.top - $0.bottom > (d.top - d.bottom) * 0.6 }
    }

    private func plates(_ k: Int) -> [Plate] {
        let d = drafts[k], main = standing(d)
        return [(d.line.point(main.middle), d.line.along, main.length, settings.thickness)] + braces(k).map { rib in
            (rib.line.point((rib.from + rib.to) / 2), rib.line.along, rib.to - rib.from, settings.thickness)
        }
    }

    // MARK: Ties

    /// Rows of fins that can each be tied to the next.
    private func chains(_ weak: [Int]) -> [(ends: [Int], ties: [FinTie])] {
        // Every pair near enough, once.
        var ties: [Int: [(other: Int, tie: FinTie)]] = [:]
        for (n, i) in weak.enumerated() {
            for j in weak[(n + 1)...] where drafts[i].region == drafts[j].region {
                guard let tie = tie(i, j) else { continue }
                ties[i, default: []].append((j, tie))
                ties[j, default: []].append((i, tie))
            }
        }
        var left = Set(weak), chains: [(ends: [Int], ties: [FinTie])] = []
        func open(_ k: Int) -> [(other: Int, tie: FinTie)] { ties[k, default: []].filter { left.contains($0.other) } }
        while let start = left.min(by: { (open($0).count, $0) < (open($1).count, $1) }) {
            var chain = (ends: [start], ties: [FinTie]())
            left.remove(start)
            while let next = open(chain.ends[chain.ends.count - 1]).min(by: { ($0.tie.length, $0.other) < ($1.tie.length, $1.other) }) {
                chain.ends.append(next.other)
                chain.ties.append(next.tie)
                left.remove(next.other)
            }
            chains.append(chain)
        }
        return chains
    }

    /// Ties between two fins that stand beside each other, one above another; nil when they don't, or
    /// when the part or another fin is in between.
    private func tie(_ i: Int, _ j: Int) -> FinTie? {
        let a = drafts[i], b = drafts[j]
        let middle = (standing(a).middle, standing(b).middle)
        var best: (cost: Double, sa: Double, sb: Double)?
        // Flush with the end of a fin at most. Askew to it, as in a star, the tie's corner would stick out a hair
        // there: the kernel can't join that, or leaves an edge with four faces.
        let inset = abs(simd_dot(a.line.along, b.line.along)) > 1 - 1e-9 ? 0.4 : 0.6
        // Across from one to the other, as near their middles as it goes.
        for k in 0...12 {
            let sa = a.from + inset + (a.to - a.from - 2 * inset) * Double(k) / 12, p = a.line.point(sa)
            let sb = min(max(simd_dot(p, b.line.along), b.from + inset), b.to - inset)
            guard sb >= b.from, sb <= b.to else { continue }
            let q = b.line.point(sb), length = simd_distance(p, q)
            guard length >= closest * 0.9, length <= settings.spacing * 1.7 else { continue }
            let across = (q - p) / length
            guard abs(simd_dot(across, a.line.along)) < 0.5, abs(simd_dot(across, b.line.along)) < 0.5 else { continue }
            let cost = abs(sa - middle.0) + abs(sb - middle.1) + length
            if cost < best?.cost ?? .infinity { best = (cost, sa, sb) }
        }
        guard let best, let lowA = a.value(best.sa, \.low, max), let lowB = b.value(best.sb, \.low, max),
              let topA = a.value(best.sa, \.high, min), let topB = b.value(best.sb, \.high, min) else { return nil }
        var tie = FinTie(a: i, b: j, from: a.line.point(best.sa), to: b.line.point(best.sb), levels: [], widestStorey: 0)
        let base = max(lowA, lowB), top = min(topA, topB) - Self.freeTop, rise = tie.length / 2 + Self.tieHeight
        var z = top - rise, last = top
        let others = drafts.indices.filter { $0 != i && $0 != j }.flatMap { [drafts[$0]] + drafts[$0].ribs }
            .filter { Self.distance(tie.from, tie.to, $0.line.point($0.from), $0.line.point($0.to)) < closest / 2 }
        while z > base + 1 {
            let isFree = isClear(tie, from: z, to: z + rise) && !others.contains { $0.bottom < z + rise && $0.top > z }
            if isFree {
                tie.widestStorey = max(tie.widestStorey, last - z)
                last = z
                tie.levels.append(z)
                z -= Self.storey
            } else {
                z -= 2
            }
        }
        tie.widestStorey = max(tie.widestStorey, last - base)
        return tie.levels.isEmpty || tie.widestStorey > 3 * Self.storey ? nil : tie
    }

    /// Whether the part keeps out of the way of a tie.
    private func isClear(_ tie: FinTie, from low: Double, to high: Double) -> Bool {
        let along = (tie.to - tie.from) / tie.length, side = SIMD2(-along.y, along.x) * (settings.thickness / 2 + settings.sideGap)
        let n = Int(tie.length / 0.5) + 1
        return (0...n).allSatisfy { k in
            let p = tie.from + (tie.to - tie.from) * (Double(k) / Double(n))
            return [p, p + side, p - side].allSatisfy { map.columns.isFree(at: $0, from: low - settings.gap, to: high + settings.gap) }
        }
    }

    /// Distance between two segments.
    private static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> Double {
        func side(_ p: SIMD2<Double>, _ q: SIMD2<Double>, _ r: SIMD2<Double>) -> Double { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 { return 0 }
        return min(FilletCore.distance(a, c, d), FilletCore.distance(b, c, d), FilletCore.distance(c, a, b), FilletCore.distance(d, a, b))
    }

    // MARK: Braces

    /// A wall across a fin, as high as its ties would go and as wide as it takes to stand.
    private mutating func brace(_ k: Int) {
        let d = drafts[k], height = d.top - d.bottom, t = settings.thickness
        guard height > Self.freeTop + 5 else { return }
        let needed = Self.leastStiffness * 1.5 * height * height * height / (3 * Self.modulus)
        let half = min(max(cbrt(12 * needed / t), 5), 16) / 2, stand = standing(d)
        for place in [0, 0.25, -0.25] {
            let s = stand.middle + place * stand.length
            let before = drafts[k].ribs.count
            for side in [1.0, -1.0] { addBrace(to: k, at: s, side: side, halfWidth: half) }
            if drafts[k].ribs.count > before { return }
        }
    }

    private mutating func addBrace(to k: Int, at s: Double, side: Double, halfWidth: Double) {
        let d = drafts[k], out = d.line.across * side, root = d.line.point(s)
        guard let bottom = d.value(s, \.low, max) else { return }
        let top = d.top - Self.freeTop
        // Most places are too cramped, which a look tells.
        guard map.columns.isFree(at: root + out * 1.2, from: bottom + 1, to: bottom + (top - bottom) * 0.8) else { return }
        let line = FinLine(along: out, offset: simd_dot(root, SIMD2(-out.y, out.x))), start = simd_dot(root, out)
        let section = sections.section(line, from: start, to: start + halfWidth, region: d.region, map: map, settings: settings,
                                 blocks: drafts.indices.filter { $0 != k }.flatMap { blocks(drafts[$0], line) })
        var last = FinPiece(from: start, to: start, low: SIMD2(repeating: bottom), high: SIMD2(repeating: top), floor: SIMD2(repeating: bottom),
                            roof: SIMD2(repeating: top), isWanted: false)
        var pieces: [FinPiece] = []
        for cell in section.cells {
            // As high and as deep as the fin itself, or it carries nothing.
            guard var next = follow(cell, from: last, forward: true, top: top), max(next.low.x, next.low.y) < bottom + 1,
                  min(next.high.x, next.high.y) > bottom + (top - bottom) * 0.8 else { break }
            // Off the bed it has nothing of its own to start on: it leans out from the fin.
            if bottom > map.bed { next.low = simd_max(next.low, SIMD2(bottom + next.from - start, bottom + next.to - start)) }
            pieces.append(next)
            last = next
        }
        guard let end = pieces.last?.to, end - start > 1.2 else { return }
        // Clear of the blocks under others, which were there first.
        let isClear = pads.allSatisfy { $0.key == k || crosses($0.key, k) || $0.value.distance(to: root, line.point(end)) >= Self.footGap + settings.thickness / 2 }
        guard bottom > map.bed + Self.footHeight || isClear else { return }
        drafts[k].ribs.append(FinDraft(region: d.region, line: line, pieces: pieces, teeth: [], toes: []))
    }
}
