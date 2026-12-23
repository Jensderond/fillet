import Foundation
import simd

/// The contact points between a fin and the part.
extension SupportPlanner {
    /// The teeth that touch the overhang: a row under every level stretch and one under every lowest
    /// point. A fin with neither gets a single one where the overhang is lowest, so it isn't a loose piece.
    func topTeeth(_ d: FinDraft, isHeldAtStart: Bool, isHeldAtEnd: Bool, islands: [Double]) -> [Double] {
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
        var lowest = (height: Double.infinity, s: under.lowerBound)
        for p in d.pieces where p.isWanted {
            if p.roof.x < lowest.height - 1e-3 { lowest = (p.roof.x, p.from) }
            if p.roof.y < lowest.height - 1e-3 { lowest = (p.roof.y, p.to) }
        }
        let inset = min(half + 0.5, (under.upperBound - under.lowerBound) / 2)
        return contact(d, min(max(lowest.s, under.lowerBound + inset), under.upperBound - inset), in: under).map { [$0] } ?? []
    }

    /// Middles of the teeth along a stretch: one at each end, less what to stay back from it, one
    /// through every given place, and no two farther apart than `spacing`.
    func teeth(from: Double, to: Double, insetAtStart: Double, insetAtEnd: Double, through: [Double], spacing: Double) -> [Double] {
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
    func hasContact(_ d: FinDraft, _ s: Double) -> Bool {
        let half = settings.toothWidth / 2
        let above = [s - half, s, s + half].compactMap { p -> Double? in
            guard let roof = d.value(p, \.roof, min), let high = d.value(p, \.high, min) else { return nil }
            return roof - high
        }
        return above.contains { $0 <= settings.gap + 0.8 }
    }

    /// `s`, or the nearest place to it with something to touch.
    func contact(_ d: FinDraft, _ s: Double, in range: ClosedRange<Double>) -> Double? {
        for shift in [0, 0.4, -0.4, 0.8, -0.8, 1.2, -1.2, 1.6, -1.6] where range.contains(s + shift) && hasContact(d, s + shift) { return s + shift }
        return nil
    }

    /// Toes under the parts of a fin that stand on the part. None on a steep slope, which they would
    /// slide off, nor close to where the fin stands on the bed, which carries it.
    func toes(_ d: FinDraft) -> [FinToe] {
        var spans: [(from: Double, to: Double)] = []
        for p in d.pieces where p.low.x > map.bed + 1e-6 || p.low.y > map.bed + 1e-6 {
            if let last = spans.last, p.from - last.to < 1e-6 { spans[spans.count - 1].to = p.to } else { spans.append((p.from, p.to)) }
        }
        let half = settings.toothWidth / 2, near = 3.0
        var result: [FinToe] = []
        for span in spans {
            let isByBedAtStart = span.from > d.from + 1e-6, isByBedAtEnd = span.to < d.to - 1e-6
            if (isByBedAtStart || isByBedAtEnd), span.to - span.from < near { continue }
            func row(_ spacing: Double) -> [FinToe] {
                teeth(from: span.from + (isByBedAtStart ? near : 0), to: span.to - (isByBedAtEnd ? near : 0), insetAtStart: 0.5,
                      insetAtEnd: 0.5, through: [], spacing: spacing).filter { s in
                    let floors = [s - half, s, s + half].compactMap { d.value($0, \.floor, max) }, lows = [s - half, s, s + half].compactMap { d.value($0, \.low, max) }
                    guard floors.count == 3, lows.count == 3 else { return false }
                    return floors.max()! - floors.min()! <= settings.toothWidth * tan(50 * .pi / 180)
                        && zip(lows, floors).allSatisfy { $0 - $1 <= settings.gap + 0.8 }
                }.map { FinToe(s: $0, width: toeWidth(d, $0)) }
            }
            // Wide ones hold it upright by themselves; narrow ones need to be many.
            let wide = row(Self.toeSpacing)
            result += wide.allSatisfy { $0.width > settings.thickness } ? wide : row(min(Self.narrowToeSpacing, settings.toothSpacing))
        }
        return result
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

    /// How wide a toe can be at `s`: as wide as the surface below is level and nothing is beside it.
    private func toeWidth(_ d: FinDraft, _ s: Double) -> Double {
        let half = settings.toothWidth / 2, floor = d.nearest(\.floor, from: s - half, to: s + half, sign: -1)
        for width in [Self.toeWidth, Self.toeWidth * 0.7] where width > settings.thickness {
            let isLevel = [-width / 2, 0, width / 2].allSatisfy { t in
                [s - half, s + half].allSatisfy { s in
                    map.columns.freeStretches(at: d.line.point(s) + d.line.across * t).contains {
                        abs(($0.floor?.z ?? -.infinity) - floor) < 0.02 && ($0.ceiling?.z ?? .infinity) > floor + Self.footHeight + 2 * settings.gap
                    }
                }
            }
            // And clear of what stands beside it.
            let reach = width / 2 + settings.sideGap
            let isClear = [-reach, reach].allSatisfy { t in
                [s - half, s + half].allSatisfy { s in
                    map.columns.isFree(at: d.line.point(s) + d.line.across * t, from: floor + 0.05, to: floor + Self.footHeight + 2 * settings.gap)
                }
            }
            if isLevel && isClear { return width }
        }
        return settings.thickness
    }
}
