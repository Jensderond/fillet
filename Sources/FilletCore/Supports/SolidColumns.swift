import FilletKernel
import Foundation
import simd

/// Vertical columns through a set of bodies: which stretches along the line above a point on the
/// bed are solid and which are free.
///
/// It counts how deep a line is inside the bodies over all their meshes at once, so bodies that
/// overlap, touch or stand inside each other read as one solid, without a boolean. The meshes must
/// be closed; where the count is off (a hole in an imported mesh) a stretch may come out wrong, but
/// nothing fails.
struct SolidColumns: Sendable {
    /// One triangle of a body's mesh, and how its surface runs.
    struct Triangle: Sendable {
        var a, b, c: SIMD3<Double>
        /// Index of the body, as passed to the initialiser.
        var body: Int32
        /// B-rep face of that body, −1 when unknown.
        var face: Int32
        /// Height of the outward unit normal: −1 is a flat ceiling, 1 a flat floor, 0 a wall.
        var up: Double
        /// How fast its height changes along x and y; zero for a wall.
        var slope: SIMD2<Double>
        /// The height of a level one, as an exported file spells it (see `Levels`).
        var level: Double?

        var lowest: Double { min(a.z, b.z, c.z) }
        var highest: Double { max(a.z, b.z, c.z) }
        var area: Double { simd_length(simd_cross(b - a, c - a)) / 2 }

        /// Its height at a point above or below it.
        func height(at p: SIMD2<Double>) -> Double {
            if let level { return level }
            let z = a.z + slope.x * (p.x - a.x) + slope.y * (p.y - a.y)
            return min(max(z, lowest), highest)
        }
    }

    /// Where a column passes a surface.
    struct Surface: Hashable, Sendable {
        var z: Double
        var triangle: Int32
    }

    /// A stretch of a column with nothing in it.
    struct FreeStretch: Hashable, Sendable {
        /// The surface below it; nil when it goes down forever.
        var floor: Surface?
        /// The underside above it; nil when it goes up forever.
        var ceiling: Surface?

        /// Free height, counted from `bed` when nothing is below.
        func height(above bed: Double) -> Double { (ceiling?.z ?? .infinity) - max(floor?.z ?? bed, bed) }
    }

    let triangles: [Triangle]
    /// Lowest and highest corner over all bodies.
    let low: SIMD3<Double>
    let high: SIMD3<Double>

    private let grid: Grid
    /// Triangles per grid cell: `items[starts[i]..<starts[i + 1]]`.
    private let starts: [Int32]
    private let items: [Int32]

    /// Closer than this, two surfaces of touching bodies are the same one: their meshes differ by
    /// about the tessellation's tolerance where a curved face lies against another.
    static let touching = 0.02

    /// Moves a queried point off mesh edges, which tend to lie on round coordinates.
    private static let nudge = SIMD2(1.37e-6, 0.83e-6)

    init(meshes: [Mesh]) {
        var triangles: [Triangle] = []
        triangles.reserveCapacity(meshes.reduce(0) { $0 + $1.triangleCount })
        var low = SIMD3<Double>(repeating: .infinity), high = SIMD3<Double>(repeating: -.infinity)
        var level = Levels()
        for (body, mesh) in meshes.enumerated() {
            for t in 0..<mesh.triangleCount {
                let i = Int(mesh.indices[3 * t]), j = Int(mesh.indices[3 * t + 1]), k = Int(mesh.indices[3 * t + 2])
                guard i < mesh.positions.count, j < mesh.positions.count, k < mesh.positions.count else { continue }
                let a = SIMD3<Double>(mesh.positions[i]), b = SIMD3<Double>(mesh.positions[j]), c = SIMD3<Double>(mesh.positions[k])
                let normal = simd_cross(b - a, c - a), length = simd_length(normal)
                guard length > 1e-12 else { continue }
                let up = normal.z / length
                // A wall has no height of its own; without this one a hair off vertical would have a huge slope.
                let isWall = abs(up) < 1e-6
                triangles.append(Triangle(
                    a: a, b: b, c: c, body: Int32(body), face: t < mesh.triangleFaces.count ? mesh.triangleFaces[t] : -1,
                    up: isWall ? 0 : up, slope: isWall ? .zero : SIMD2(-normal.x / normal.z, -normal.y / normal.z),
                    level: a.z == b.z && a.z == c.z ? level.exact(mesh.positions[i].z) : nil))
                low = simd_min(low, simd_min(a, simd_min(b, c)))
                high = simd_max(high, simd_max(a, simd_max(b, c)))
            }
        }
        if triangles.isEmpty { low = .zero; high = .zero }
        self.triangles = triangles
        self.low = low
        self.high = high
        let size = max(high.x - low.x, high.y - low.y)
        let cell = max(0.5, size / 400)
        let grid = Grid(low: SIMD2(low.x, low.y), cell: cell, columns: Int((high.x - low.x) / cell) + 1,
                        rows: Int((high.y - low.y) / cell) + 1)
        self.grid = grid

        // Two passes over the same cells: count, then fill.
        var starts = [Int32](repeating: 0, count: grid.columns * grid.rows + 1)
        for t in triangles { grid.forEachCell(of: t) { starts[$0 + 1] += 1 } }
        for i in 1..<starts.count { starts[i] += starts[i - 1] }
        var next = starts
        var items = [Int32](repeating: 0, count: Int(starts[starts.count - 1]))
        for (i, t) in triangles.enumerated() {
            grid.forEachCell(of: t) { c in
                items[Int(next[c])] = Int32(i)
                next[c] += 1
            }
        }
        self.starts = starts
        self.items = items
    }

