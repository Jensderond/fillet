import Foundation
import simd

/// Where fins run along the slicer's lines instead of across them: a rounded corner beside the last
/// fin, the ends of a belly, a strip beside a wall. The fin there gets ribs, square to it, that reach
/// out under those lines like the brackets of a shelf.
extension SupportPlanner {
    /// The lowest a rib may be where it ends.
    static let ribTip = 1.2
    /// Adds ribs under the rounded parts of an overhang whose layers' edges run along the fins.
    mutating func addRibs(_ r: Int, along: SIMD2<Double>) {
        let region = map.regions[r], across = SIMD2(-along.y, along.x), half = settings.thickness / 2
        let mine = drafts.indices.filter { drafts[$0].region == r && abs(simd_dot(drafts[$0].line.along, along)) > 0.999 }
        guard !mine.isEmpty else { return }

        // The cells whose lines no fin crosses.
        var bare: Set<Int32> = []
        for i in region.nodes {
            let node = map.nodes[Int(i)], slope = map.columns.triangles[Int(node.triangle)].slope, size = simd_length(slope)
            guard size > OverhangMap.level, size < OverhangMap.carriesItself, abs(simd_dot(slope, across)) > size * 0.64 else { continue }
            let p = map.point(node), s = simd_dot(p, along), t = simd_dot(p, across)
            let isCarried = mine.contains { k in
                let d = drafts[k], u = simd_dot(d.line.along, along)
                return abs(d.line.offset * u - t) < half + 0.3 && s * u > d.from && s * u < d.to
            }
            if !isCarried { bare.insert(i) }
        }

        while let first = bare.first {
            // One strip: what hangs together.
            var strip = [first], k = 0
            bare.remove(first)
            while k < strip.count {
                let next = map.nodes[Int(strip[k])].next
                for n in 0..<4 where next[n] >= 0 && bare.remove(next[n]) != nil { strip.append(next[n]) }
                k += 1
            }
            let places = strip.map { i in SIMD2(simd_dot(map.point(map.nodes[Int(i)]), along), simd_dot(map.point(map.nodes[Int(i)]), across)) }
            let low = places.reduce(places[0], simd_min), high = places.reduce(places[0], simd_max)
            guard high.x - low.x > settings.spacing, Double(strip.count) * map.cell * map.cell > 1 else { continue }

            // Level with an end that is open, or else a spacing from it.
            func end(_ s: Double, _ side: Double) -> Anchor {
                let open = region.open.filter {
                    let m = ($0.a + $0.b) / 2, t = simd_dot(m, across)
                    return simd_dot($0.outward, along) * side > 0.9 && abs(simd_dot(m, along) - s) < 1 && t > low.y - 1 && t < high.y + 1
                }
                guard let edge = open.map({ simd_dot($0.a, along) * side }).max() else { return Anchor(offset: s, kind: .wall) }
                return Anchor(offset: (edge - half) * side, kind: .side)
            }
            for s in Self.divided([end(low.x, -1), end(high.x, 1)], by: settings.spacing) {
                let near = places.filter { abs($0.x - s) < settings.spacing / 2 }.map(\.y)
                guard let from = near.min(), let to = near.max() else { continue }
                // From the nearest fin beside it.
                let choices = mine.compactMap { k -> (fin: Int, side: Double, reach: Double)? in
                    let u = simd_dot(drafts[k].line.along, along).rounded(), offset = drafts[k].line.offset * u
                    guard s * u > drafts[k].from + half, s * u < drafts[k].to - half else { return nil }
                    return (from + to) / 2 > offset ? (k, u, to - offset) : (k, -u, offset - from)
                }
                guard let best = choices.min(by: { $0.reach < $1.reach }), best.reach < 2.5 * settings.spacing else { continue }
                let u = simd_dot(drafts[best.fin].line.along, along).rounded()
                addRib(to: best.fin, at: s * u, side: best.side, reach: best.reach + map.cell)
            }
        }
    }

