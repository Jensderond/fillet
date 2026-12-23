import Foundation
import simd

/// Whether what stands on the bed stays put until its top is printed, and what makes it.
///
/// The nozzle pushes sideways with a few tenths of a newton. Seen from above a fin is a thin strip,
/// so it bends about its own length: k = 3·E·I / H³ is how hard its top pushes back. Fins too weak
/// alone are tied to their neighbours, in groups small enough to break off by hand; one without
/// neighbours gets a wall across it. What still can't stand is left out.
extension SupportPlanner {
    /// Stiffness of PLA, N/mm².
    static let modulus = 3000.0
    /// What the top of anything has to push back with, N/mm.
    static let leastStiffness = 0.15
    /// Ties stop this far below a fin's top, so the last stretch flexes and its teeth snap.
    static let freeTop = 9.0
    /// Height from one tie to the next.
    static let storey = 15.0
    static let tieHeight = 3.0
    /// More fins in one piece than this are hard to break off.
    static let largestGroup = 5

    /// Fins that come off in one piece.
    struct Group: Sendable {
        var fins: [Int]
        var ties: [FinTie] = []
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
        var steady = groups.filter { stiffness($0) >= Self.leastStiffness }
        var weak = groups.filter { stiffness($0) < Self.leastStiffness }
        weak = weak.flatMap { g in g.fins.count == 1 ? [g] : g.fins.map { Group(fins: [$0]) } }

        // Weak neighbours in a row, or round a ring, lean on each other.
        for chain in chains(weak.map { $0.fins[0] }) {
            let count = chain.ends.count, pieces = (count + Self.largestGroup - 1) / Self.largestGroup
            for p in 0..<pieces {
                let range = p * count / pieces..<(p + 1) * count / pieces
                let ties = range.dropLast().map { chain.ties[$0] }
                let group = Group(fins: Array(chain.ends[range]), ties: ties)
                if stiffness(group) >= Self.leastStiffness {
                    steady.append(group)
                } else {
                    lean(group, on: &steady)
                }
            }
        }
        return steady
    }

    /// Makes a group that is still too weak stand: by a wall across it, or else on a neighbour. Or drops it.
    private mutating func lean(_ group: Group, on steady: inout [Group]) {
        for k in group.fins {
            brace(k)
            if stiffness(group) >= Self.leastStiffness { steady.append(group); return }
        }
        for k in group.fins {
            for g in steady.indices where steady[g].fins.count + group.fins.count <= Self.largestGroup + 2 {
                for other in steady[g].fins {
                    guard let tie = tie(k, other) else { continue }
                    let joined = Group(fins: steady[g].fins + group.fins, ties: steady[g].ties + group.ties + [tie])
                    guard stiffness(joined) >= Self.leastStiffness else { continue }
                    steady[g] = joined
                    return
                }
            }
        }
        for k in group.fins { drafts[k].isDropped = true }
    }

    // MARK: Stiffness

    /// What a fin on toes can take at its top before they snap, N: narrow ones make a hinge.
    static let leastStrength = 0.8
    /// Strength of a contact one layer high, N/mm².
    static let contactStrength = 25.0

    /// How near a single fin is to being held firmly by its toes, up to 1. Tied fins hold each other.
    private func footing(_ group: Group) -> Double {
        guard group.fins.count == 1 else { return 1 }
        let d = drafts[group.fins[0]]
        let onBed = d.pieces.filter { max($0.low.x, $0.low.y) <= map.bed }.reduce(0) { $0 + $1.to - $1.from }
        guard onBed < 1 else { return 1 }
        let section = d.toes.reduce(0) { $0 + settings.toothWidth * $1.width * $1.width / 6 }
        return min(1, section * Self.contactStrength / ((d.top - d.bottom) * Self.leastStrength))
    }

    /// N/mm at the top of a group: how it bends as a whole, how its fins bend between the ties, and
    /// how the free end of the weakest one does.
    func stiffness(_ group: Group) -> Double {
        let height = group.fins.map { drafts[$0].top - drafts[$0].bottom }.max() ?? 0
        guard height > 0 else { return .infinity }
        let whole = Self.leastInertia(group.fins.flatMap { plates($0) })
        var give = height * height * height / (3 * Self.modulus * max(whole, 1e-9))
        let alone = group.fins.map { standing(drafts[$0]).length * settings.thickness * settings.thickness * settings.thickness / 12 }
        if !group.ties.isEmpty {
            let storey = group.ties.map(\.widestStorey).max() ?? 0
            give += height * storey * storey / (12 * Self.modulus * max(alone.reduce(0, +), 1e-9))
        }
        if !group.ties.isEmpty || group.fins.contains(where: { !braces($0).isEmpty }) {
            let free = Self.freeTop
            give += free * free * free / (3 * Self.modulus * max(alone.min() ?? 0, 1e-9))
        }
        return footing(group) / give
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

    /// A wall seen from above.
    private typealias Plate = (middle: SIMD2<Double>, along: SIMD2<Double>, length: Double, thickness: Double)

    private func plates(_ k: Int) -> [Plate] {
        let d = drafts[k], main = standing(d)
        return [(d.line.point(main.middle), d.line.along, main.length, settings.thickness)] + braces(k).map { rib in
            (rib.line.point((rib.from + rib.to) / 2), rib.line.along, rib.to - rib.from, settings.thickness)
        }
    }

    /// Second moment of area of some walls together, about the axis they bend about the easiest.
    private static func leastInertia(_ plates: [Plate]) -> Double {
        let area = plates.reduce(0) { $0 + $1.length * $1.thickness }
        let middle = plates.reduce(SIMD2<Double>.zero) { $0 + $1.middle * ($1.length * $1.thickness) } / max(area, 1e-9)
        var m = SIMD3<Double>.zero
        func add(_ v: SIMD2<Double>, _ weight: Double) { m += SIMD3(v.x * v.x, v.x * v.y, v.y * v.y) * weight }
        for p in plates {
            add(p.middle - middle, p.length * p.thickness)
            add(p.along, p.thickness * p.length * p.length * p.length / 12)
            add(SIMD2(-p.along.y, p.along.x), p.length * p.thickness * p.thickness * p.thickness / 12)
        }
        let spread = (((m.x - m.z) / 2) * ((m.x - m.z) / 2) + m.y * m.y).squareRoot()
        return max((m.x + m.z) / 2 - spread, 0)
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
        // Across from one to the other, as near their middles as it goes.
        for k in 0...12 {
            let sa = a.from + 0.4 + (a.to - a.from - 0.8) * Double(k) / 12, p = a.line.point(sa)
            let sb = min(max(simd_dot(p, b.line.along), b.from + 0.4), b.to - 0.4)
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
        let line = FinLine(along: out, offset: simd_dot(root, SIMD2(-out.y, out.x))), start = simd_dot(root, out)
        let section = FinSection(line: line, from: start, to: start + halfWidth, region: d.region, map: map, settings: settings,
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
        drafts[k].ribs.append(FinDraft(region: d.region, line: line, pieces: pieces, teeth: [], toes: []))
    }
}