    /// Heights of level faces as they are written in an exported file: 25.3, not the 25.299999237 a
    /// `Float` holds. A slicer cuts at the middle of its layers, often exactly at such a height, and
    /// then the smallest difference moves a fin's top a whole layer (measured at 25.1 and 25.3 mm).
    private struct Levels {
        private var last: (height: Float, exact: Double) = (0, 0)

        mutating func exact(_ height: Float) -> Double {
            if height != last.height { last = (height, Double("\(height)") ?? Double(height)) }
            return last.exact
        }
    }

    /// The square cells triangles are sorted into, by their shadow on the bed.
    private struct Grid: Sendable {
        var low: SIMD2<Double>
        var cell: Double
        var columns: Int
        var rows: Int

        func column(_ x: Double) -> Int { min(max(Int((x - low.x) / cell), 0), columns - 1) }
        func row(_ y: Double) -> Int { min(max(Int((y - low.y) / cell), 0), rows - 1) }

        /// The cells a triangle's shadow touches: per row, from its leftmost to its rightmost point in it.
        func forEachCell(of t: Triangle, _ body: (Int) -> Void) {
            let y = (t.a.y, t.b.y, t.c.y)
            for j in row(min(y.0, y.1, y.2) - 1e-6)...row(max(y.0, y.1, y.2) + 1e-6) {
                let y0 = low.y + Double(j) * cell - 1e-6, y1 = y0 + cell + 2e-6
                var x0 = Double.infinity, x1 = -Double.infinity
                func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
                    guard max(a.y, b.y) >= y0, min(a.y, b.y) <= y1 else { return }
                    var from = a.x, to = b.x
                    if a.y != b.y {
                        let slope = (b.x - a.x) / (b.y - a.y)
                        from = a.x + (min(max(a.y, y0), y1) - a.y) * slope
                        to = a.x + (min(max(b.y, y0), y1) - a.y) * slope
                    }
                    x0 = min(x0, from, to)
                    x1 = max(x1, from, to)
                }
                add(t.a, t.b)
                add(t.b, t.c)
                add(t.c, t.a)
                guard x0 <= x1 else { continue }
                for i in column(x0 - 1e-6)...column(x1 + 1e-6) { body(j * columns + i) }
            }
        }
    }

    // MARK: Columns

    /// The free stretches of the column at `p`, from the bottom up. Never empty: a column that meets
    /// nothing is one stretch without a floor or ceiling.
    func freeStretches(at p: SIMD2<Double>) -> [FreeStretch] {
        var hits: [Hit] = [], stretches: [FreeStretch] = []
        findFreeStretches(at: p, &hits, &stretches)
        return stretches
    }

    /// A surface a column passes, from above into a body (`enters`) or out of it, going up.
    struct Hit { var z: Double; var enters: Bool; var triangle: Int32 }

    /// The same into arrays that are there already, for who asks thousands of times.
    func findFreeStretches(at p: SIMD2<Double>, _ hits: inout [Hit], _ stretches: inout [FreeStretch]) {
        let p = p + Self.nudge
        hits.removeAll(keepingCapacity: true)
        stretches.removeAll(keepingCapacity: true)
        guard p.x >= low.x, p.y >= low.y, p.x <= high.x, p.y <= high.y else { stretches.append(FreeStretch()); return }
        let c = grid.row(p.y) * grid.columns + grid.column(p.x)
        for i in Int(starts[c])..<Int(starts[c + 1]) {
            let t = triangles[Int(items[i])]
            guard t.up != 0, Self.contains(t, p) else { continue }
            hits.append(Hit(z: t.height(at: p), enters: t.up < 0, triangle: items[i]))
        }
        // Going in before coming out at the same height, so bodies that touch leave no slit.
        hits.sort { $0.z != $1.z ? $0.z < $1.z : $0.enters && !$1.enters }
        var floor: Surface?
        var depth = 0
        for hit in hits {
            if hit.enters {
                if depth == 0 {
                    if let floor, hit.z - floor.z < Self.touching {} else {
                        stretches.append(FreeStretch(floor: floor, ceiling: Surface(z: hit.z, triangle: hit.triangle)))
                    }
                }
                depth += 1
            } else {
                depth = max(depth - 1, 0)
                if depth == 0 { floor = Surface(z: hit.z, triangle: hit.triangle) }
            }
        }
        stretches.append(FreeStretch(floor: floor, ceiling: nil))
    }

    /// Whether nothing solid lies between `from` and `to` in the column at `p`.
    func isFree(at p: SIMD2<Double>, from: Double, to: Double) -> Bool {
        let p = p + Self.nudge
        guard p.x >= low.x, p.y >= low.y, p.x <= high.x, p.y <= high.y else { return true }
        // No surface in between, and as often out of a body as into one below it.
        let c = grid.row(p.y) * grid.columns + grid.column(p.x)
        var depth = 0
        for i in Int(starts[c])..<Int(starts[c + 1]) {
            let t = triangles[Int(items[i])]
            guard t.up != 0, t.lowest < to, Self.contains(t, p) else { continue }
            let z = t.height(at: p)
            if z > from && z < to { return false }
            if z <= from { depth += t.up < 0 ? 1 : -1 }
        }
        return depth <= 0
    }

    /// Whether `p` lies in the triangle's shadow. Both triangles at an edge judge it from the same
    /// numbers, so a point on it is in exactly one of them.
    private static func contains(_ t: Triangle, _ p: SIMD2<Double>) -> Bool {
        func isLeft(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
            let swap = a.x != b.x ? a.x > b.x : a.y > b.y
            let (o, e) = swap ? (b, a) : (a, b)
            return ((e.x - o.x) * (p.y - o.y) - (e.y - o.y) * (p.x - o.x) >= 0) != swap
        }
        let first = isLeft(t.a, t.b)
        return first == isLeft(t.b, t.c) && first == isLeft(t.c, t.a)
    }

    // MARK: Strips

    /// The triangles whose shadow comes near the strip from `from` to `to`, `halfWidth` to both
    /// sides, each once.
    func trianglesNear(from: SIMD2<Double>, to: SIMD2<Double>, halfWidth: Double) -> [Int32] {
        let length = simd_length(to - from)
        guard length > 0 else { return [] }
        let u = (to - from) / length, v = SIMD2(-u.y, u.x)
        let spread = abs(v.x) + abs(v.y)
        let reach = halfWidth * spread + grid.cell
        let lo = simd_min(from, to) - reach, hi = simd_max(from, to) + reach
        guard hi.x >= low.x, hi.y >= low.y, lo.x <= high.x, lo.y <= high.y else { return [] }
        var found: [Int32] = []
        for j in grid.row(lo.y)...grid.row(hi.y) {
            for i in grid.column(lo.x)...grid.column(hi.x) {
                let center = grid.low + (SIMD2(Double(i), Double(j)) + 0.5) * grid.cell
                guard abs(simd_dot(center - from, v)) <= grid.cell * spread / 2 + halfWidth else { continue }
                let c = j * grid.columns + i
                found.append(contentsOf: items[Int(starts[c])..<Int(starts[c + 1])])
            }
        }
        found.sort()
        var unique: [Int32] = []
        for t in found where unique.last != t { unique.append(t) }
        return unique
    }

    /// What of a triangle lies within `limit` to both sides of a line it is seen from, as (along the
    /// line, to its left, height).
    static func clipped(_ triangle: [SIMD3<Double>], to limit: Double) -> [SIMD3<Double>] {
        let low = min(triangle[0].y, triangle[1].y, triangle[2].y), high = max(triangle[0].y, triangle[1].y, triangle[2].y)
        if low >= -limit, high <= limit { return triangle }
        if low > limit || high < -limit { return [] }
        var points = triangle
        for side in [1.0, -1.0] {
            var kept: [SIMD3<Double>] = []
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count]
                let da = limit - side * a.y, db = limit - side * b.y
                if da >= 0 { kept.append(a) }
                if (da > 0 && db < 0) || (da < 0 && db > 0) { kept.append(a + (b - a) * (da / (da - db))) }
            }
            points = kept
            if points.isEmpty { return [] }
        }
        return points
    }
}
