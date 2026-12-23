import Foundation
import simd

/// A stretch of a fin between two places where its outline may turn.
struct FinPiece: Sendable {
    var from, to: Double
    /// Bottom and top of the fin, and the surfaces below and above it, at both ends.
    var low, high, floor, roof: SIMD2<Double>
    /// Under the overhang it is for, not beside it.
    var isWanted: Bool
    /// Whether the overhang is level enough for teeth that touch all along.
    var isLevel = false

    /// One room from end to end, high enough all along. The two ends may lie in rooms above each other.
    var isPassable: Bool { min(high.x, high.y) - max(low.x, low.y) >= SupportPlanner.minimumHeight }

    func at(_ s: Double, _ value: SIMD2<Double>) -> Double {
        to > from ? value.x + (value.y - value.x) * min(max((s - from) / (to - from), 0), 1) : value.x
    }

    mutating func cut(from a: Double, to b: Double) {
        let old = self
        low = SIMD2(old.at(a, low), old.at(b, low))
        high = SIMD2(old.at(a, high), old.at(b, high))
        floor = SIMD2(old.at(a, floor), old.at(b, floor))
        roof = SIMD2(old.at(a, roof), old.at(b, roof))
        from = a
        to = b
    }
}

/// A fin before its outline is drawn.
struct FinDraft: Sendable {
    var region: Int
    var line: FinLine
    var pieces: [FinPiece]
    var teeth: [Double]
    var toes: [FinToe]
    /// Plates square to it, each a draft of its own that starts in its middle.
    var ribs: [FinDraft] = []
    /// Meets the other fins with this number in the middle of a star.
    var star: Int?
    /// Can't stand, or is stuck, and is left out.
    var isDropped = false
    /// Stands less firmly than the rules ask, under a lowest point that nothing better fits under.
    var isShaky = false
    /// There is no way out of the part for it.
    var isEnclosed = false

    var from: Double { pieces[0].from }
    var to: Double { pieces[pieces.count - 1].to }
    var bottom: Double { pieces.reduce(.infinity) { min($0, $1.low.x, $1.low.y) } }
    var top: Double { pieces.reduce(-.infinity) { max($0, $1.high.x, $1.high.y) } }
    /// The part of it under the overhang.
    var wanted: ClosedRange<Double> {
        let under = pieces.filter(\.isWanted)
        return under.isEmpty ? from...to : under[0].from...under[under.count - 1].to
    }

    /// The lowest (`sign` 1) or highest (−1) height of one of the pieces' surfaces over a stretch.
    func nearest(_ surface: KeyPath<FinPiece, SIMD2<Double>>, from: Double, to: Double, sign: Double) -> Double {
        var nearest = Double.infinity
        for p in pieces where p.to > from + 1e-9 && p.from < to - 1e-9 {
            for s in [max(p.from, from), min(p.to, to)] { nearest = min(nearest, p.at(s, p[keyPath: surface]) * sign) }
        }
        return nearest * sign
    }

    /// Height of one of the pieces' surfaces at `s`; the worst of both where it jumps.
    func value(_ s: Double, _ of: KeyPath<FinPiece, SIMD2<Double>>, _ worst: (Double, Double) -> Double) -> Double? {
        var found: Double?
        for p in pieces where p.from - 1e-9 <= s && p.to + 1e-9 >= s {
            let z = p.at(s, p[keyPath: of])
            found = found.map { worst($0, z) } ?? z
        }
        return found
    }
}

/// Where a fin touches the part it stands on.
struct FinToe: Hashable, Sendable {
    /// Middle, along the fin's line.
    var s: Double
    /// Size across the fin: wider than the fin where there is room, so it doesn't rock.
    var width: Double
    /// What of it really touches, as (along the fin's line, to its left): on a slope only the upper edge.
    var contact: (low: SIMD2<Double>, high: SIMD2<Double>)

    static func == (a: FinToe, b: FinToe) -> Bool { a.s == b.s && a.width == b.width }
    func hash(into hasher: inout Hasher) { hasher.combine(s); hasher.combine(width) }
}

/// Ties between two fins, one above another: each an arch that leans on both at 45°, so it prints
/// without anything below it.
struct FinTie: Sendable {
    /// The two fins, as indices of their drafts.
    var a, b: Int
    /// Their middles.
    var from, to: SIMD2<Double>
    /// Heights where a tie starts from the fins.
    var levels: [Double]
    /// The most height without a tie, also below the first and above the last.
    var widestStorey: Double

    var length: Double { simd_distance(from, to) }
}
