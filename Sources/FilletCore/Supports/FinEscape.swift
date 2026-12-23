import Foundation
import simd

/// Whether fins can leave the part once they are snapped off: from inside a closed box, or a jar with
/// a neck narrower than they are, nobody gets them out.
///
/// A piece is moved about as it stands, over the bed and straight up or down at any place, until it is
/// clear of the part. Turning it isn't tried: a piece that only comes out turned is a puzzle.
extension SupportPlanner {
    /// Places tried before a hollow is too big to have missed the way out.
    private static let mostPlaces = 5000
    /// How far a piece is moved at a time, mm. An opening narrower than this and a fin's thickness is
    /// no way out.
    private static let stride = 2.0

    /// Someone rocks a fin loose and leans it over as it comes: up to 35°, where it is only this high.
    /// Enough to come out from under a brim whose edge is lower than its inside.
    private static let leaning = [1, 0.9, 0.82]
    /// What its edges may be in the way, as a share of its height there: it turns and bends a bit, and
    /// was fitted between surfaces that are round.
    private static let play = 0.2

    /// A place on a piece, seen from above, the heights it is at, and the one it leans over from.
    private typealias Post = (p: SIMD2<Double>, low: Double, high: Double, bottom: Double)

    /// Where a piece is stuck: whatever runs the same way, is no smaller and stands in there is stuck too.
    private struct Trap {
        var along: SIMD2<Double>
        var length: Double
        /// Around the places its middle got to.
        var low, high: SIMD2<Double>
    }

    /// Leaves out the pieces that can't leave the part, and returns the others.
    mutating func leaving(_ groups: [Group]) -> [Group] {
        var traps: [Trap] = []
        return groups.filter { g in
            // Tied fins are broken apart first.
            let sticks = Dictionary(grouping: g.fins) { drafts[$0].star.map { -1 - $0 } ?? $0 }.values.sorted { $0[0] < $1[0] }
            guard sticks.contains(where: { isStuck($0, &traps) }) else { return true }
            drop(g)
            return false
        }
    }

    /// Whether a fin by itself can't leave the part.
    func isStuck(_ d: FinDraft) -> Bool {
        !d.pieces.allSatisfy { max($0.low.x, $0.low.y) <= map.bed + 1e-6 } && trap(posts(d)) != nil
    }

    private func isStuck(_ fins: [Int], _ traps: inout [Trap]) -> Bool {
        let plates = fins.flatMap { [drafts[$0]] + drafts[$0].ribs }
        // Down through the bed: nearly all of them.
        if plates.allSatisfy({ $0.pieces.allSatisfy { max($0.low.x, $0.low.y) <= map.bed + 1e-6 } }) { return false }
        let posts = plates.flatMap { posts($0) }, along = plates[0].line.along, length = plates.reduce(0) { max($0, $1.to - $1.from) }
        let middle = posts.reduce(SIMD2<Double>.zero) { $0 + $1.p } / Double(max(posts.count, 1))
        if traps.contains(where: {
            abs(simd_dot($0.along, along)) > 0.999 && $0.length <= length + 0.5 && all(middle .>= $0.low - Self.stride) && all(middle .<= $0.high + Self.stride)
        }) { return true }
        guard let (low, high) = trap(posts) else { return false }
        traps.append(Trap(along: along, length: length, low: middle + low, high: middle + high))
        return true
    }

    private mutating func drop(_ group: Group) {
        for k in group.fins {
            drafts[k].isDropped = true
            drafts[k].isEnclosed = true
        }
    }

    private func posts(_ d: FinDraft) -> [Post] {
        let n = min(max(1, Int((d.to - d.from).rounded(.up))), 12), bottom = d.bottom, height = d.top - bottom
        return (0...n).compactMap { k in
            let s = d.from + (d.to - d.from) * Double(k) / Double(n)
            guard let low = d.value(s, \.low, max), let high = d.value(s, \.high, min), low < high else { return nil }
            let play = min((high - low) * Self.play + height * 0.03, (high - low) / 2)
            return (d.line.point(s), low + play, high - play, bottom)
        }
    }

    /// How far a piece can be moved about without getting out; nil when it does get out.
    private func trap(_ posts: [Post]) -> (low: SIMD2<Double>, high: SIMD2<Double>)? {
        let columns = map.columns, low = SIMD2(p: columns.low), high = SIMD2(p: columns.high)
        /// Whether there is room for it `d` away, and whether it is out of the part there.
        func look(_ d: SIMD2<Double>) -> (isFree: Bool, isOut: Bool) {
            var fits = Self.leaning.map { _ in true }, up = true, down = true, beside = true
            for post in posts {
                let p = post.p + d
                if p.x < low.x || p.y < low.y || p.x > high.x || p.y > high.y { continue }
                beside = false
                let rooms = columns.freeStretches(at: p)
                var isBelow = false, isAbove = false
                for (k, lean) in Self.leaning.enumerated() where fits[k] {
                    let from = post.bottom + (post.low - post.bottom) * lean, to = post.bottom + (post.high - post.bottom) * lean
                    if let room = rooms.first(where: { ($0.floor?.z ?? -.infinity) <= from && ($0.ceiling?.z ?? .infinity) >= to }) {
                        isAbove = isAbove || room.ceiling == nil
                        isBelow = isBelow || room.floor == nil
                    } else {
                        fits[k] = false
                    }
                }
                guard fits.contains(true) else { return (false, false) }
                up = up && isAbove
                down = down && isBelow
            }
            return (true, beside || up || down)
        }
        struct Step: Hashable { var x, y: Int }
        // Straight ahead first, which is the way out of most places.
        let farthest = Int(simd_length(high - low) / Self.stride) + 1
        for k in 0..<16 {
            let turn = Double(k) * .pi / 8, way = SIMD2(cos(turn), sin(turn))
            for n in 1...farthest {
                let (isFree, isOut) = look(way * Double(n) * Self.stride)
                if isOut { return nil }
                if !isFree { break }
            }
        }
        var seen: Set<Step> = [Step(x: 0, y: 0)], next = [Step(x: 0, y: 0)]
        while let s = next.popLast(), seen.count < Self.mostPlaces {
            for to in [Step(x: s.x + 1, y: s.y), Step(x: s.x - 1, y: s.y), Step(x: s.x, y: s.y + 1), Step(x: s.x, y: s.y - 1)] where seen.insert(to).inserted {
                let (isFree, isOut) = look(SIMD2(Double(to.x), Double(to.y)) * Self.stride)
                if isOut { return nil }
                if isFree { next.append(to) }
            }
        }
        let x = seen.map(\.x), y = seen.map(\.y)
        return (SIMD2(Double(x.min()!), Double(y.min()!)) * Self.stride, SIMD2(Double(x.max()!), Double(y.max()!)) * Self.stride)
    }
}