    /// Adds ribs under open edges that cross the row where no fin comes: the outer walls follow the
    /// edge and would hang for all that length. A rib carries them lengthwise. An end that something
    /// holds needs none within a spacing and a bit.
    mutating func addEdgeRibs(_ r: Int, along: SIMD2<Double>) {
        let region = map.regions[r], across = SIMD2(-along.y, along.x), half = settings.thickness / 2
        for side in [1.0, -1.0] {
            // The edge as stretches along `across`, at a place `s` along the fins.
            let edges = region.open.filter { !$0.isRising && simd_dot($0.outward, along) * side > 0.99 }
                .map { e in (s: simd_dot((e.a + e.b) / 2, along), t: [simd_dot(e.a, across), simd_dot(e.b, across)].sorted()) }
                .sorted { ($0.s, $0.t[0]) < ($1.s, $1.t[0]) }
            var spans: [(s: Double, from: Double, to: Double)] = []
            for e in edges {
                if let last = spans.last, abs(last.s - e.s) < 0.1, e.t[0] - last.to < 0.1 {
                    spans[spans.count - 1].to = max(last.to, e.t[1])
                } else {
                    spans.append((e.s, e.t[0], e.t[1]))
                }
            }
            for span in spans {
                let s = span.s - side * half
                let mine = drafts.indices.compactMap { k -> (fin: Int, t: Double)? in
                    let d = drafts[k], u = simd_dot(d.line.along, along)
                    guard d.region == r, abs(u) > 0.999, d.from <= s * u, d.to >= s * u else { return nil }
                    return (k, d.line.offset * u.rounded())
                }.filter { $0.t > span.from - 0.5 && $0.t < span.to + 0.5 }.sorted { $0.t < $1.t }
                guard let first = mine.first, let last = mine.last else { continue }
                /// Whether something holds the edge where it ends.
                func isHeld(_ t: Double, _ way: Double) -> Bool {
                    map.isHeld(at: along * (span.s - side * 0.2) + across * (t + way * 0.1), z: roof(first.fin, s), outward: across * way)
                }
                func roof(_ k: Int, _ s: Double) -> Double {
                    drafts[k].value(s * simd_dot(drafts[k].line.along, along).rounded(), \.roof, min) ?? 0
                }
                for (end, fin, way) in [(span.from, first, -1.0), (span.to, last, 1.0)] {
                    let gap = abs(end - fin.t), held = isHeld(end, way)
                    guard gap > (held ? settings.spacing * 1.2 : 2) else { continue }
                    let u = simd_dot(drafts[fin.fin].line.along, along).rounded()
                    // As far as leaves a spacing to what holds the edge, or to its open end.
                    addRib(to: fin.fin, at: s * u, side: way * u, reach: min(held ? gap - settings.spacing * 0.8 : gap, 2.5 * settings.spacing))
                }
                // Between two fins with something in between that keeps a third one out: from both, side
                // by side as far in as the lines there have nothing halfway either.
                for (a, b) in zip(mine, mine.dropFirst()) where b.t - a.t > settings.spacing * 1.3 {
                    for k in 0..<3 {
                        let s = s - side * settings.thickness * Double(k)
                        guard map.region(at: along * s + across * ((a.t + b.t) / 2), z: roof(a.fin, s)) == r else { break }
                        for (fin, way) in [(a.fin, 1.0), (b.fin, -1.0)] {
                            let u = simd_dot(drafts[fin].line.along, along).rounded()
                            addRib(to: fin, at: s * u, side: way * u, reach: (b.t - a.t - settings.spacing * 0.8) / 2)
                        }
                    }
                }
            }
        }
    }

