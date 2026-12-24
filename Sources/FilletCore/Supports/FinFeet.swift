import Foundation
import simd

/// What fins stand on, and whether it holds when the nozzle bumps into their top.
///
/// A knock tips a piece over the edge of what it stands on. On the bed that takes little: a cross of
/// two walls 6 mm long and 87 mm high would lift at 5 N/mm². So a piece gets a foot as wide as its
/// height asks. On the part it stands on toes, which hold it by a layer bond and are where it breaks.
extension SupportPlanner {
    /// A knock at the top of a piece, N.
    static let knock = 0.3
    /// What the bed may have to hold at the edge of a footprint, N/mm².
    static let bedGrip = 1.0
    /// The same for a contact with the part. A layer bond breaks at about 25.
    static let toeGrip = 9.0
    /// A cross or a star is a stick: its foot is this much of its height wide.
    static let padWidth = 0.25

    /// A block on the bed under the middle of a piece, along the line of one of its fins.
    struct Pad: Sendable {
        var line: FinLine
        /// Corners as (along the line, to its left).
        var low, high: SIMD2<Double>

        /// Distance to the segment `a`–`b`; 0 when it runs under the block.
        func distance(to a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            func local(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p, line.along), simd_dot(p, line.across) - line.offset) }
            let p = local(a), q = local(b)
            // The part of the segment between the block's sides, then between its ends.
            var from = 0.0, to = 1.0
            for i in 0..<2 {
                let d = q[i] - p[i]
                if abs(d) < 1e-12 { if p[i] < low[i] || p[i] > high[i] { to = -1 }; continue }
                let t0 = (low[i] - p[i]) / d, t1 = (high[i] - p[i]) / d
                from = max(from, min(t0, t1))
                to = min(to, max(t0, t1))
            }
            if from <= to { return 0 }
            func outside(_ p: SIMD2<Double>) -> Double { simd_length(simd_max(simd_max(low - p, p - high), .zero)) }
            return [SIMD2(low.x, low.y), SIMD2(high.x, low.y), SIMD2(high.x, high.y), SIMD2(low.x, high.y)]
                .reduce(min(outside(p), outside(q))) { min($0, FilletCore.distance($1, p, q)) }
        }

        func distance(to p: Pad) -> Double {
            let c = [SIMD2(p.low.x, p.low.y), SIMD2(p.high.x, p.low.y), SIMD2(p.high.x, p.high.y), SIMD2(p.low.x, p.high.y)]
                .map { p.line.point($0.x) + p.line.across * $0.y }
            return (0..<4).reduce(.infinity) { min($0, distance(to: c[$1], c[($1 + 1) % 4])) }
        }
    }

    // MARK: Feet

    /// The feet of every fin that stays, by its index.
    func feet() -> [Int: [SupportPlan.Foot]] {
        Dictionary(uniqueKeysWithValues: drafts.indices.filter { !drafts[$0].isDropped }.map { ($0, feet($0)) })
    }

    /// What widens a fin's bottom: strips along it, the block under its middle, its wide toes.
    func feet(_ k: Int) -> [SupportPlan.Foot] {
        strips(k) + (pads[k].map { [strip(from: $0.low.x, to: $0.high.x, right: $0.low.y, left: $0.high.y)] } ?? [])
            + drafts[k].toes.compactMap { block(drafts[k], $0) }
    }

    private func strip(from: Double, to: Double, right: Double, left: Double) -> SupportPlan.Foot {
        let low = map.bed, high = map.bed + Self.footHeight
        return SupportPlan.Foot(from: from, to: to, outline: [SIMD2(right, low), SIMD2(left, low), SIMD2(left, high), SIMD2(right, high)])
    }

    /// Strips on the bed along the stretches of a fin that stand on it, as wide as asked and as the
    /// part and the other fins leave room for. Under a fin that is short for its height they go on past
    /// its ends.
    func strips(_ k: Int) -> [SupportPlan.Foot] {
        let d = drafts[k], half = settings.thickness / 2
        let wanted = (settings.foot ?? min(max((d.top - map.bed) / 6, 3), 6)) / 2
        guard wanted > half + 0.2 else { return [] }
        let others = standing(besides: [k])
        let crowd = pads.filter { $0.key != k && !crosses(k, $0.key) }.map(\.value)
        // What of the part is beside the fin near the bed, seen from the fin.
        let ahead = settings.foot == nil ? max(0, (d.top - map.bed) * Self.padWidth - (d.to - d.from)) / 2 : 0
        let reach = wanted + ahead + Self.footGap
        let beside = map.bedEdges.compactMap { e -> (a: SIMD2<Double>, b: SIMD2<Double>)? in
            let a = SIMD2(simd_dot(e.a, d.line.along), simd_dot(e.a, d.line.across) - d.line.offset)
            let b = SIMD2(simd_dot(e.b, d.line.along), simd_dot(e.b, d.line.across) - d.line.offset)
            guard min(a.y, b.y) < reach, max(a.y, b.y) > -reach, min(a.x, b.x) < d.to + reach, max(a.x, b.x) > d.from - reach else { return nil }
            return (a, b)
        }
        /// How far to both sides a foot from `s0` to `s1` can go; `end` when that is past an end.
        func room(_ s0: Double, _ s1: Double, past end: Double? = nil) -> Double {
            var width = wanted
            for o in others {
                func away(_ s: Double) -> Double { distance(d.line.point(s), o.line.point(o.from), o.line.point(o.to)) - Self.footGap }
                // Half of what is between them is for the other one's foot.
                let near = min(away(s0), away(s1))
                width = min(width, end.map { near - away($0) / 2 } ?? near / 2)
            }
            for pad in crowd { width = min(width, pad.distance(to: d.line.point(s0), d.line.point(s1)) - Self.footGap) }
            let low = s0 - Self.footGap + 1e-3, high = s1 + Self.footGap - 1e-3
            for (a, b) in beside where max(a.x, b.x) >= low && min(a.x, b.x) <= high {
                var t = [a.y, b.y]
                if abs(b.x - a.x) > 1e-9 {
                    t = [a, b].map { a.y + (min(max($0.x, low), high) - a.x) * (b.y - a.y) / (b.x - a.x) }
                }
                width = min(width, t[0] * t[1] <= 0 ? 0 : min(abs(t[0]), abs(t[1])) - Self.footGap)
            }
            return width
        }
        var spans: [(from: Double, to: Double)] = []
        for p in d.pieces where p.low.x <= map.bed + 1e-6 && p.low.y <= map.bed + 1e-6 {
            if let last = spans.last, p.from - last.to < 1e-6 { spans[spans.count - 1].to = p.to } else { spans.append((p.from, p.to)) }
        }
        var feet: [SupportPlan.Foot] = []
        for span in spans where span.to - span.from > 0.5 {
            // Parts of the span with about the same room, each as wide as its narrowest place.
            let n = max(1, Int((span.to - span.from) / 0.5)), step = (span.to - span.from) / Double(n)
            var places = (0..<n).map { (from: span.from + step * Double($0), to: span.from + step * Double($0 + 1)) }
            var widths = places.map { room($0.from, $0.to) }
            if span.from < d.from + 1e-6 {
                let more = past(d.from, -1)
                places.insert(contentsOf: more.map(\.place), at: 0)
                widths.insert(contentsOf: more.map(\.width), at: 0)
            }
            if span.to > d.to - 1e-6 {
                let more = past(d.to, 1)
                places += more.map(\.place)
                widths += more.map(\.width)
            }
            var k = 0
            while k < places.count {
                var width = widths[k], end = k + 1
                guard width > half + 0.2 else { k += 1; continue }
                while end < places.count, widths[end] > max(widths[k] * 0.75, half + 0.2), widths[end] < widths[k] * 1.33 {
                    width = min(width, widths[end])
                    end += 1
                }
                feet.append(strip(from: places[k].from, to: places[end - 1].to, right: -width, left: width))
                k = end
            }
        }
        return feet

        /// Half millimetres past an end of the fin, in the fin's order, until something is in the way.
        func past(_ end: Double, _ side: Double) -> [(place: (from: Double, to: Double), width: Double)] {
            var all: [(place: (from: Double, to: Double), width: Double)] = []
            var s = end
            while abs(s + 0.5 * side - end) <= ahead {
                let next = (from: min(s, s + 0.5 * side), to: max(s, s + 0.5 * side))
                let width = room(next.from, next.to, past: end)
                guard width > half + 0.2 else { break }
                all.append((next, width))
                s += 0.5 * side
            }
            return side < 0 ? all.reversed() : all
        }
    }

    /// The fins and ribs down on the bed that aren't of `mine`, nor cross them.
    private func standing(besides mine: [Int]) -> [FinDraft] {
        drafts.indices.filter { i in !drafts[i].isDropped && !mine.contains { $0 == i || crosses($0, i) } }.flatMap { [drafts[$0]] + drafts[$0].ribs }
            .filter { $0.bottom < map.bed + Self.footHeight + settings.sideGap }
    }

    /// Whether two fins meet in the middle of the same star.
    func crosses(_ i: Int, _ j: Int) -> Bool { drafts[i].star != nil && drafts[i].star == drafts[j].star }

    /// Puts a block under the middle of a fin or a star that stands on the bed: square, `padWidth` of
    /// its height wide or as wide as there is room for.
    mutating func addPad(_ group: Group) {
        let first = group.fins[0], d = drafts[first], on = bedPlates(group), area = on.reduce(0) { $0 + $1.length }
        guard settings.foot == nil, pads[first] == nil, area > 0 else { return }
        let height = group.fins.reduce(0) { max($0, drafts[$1].top) } - map.bed, width = height * Self.padWidth
        let middle = on.reduce(SIMD2<Double>.zero) { $0 + $1.middle * $1.length } / area
        let at = SIMD2(simd_dot(middle, d.line.along), simd_dot(middle, d.line.across) - d.line.offset)
        let near = map.bedEdges.filter { distance(middle, $0.a, $0.b) < 2 * width + Self.footGap }
        let others = standing(besides: group.fins).filter { distance(middle, $0.line.point($0.from), $0.line.point($0.to)) < 2 * width + 3 }
        let crowd = pads.values
        /// Clear of everything, also of a narrow foot under the other fins.
        func isFree(_ p: Pad) -> Bool {
            near.allSatisfy { p.distance(to: $0.a, $0.b) >= Self.footGap } && crowd.allSatisfy { p.distance(to: $0) >= Self.footGap }
                && others.allSatisfy { p.distance(to: $0.line.point($0.from), $0.line.point($0.to)) >= Self.footGap + 1.5 }
        }
        var pad = Pad(line: d.line, low: at - settings.thickness / 2, high: at + settings.thickness / 2)
        guard isFree(pad) else { return }
        // Each side goes out until it is wide enough or something is in the way.
        var sides = [(0, false), (0, true), (1, false), (1, true)]
        while !sides.isEmpty {
            sides.removeAll { axis, isHigh in
                guard pad.high[axis] - pad.low[axis] < width else { return true }
                var next = pad
                if isHigh { next.high[axis] += 0.5 } else { next.low[axis] -= 0.5 }
                guard isFree(next) else { return true }
                pad = next
                return false
            }
        }
        // Around a stem the middle of a star is inside the part, and in a ring it is empty: there it holds nothing.
        let isUnderAWall = on.contains { pad.distance(to: $0.middle - $0.along * $0.length / 2, $0.middle + $0.along * $0.length / 2) < $0.thickness / 2 - 0.01 }
        if isUnderAWall, min(pad.high.x - pad.low.x, pad.high.y - pad.low.y) > settings.thickness + 0.8 { pads[first] = pad }
    }

    // MARK: Hold

    /// A wall or a foot seen from above.
    typealias Plate = (middle: SIMD2<Double>, along: SIMD2<Double>, length: Double, thickness: Double)

    /// The bare walls of a group where they stand on the bed.
    private func bedPlates(_ group: Group) -> [Plate] {
        group.fins.flatMap { [drafts[$0]] + drafts[$0].ribs }.flatMap { d in
            d.pieces.filter { max($0.low.x, $0.low.y) <= map.bed + 1e-6 }.map { (d.line.point(($0.from + $0.to) / 2), d.line.along, $0.to - $0.from, settings.thickness) }
        }
    }

    /// How many times over what a group stands on takes a knock at its top: on the bed, or on the part
    /// when that holds it better.
    func hold(_ group: Group, feet: [Int: [SupportPlan.Foot]] = [:]) -> Double {
        let top = group.fins.reduce(-.infinity) { max($0, drafts[$1].top) }, bottom = group.fins.reduce(.infinity) { min($0, drafts[$1].bottom) }
        let bed = bedPlates(group) + group.fins.flatMap { k in
            (feet[k] ?? []).filter { !$0.isToe }.map { foot -> Plate in
                let line = drafts[k].line, side = foot.outline.reduce(0) { $0 + $1.x } / Double(foot.outline.count)
                return (line.point((foot.from + foot.to) / 2) + line.across * side, line.along, foot.to - foot.from, foot.width)
            }
        }
        let part = group.fins.flatMap { k in
            drafts[k].toes.map { toe -> Plate in
                let line = drafts[k].line, middle = (toe.contact.low + toe.contact.high) / 2, size = toe.contact.high - toe.contact.low
                return (line.point(middle.x) + line.across * middle.y, line.along, size.x, size.y)
            }
        }
        return max(Self.sectionModulus(bed) * Self.bedGrip, Self.sectionModulus(part) * Self.toeGrip) / (Self.knock * max(top - bottom, 1e-9))
    }

    /// Everything a group stands on the bed with. A wall only counts where it has no foot, which is wider.
    func footprint(_ group: Group, feet: [Int: [SupportPlan.Foot]]) -> Footprint {
        var all = Footprint()
        func add(_ d: FinDraft, on feet: [SupportPlan.Foot]) {
            for foot in feet {
                let side = foot.outline.reduce(0) { $0 + $1.x } / Double(foot.outline.count)
                all += Footprint(along: FinLine(along: d.line.along, offset: d.line.offset + side), from: foot.from, to: foot.to, width: foot.width)
            }
            for p in d.pieces where max(p.low.x, p.low.y) <= map.bed + 1e-6 {
                var at = p.from
                for (from, to) in feet.map({ ($0.from, $0.to) }) + [(p.to, p.to)] where to > at && from <= p.to {
                    if from > at { all += Footprint(along: d.line, from: at, to: from, width: settings.thickness) }
                    at = to
                }
            }
        }
        for k in group.fins {
            add(drafts[k], on: (feet[k] ?? []).filter { !$0.isToe }.sorted { $0.from < $1.from })
            for rib in drafts[k].ribs { add(rib, on: []) }
        }
        return all
    }

    /// Second moments of area xx, xy and yy of some plates together, about their middle.
    static func inertia(_ plates: [Plate]) -> (middle: SIMD2<Double>, moments: SIMD3<Double>) {
        let area = plates.reduce(0) { $0 + $1.length * $1.thickness }
        let middle = plates.reduce(SIMD2<Double>.zero) { $0 + $1.middle * ($1.length * $1.thickness) } / max(area, 1e-9)
        var m = SIMD3<Double>.zero
        func add(_ v: SIMD2<Double>, _ weight: Double) { m += SIMD3(v.x * v.x, v.x * v.y, v.y * v.y) * weight }
        for p in plates {
            add(p.middle - middle, p.length * p.thickness)
            add(p.along, p.thickness * p.length * p.length * p.length / 12)
            add(SIMD2(-p.along.y, p.along.x), p.length * p.thickness * p.thickness * p.thickness / 12)
        }
        return (middle, m)
    }

    /// Section modulus of some plates together, over the direction they tip in the easiest. Where two
    /// overlap both count, which a wall in the middle of its foot hardly adds to.
    static func sectionModulus(_ plates: [Plate]) -> Double {
        guard !plates.isEmpty else { return 0 }
        let (middle, m) = inertia(plates)
        return (0..<12).reduce(.infinity) { least, k in
            let turn = Double.pi * Double(k) / 12, d = SIMD2(cos(turn), sin(turn))
            let farthest = plates.reduce(0) { max($0, abs(simd_dot($1.middle - middle, d)) + abs(simd_dot($1.along, d)) * $1.length / 2
                + abs($1.along.x * d.y - $1.along.y * d.x) * $1.thickness / 2) }
            return min(least, (m.x * d.x * d.x + 2 * m.y * d.x * d.y + m.z * d.y * d.y) / max(farthest, 1e-9))
        }
    }

    // MARK: Toes

    /// Toes under the parts of a fin that stand on the part. None on a steep slope, which they would
    /// slide off, nor close to where the fin stands on the bed, which carries it.
    func toes(_ d: FinDraft) -> [FinToe] {
        var spans: [(from: Double, to: Double)] = []
        for p in d.pieces where p.low.x > map.bed + 1e-6 || p.low.y > map.bed + 1e-6 {
            if let last = spans.last, p.from - last.to < 1e-6 { spans[spans.count - 1].to = p.to } else { spans.append((p.from, p.to)) }
        }
        let half = settings.toothWidth / 2, near = 3.0
        /// A row in every span.
        func rows(_ spacing: Double, _ width: Double) -> [FinToe] {
            spans.flatMap { span -> [FinToe] in
                let isByBedAtStart = span.from > d.from + 1e-6, isByBedAtEnd = span.to < d.to - 1e-6
                if (isByBedAtStart || isByBedAtEnd), span.to - span.from < near { return [] }
                return teeth(from: span.from + (isByBedAtStart ? near : 0), to: span.to - (isByBedAtEnd ? near : 0), insetAtStart: 0.5,
                             insetAtEnd: 0.5, through: [], spacing: spacing).compactMap { s in
                    // There, or as near to it as there is footing.
                    [0, 0.5, -0.5, 1, -1, 1.5, -1.5, 2, -2].map { s + $0 }.first { $0 - half >= span.from - 1e-6 && $0 + half <= span.to + 1e-6 && hasFooting($0) }
                }.reduce(into: [Double]()) { row, s in
                    if row.last.map({ s - $0 > settings.toothWidth + 0.4 }) ?? true { row.append(s) }
                }.compactMap { s in (width > settings.thickness ? toe(d, s, width) : nil) ?? toe(d, s, settings.thickness) }
            }
        }
        /// Whether a toe can stand at `s`: not on a steep slope, nor far below the fin.
        func hasFooting(_ s: Double) -> Bool {
            let floors = [s - half, s, s + half].compactMap { d.value($0, \.floor, max) }, lows = [s - half, s, s + half].compactMap { d.value($0, \.low, max) }
            guard floors.count == 3, lows.count == 3 else { return false }
            return floors.max()! - floors.min()! <= settings.toothWidth * tan(50 * .pi / 180)
                && zip(lows, floors).allSatisfy { $0 - $1 <= settings.gap + 0.8 }
        }
        // Few and as small as hold it, so they leave little to see: wider before more. And weaker than the
        // fin right above them, or that breaks and leaves them on the part.
        func section(_ row: [FinToe]) -> Double { row.reduce(0) { sum, toe in
            let size = toe.contact.high - toe.contact.low
            return sum + size.x * size.y * size.y / 6
        } }
        let needed = Self.knock * (d.top - d.bottom) / Self.toeGrip, most = 0.75 * (d.to - d.from) * settings.thickness * settings.thickness / 6
        let few = rows(Self.toeSpacing, settings.thickness)
        if section(few) >= needed || d.pieces.contains(where: { $0.low.x <= map.bed && $0.to - $0.from > 1e-3 }) { return few }
        let width = (6 * min(needed * 1.1, most) / (Double(few.count) * settings.toothWidth)).squareRoot()
        let wide = rows(Self.toeSpacing, min(width, Self.toeWidth))
        if section(wide) >= needed { return wide }
        let many = rows(min(Self.narrowToeSpacing, settings.toothSpacing), settings.thickness)
        return section(many) > section(wide) ? many : wide
    }

    mutating func widenToes(_ k: Int) {
        for i in drafts[k].toes.indices where drafts[k].toes[i].width < Self.toeWidth {
            if let wide = toe(drafts[k], drafts[k].toes[i].s, Self.toeWidth) { drafts[k].toes[i] = wide }
        }
    }

    /// A toe `width` wide at `s`; nil where there is no ground under all of it, or something beside it.
    private func toe(_ d: FinDraft, _ s: Double, _ width: Double) -> FinToe? {
        guard let ground = ground(d, s, width) else { return nil }
        if width > settings.thickness {
            let half = settings.toothWidth / 2, reach = width / 2 + Self.toeFlare + settings.sideGap
            let hasRoom = [-reach, reach].allSatisfy { t in
                [s - half, s + half].allSatisfy { s in
                    map.columns.freeStretches(at: d.line.point(s) + d.line.across * t).contains {
                        // Level or going down beside it: rising ground would run into the flare.
                        ($0.floor?.z ?? -.infinity) <= ground.top + 0.05 && ($0.ceiling?.z ?? .infinity) > ground.top + Self.toeHeight + settings.gap
                    }
                }
            }
            guard hasRoom else { return nil }
        }
        return FinToe(s: s, width: width, contact: ground.contact)
    }

    /// The highest place under a toe, which it stands on, and what else of it is so near that the first
    /// layer sticks to it; nil where it isn't one surface, or too steep to stand on.
    private func ground(_ d: FinDraft, _ s: Double, _ width: Double) -> (top: Double, contact: (low: SIMD2<Double>, high: SIMD2<Double>))? {
        let half = settings.toothWidth / 2, middle = d.nearest(\.floor, from: s - half, to: s + half, sign: -1), steep = (width / 2 + half) * tan(50 * .pi / 180)
        let n = 5, cell = SIMD2(2 * half, width) / Double(n), corner = SIMD2(s - half, -width / 2)
        var heights: [(at: SIMD2<Double>, z: Double)] = []
        for i in 0..<n {
            for j in 0..<n {
                // From edge to edge, a hair inside: a fin can be flush with what it stands on.
                let at = corner + SIMD2(Double(i), Double(j)) * cell, size = SIMD2(2 * half, width) - 0.06
                let p = corner + 0.03 + SIMD2(Double(i), Double(j)) / Double(n - 1) * size
                guard let floor = map.columns.freeStretches(at: d.line.point(p.x) + d.line.across * p.y).compactMap(\.floor?.z).min(by: { abs($0 - middle) < abs($1 - middle) }),
                      abs(floor - middle) < steep else { return nil }
                heights.append((at, floor))
            }
        }
        let top = heights.reduce(-.infinity) { max($0, $1.z) }
        let touching = heights.filter { $0.z >= top - settings.gap / 2 }.map(\.at)
        return (top, (touching.reduce(SIMD2(repeating: .infinity), simd_min), touching.reduce(SIMD2(repeating: -.infinity), simd_max) + cell))
    }

    /// The block around a wide toe. Its narrowest place is the contact, one layer high; from there it
    /// flares out and runs up into the fin, so the fin breaks off at the part's surface, not above it.
    private func block(_ d: FinDraft, _ toe: FinToe) -> SupportPlan.Foot? {
        guard toe.width > settings.thickness, let ground = ground(d, toe.s, toe.width) else { return nil }
        let half = settings.toothWidth / 2, w = toe.width / 2, t = settings.thickness / 2
        let z = ground.top, neck = z + settings.gap, wide = w + Self.toeFlare, top = z + Self.toeHeight
        return SupportPlan.Foot(from: toe.s - half, to: toe.s + half, outline: [
            SIMD2(-w, z), SIMD2(w, z), SIMD2(w, neck), SIMD2(wide, neck + Self.toeFlare), SIMD2(t, top),
            SIMD2(-t, top), SIMD2(-wide, neck + Self.toeFlare), SIMD2(-w, neck),
        ], isToe: true)
    }

    /// Lifts the bottom of a fin off the part between its toes, in arches at 45°, so every layer of it
    /// starts on a toe: what hangs below them, down a slope, would start in the air.
    func standOnToes(_ d: inout FinDraft) {
        guard !d.toes.isEmpty else { return }
        let half = settings.toothWidth / 2
        /// Where a fin comes from: its toes, and where it stands on the bed.
        var roots = d.toes.map { (from: $0.s - half, to: $0.s + half, z: d.nearest(\.floor, from: $0.s - half, to: $0.s + half, sign: -1) + settings.gap) }
        for (a, b) in zip(d.pieces, d.pieces.dropFirst()) {
            if a.low.y <= map.bed, b.low.x > map.bed { roots.append((a.to, a.to, b.low.x)) }
            if a.low.y > map.bed, b.low.x <= map.bed { roots.append((a.to, a.to, a.low.y)) }
        }
        func arch(_ s: Double) -> Double { roots.reduce(.infinity) { min($0, $1.z + max($1.from - s, s - $1.to, 0)) } }
        var lifted: [FinPiece] = []
        for piece in d.pieces {
            guard piece.low.x > map.bed || piece.low.y > map.bed else { lifted.append(piece); continue }
            // Short enough that the arch is straight in each part.
            let turns = roots.flatMap { [$0.from, $0.to] }.filter { $0 > piece.from + 1e-6 && $0 < piece.to - 1e-6 }
            let steps = Int((piece.to - piece.from) / 0.5)
            let even = steps > 1 ? (1..<steps).map { piece.from + (piece.to - piece.from) * Double($0) / Double(steps) } : []
            var from = piece.from
            for to in (turns + even + [piece.to]).sorted() where to > from + 1e-9 {
                var part = piece
                part.cut(from: from, to: to)
                // Leaves something to hold where the fin is low.
                part.low = simd_max(part.low, simd_min(SIMD2(arch(from), arch(to)), part.high - 1.5))
                lifted.append(part)
                from = to
            }
        }
        d.pieces = lifted
    }
}
