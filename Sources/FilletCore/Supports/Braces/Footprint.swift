import Foundation
import simd

/// What something stands on, seen from above: enough to say how hard it is to tip.
struct Footprint: Hashable, Sendable {
    /// In mm².
    private(set) var area = 0.0
    /// Area × position, and area × the products xx, xy and yy: they add up.
    private var first = SIMD2<Double>.zero
    private var second = SIMD3<Double>.zero
    /// Its outermost points.
    private(set) var hull: [SIMD2<Double>] = []

    /// A rectangle `width` wide along a line on the bed.
    init(along line: FinLine, from: Double, to: Double, width: Double) {
        let half = line.across * (width / 2), a = line.point(from), b = line.point(to)
        area = (to - from) * width
        let middle = (a + b) / 2, d = line.along, c = line.across
        first = middle * area
        func square(_ v: SIMD2<Double>) -> SIMD3<Double> { SIMD3(v.x * v.x, v.x * v.y, v.y * v.y) }
        let spread = square(d) * ((to - from) * (to - from) / 12) + square(c) * (width * width / 12)
        second = (square(middle) + spread) * area
        hull = [a - half, b - half, b + half, a + half]
    }

    init() {}

    var middle: SIMD2<Double> { first / max(area, 1e-12) }

    static func += (a: inout Footprint, b: Footprint) {
        a.area += b.area
        a.first += b.first
        a.second += b.second
        a.hull += b.hull
    }

    /// Leaves out the points inside, once everything is added.
    mutating func tidy() { hull = Self.hull(of: hull) }

    /// Second moments about the middle, turned inside out: how hard each point is pulled off the bed by
    /// a torque of 1 N·mm. Nil for something without a width.
    private var pull: simd_double2x2? {
        let c = middle, xx = second.x - area * c.x * c.x, xy = second.y - area * c.x * c.y, yy = second.z - area * c.y * c.y
        let det = xx * yy - xy * xy
        guard det > 1e-9 else { return nil }
        return simd_double2x2(SIMD2(yy, -xy) / det, SIMD2(-xy, xx) / det)
    }

    /// Per outermost point: the direction in which it lifts first when something falls that way, and the
    /// section modulus then, mm³. The least of them is the least of all directions.
    var weakest: [(direction: SIMD2<Double>, modulus: Double)] {
        guard let pull else { return [] }
        return hull.compactMap { p in
            let g = pull * (p - middle), size = simd_length(g)
            return size > 0 ? (-g / size, 1 / size) : nil
        }
    }

    /// The section modulus for falling towards `direction`, mm³.
    func modulus(towards direction: SIMD2<Double>) -> Double {
        guard let pull else { return 0 }
        let g = pull * direction, c = middle
        return 1 / max(hull.reduce(0) { max($0, -simd_dot(g, $1 - c)) }, 1e-12)
    }

    /// Andrew's monotone chain.
    static func hull(of points: [SIMD2<Double>]) -> [SIMD2<Double>] {
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard sorted.count > 3 else { return sorted }
        func half(_ points: some Sequence<SIMD2<Double>>) -> [SIMD2<Double>] {
            var kept: [SIMD2<Double>] = []
            for p in points {
                while kept.count > 1 {
                    let a = kept[kept.count - 1] - kept[kept.count - 2], b = p - kept[kept.count - 2]
                    guard a.x * b.y - a.y * b.x <= 0 else { break }
                    kept.removeLast()
                }
                kept.append(p)
            }
            return Array(kept.dropLast())
        }
        return half(sorted) + half(sorted.reversed())
    }
}