    /// Where fins or ribs go between fixed places: on each but the walls, and between two of them so
    /// that none are farther apart than `spacing`.
    static func divided(_ anchors: [Anchor], by spacing: Double) -> [Double] {
        var offsets = anchors.filter { $0.kind != .wall }.map(\.offset)
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            let n = Int(((b.offset - a.offset) / spacing - 1e-6).rounded(.up))
            guard n > 1 else { continue }
            offsets += (1..<n).map { a.offset + (b.offset - a.offset) * Double($0) / Double(n) }
        }
        return offsets.sorted()
    }

    /// A rib on fin `k` at `s` along it, going to its left (`side` 1) or right for as far as the
    /// overhang goes, at most `reach` from the fin's middle.
    mutating func addRib(to k: Int, at s: Double, side: Double, reach: Double) {
        let d = drafts[k], out = d.line.across * side, root = d.line.point(s)
        guard let top = d.value(s, \.high, min), let bottom = d.value(s, \.low, max) else { return }
        let line = FinLine(along: out, offset: simd_dot(root, SIMD2(-out.y, out.x))), start = simd_dot(root, out)
        let section = sections.section(line, from: start, to: start + reach, region: d.region, map: map, settings: settings,
                                 blocks: drafts.indices.filter { $0 != k }.flatMap { blocks(drafts[$0], line) })
        // Follows the overhang from the fin outwards, until something is in the way.
        var last = FinPiece(from: start, to: start, low: SIMD2(repeating: bottom), high: SIMD2(repeating: top), floor: SIMD2(repeating: bottom),
                            roof: SIMD2(repeating: top), isWanted: false)
        var pieces: [FinPiece] = []
        for cell in section.cells {
            var next: FinPiece?
            if let a = cell.start.wanted, let b = cell.end.wanted {
                let piece = piece(cell, cell.start.rooms[a], cell.end.rooms[b], isWanted: true)
                if piece.isPassable, joins(last, piece) { next = piece }
            }
            guard let next = next ?? follow(cell, from: last, forward: true, top: last.high.y) else { break }
            pieces.append(next)
            last = next
        }
        while let end = pieces.last, !end.isWanted { pieces.removeLast() }
        guard let end = pieces.last?.to, end - start > settings.thickness / 2 + 0.6 else { return }

        // Its bottom leans out at 45°, which prints by itself and needs no foot.
        let root45 = pieces.reduce(.infinity) { min($0, $1.high.x - ($1.from - start), $1.high.y - ($1.to - start)) } - Self.ribTip
        for i in pieces.indices {
            pieces[i].low = simd_max(pieces[i].low, SIMD2(root45 + pieces[i].from - start, root45 + pieces[i].to - start))
        }
        // Past something it goes over it doesn't come down again: that would start in the air.
        var least = -Double.infinity
        for i in pieces.indices {
            for end in 0...1 where pieces[i].low[end] > map.bed {
                least = max(least, pieces[i].low[end])
                pieces[i].low[end] = least
            }
        }
        guard pieces.allSatisfy(\.isPassable) else { return }
        var rib = FinDraft(region: d.region, line: line, pieces: pieces, teeth: [], toes: [])
        // Teeth only where it is long and level enough to need its own.
        let level = pieces.filter(\.isLevel).reduce(0) { $0 + $1.to - $1.from }
        if level > settings.toothSpacing { rib.teeth = topTeeth(rib, isHeldAtStart: true, isHeldAtEnd: false, islands: []) }
        drafts[k].ribs.append(rib)
    }

    /// Adds arms to both sides of every fin, about a spacing apart and just past the middle between two
    /// fins: whichever way the slicer lays its lines, none runs along a fin with nothing below it. The
    /// arms of two neighbours take turns, so each fin still comes off by itself.
    mutating func addArms(_ r: Int) {
        let mine = drafts.indices.filter { drafts[$0].region == r }, half = settings.thickness / 2
        for k in mine {
            let d = drafts[k], under = d.wanted, length = under.upperBound - under.lowerBound
            guard length > 2 else { continue }
            let count = max(1, Int((length / settings.spacing).rounded(.up)))
            for i in 0..<count {
                for (side, place) in [(1.0, 0.25), (-1.0, 0.75)] {
                    let s = under.lowerBound + length * (Double(i) + place) / Double(count), root = d.line.point(s), out = d.line.across * side
                    // How far off the next fin on that side is.
                    let next = mine.filter { $0 != k }.compactMap { j -> Double? in
                        let o = drafts[j], away = simd_dot(o.line.across, out)
                        guard abs(away) > 0.3 else { return nil }
                        let t = (o.line.offset - simd_dot(root, o.line.across)) / away, p = simd_dot(root + out * t, o.line.along)
                        return t > half && p > o.from - 1 && p < o.to + 1 ? t : nil
                    }.min() ?? .infinity
                    addRib(to: k, at: s, side: side, reach: next < settings.spacing * 1.5 ? next / 2 + half : settings.spacing)
                }
            }
        }
    }

    // MARK: Strips

    /// A line under a strip so narrow that a fin across it would topple.
    struct Stub: Sendable {
        var line: FinLine
        /// The open end of the strip along the line, and the one something holds.
        var open, held: Double
    }

    /// Holds up a narrow strip beside a wall: one fin along its open edge, with ribs back to the wall.
    /// Returns whether it could.
    mutating func holdStrip(_ r: Int, _ stubs: [Stub], around lines: ClosedRange<Double>) -> Bool {
        let half = settings.thickness / 2, across = stubs[0].line.across
        let side = stubs[0].open > stubs[0].held ? 1.0 : -1.0
        // The edge that sticks out least, so the fin is under all of it.
        let open = stubs.map { $0.open * side }.min()! * side - half * side
        let line = FinLine(along: across, offset: -open)
        let margin = settings.spacing
        let found = fins(r, line, within: lines.lowerBound - margin...lines.upperBound + margin, around: drafts).fins
            .filter { d in stubs.contains { d.from < $0.line.offset && d.to > $0.line.offset } }
        guard !found.isEmpty else { return false }
        for fin in found {
            drafts.append(fin)
            for stub in stubs where fin.from < stub.line.offset - half && fin.to > stub.line.offset + half {
                // Its left is where `along` comes from.
                addRib(to: drafts.count - 1, at: stub.line.offset, side: side, reach: abs(stub.open - stub.held))
            }
        }
        return true
    }
}
