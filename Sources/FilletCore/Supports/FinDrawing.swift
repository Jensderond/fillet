import Foundation
import simd

/// Turns drafts into outlines to build.
extension SupportPlanner {
    func finished(_ i: Int) -> SupportPlan.Fin {
        let d = drafts[i]
        func tooth(_ d: FinDraft, _ s: Double, _ surface: KeyPath<FinPiece, SIMD2<Double>>, _ sign: Double) -> SupportPlan.Tooth {
            let p = d.line.point(s), half = settings.toothWidth / 2
            return SupportPlan.Tooth(s: s, width: settings.toothWidth, point: SIMD3(p.x, p.y, d.nearest(surface, from: s - half, to: s + half, sign: sign)))
        }
        let ribs = d.ribs.map { rib in
            SupportPlan.Rib(line: rib.line, outline: outline(rib, teeth: rib.teeth, toes: []), body: outline(rib, teeth: [], toes: []),
                            teeth: rib.teeth.map { tooth(rib, $0, \.roof, 1) })
        }
        return SupportPlan.Fin(
            line: d.line, thickness: settings.thickness, outline: outline(d, teeth: d.teeth, toes: d.toes),
            body: outline(d, teeth: [], toes: []), teeth: d.teeth.map { tooth(d, $0, \.roof, 1) },
            footTeeth: d.toes.map { tooth(d, $0.s, \.floor, -1) }, feet: feet(i), ribs: ribs, overhang: d.region)
    }

    private func outline(_ d: FinDraft, teeth: [Double], toes: [FinToe]) -> [SIMD2<Double>] {
        let bottom = edge(d, teeth: toes.map(\.s), \.low, \.floor, sign: -1), top = edge(d, teeth: teeth, \.high, \.roof, sign: 1)
        return Self.cleaned(bottom + top.reversed())
    }

    /// Ties as outlines: an arch at 45° from each fin to the middle between them.
    func ties(_ tie: FinTie) -> [SupportPlan.Tie] {
        let length = tie.length, along = (tie.to - tie.from) / length
        let line = FinLine(along: along, offset: simd_dot(tie.from, SIMD2(-along.y, along.x))), start = simd_dot(tie.from, along)
        return tie.levels.map { z in
            let up = Self.tieHeight, rise = length / 2
            return SupportPlan.Tie(line: line, outline: [
                SIMD2(start, z), SIMD2(start + rise, z + rise), SIMD2(start + length, z),
                SIMD2(start + length, z + up), SIMD2(start + rise, z + rise + up), SIMD2(start, z + up),
            ])
        }
    }

    /// The top (`sign` 1) or bottom (−1) edge of a fin from start to end, reaching the surface at each tooth.
    private func edge(_ d: FinDraft, teeth: [Double], _ plain: KeyPath<FinPiece, SIMD2<Double>>, _ surface: KeyPath<FinPiece, SIMD2<Double>>,
                      sign: Double) -> [SIMD2<Double>] {
        let half = settings.toothWidth / 2
        var points: [SIMD2<Double>] = []
        func add(_ from: Double, _ to: Double, _ value: KeyPath<FinPiece, SIMD2<Double>>, atLeast: Double? = nil) {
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
    /// part and the other fins leave room for; and wide toes where it stands on the part.
    private func feet(_ i: Int) -> [SupportPlan.Foot] {
        let d = drafts[i], half = settings.thickness / 2
        let wanted = (settings.foot ?? min(max((d.top - map.bed) / 6, 3), 6)) / 2
        var feet = d.toes.filter { $0.width > settings.thickness }.map { toe in
            let end = settings.toothWidth / 2
            return SupportPlan.Foot(from: toe.s - end, to: toe.s + end, halfWidth: toe.width / 2, bottom: d.nearest(\.floor, from: toe.s - end, to: toe.s + end, sign: -1),
                                    height: settings.gap + Self.footHeight, isToe: true)
        }
        guard wanted > half + 0.2 else { return feet }
        let others = drafts.indices.filter { $0 != i }.flatMap { [drafts[$0]] + drafts[$0].ribs }
            .filter { $0.bottom < map.bed + Self.footHeight + settings.sideGap }
        /// How far to the side a foot can go at `s`.
        func room(_ s: Double) -> Double {
            let p = d.line.point(s)
            var width = wanted
            for o in others {
                width = min(width, (distance(p, o.line.point(o.from), o.line.point(o.to)) - Self.footGap) / 2)
            }
            // Also ahead and behind: a foot's corner may be nearer to a round part than its side.
            let around = [0, settings.sideGap - 0.01, 0.01 - settings.sideGap].map { d.line.along * $0 }, apart = max(Self.footGap, settings.sideGap)
            for side in [1.0, -1.0] {
                var t = half
                while t < width + apart {
                    t += 0.2
                    let q = p + d.line.across * side * t
                    guard around.allSatisfy({ map.columns.isFree(at: q + $0, from: map.bed + 1e-3, to: map.bed + Self.footHeight + settings.gap) })
                    else { width = min(width, t - 0.2 - apart); break }
                }
            }
            return width
        }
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
                                             bottom: map.bed, height: Self.footHeight))
                k = end
            }
        }
        return feet
    }
}
