import Foundation
import simd

/// The contact points between a fin and the overhang it holds.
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
}
