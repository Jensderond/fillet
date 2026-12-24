import FilletKernel
import Foundation
import simd

/// The overhangs of a set of bodies: where a surface leans out too far with free space under it,
/// which of it hangs together, and what holds its edges. Knows nothing of fins, so changing how they
/// look keeps it.
struct OverhangMap: Sendable {
    /// What is just past an overhang's edge.
    enum Border: Hashable, Sendable {
        /// Something solid goes down there: the first layer starts on it.
        case wall
        /// The surface goes on down, steep enough to print: the overhang grows out of it.
        case slope
        /// The part ends there, with nothing to hold the first layer.
        case free
        /// The surface goes on up from here, so what is there needs this edge first.
        case rising

        var holds: Bool { self == .wall || self == .slope }
    }

    /// One spot on the map: a cell with an overhang above it. A cell can have several, one above another.
    struct Node: Sendable {
        var cell: Int32
        var z: Double
        var triangle: Int32
        /// Index in ``regions``.
        var region: Int32 = -1
        /// Too little room below to stand anything there.
        var isLow: Bool
        /// Nothing below it but the bed.
        var isOverBed: Bool
        /// The same overhang one cell right, up, left and down; −1 where it ends.
        var next = SIMD4<Int32>(repeating: -1)
        /// Distance to the nearest edge that holds; infinite when none does.
        var reach = Double.infinity
        /// The way to that edge.
        var toward = SIMD2<Double>.zero
    }

    /// A spot on an overhang's edge, found between two cells of the map.
    struct EdgePoint: Sendable {
        var point: SIMD2<Double>
        var z: Double
        var border: Border
        /// Away from the overhang: along one of the map's axes.
        var outward: SIMD2<Double>
    }

    /// A piece of an overhang's edge with nothing to hold it, at most ``pieceLength`` long, exactly
    /// where the mesh has it.
    struct OpenEdge: Sendable {
        var a, b: SIMD2<Double>
        var z: Double
        /// Away from the overhang, level.
        var outward: SIMD2<Double>
        /// The surface goes on up past it, instead of ending.
        var isRising: Bool
        var length: Double { simd_length(b - a) }
    }

    /// The share of one body in an overhang.
    struct Part: Sendable {
        var body: Int
        var faces: Set<Int> = []
        var area = 0.0
        /// Area × position, to divide by the area.
        var moment = SIMD3<Double>.zero
        var lowest = Double.infinity
    }

    struct Region: Sendable {
        var nodes: [Int32] = []
        var parts: [Part] = []
        var area = 0.0
        /// Mean slope of the surface, rise over run: 0 is flat.
        var tilt = 0.0
        /// Which way it slopes: the sum of the slope's products xx, xy and yy over the area.
        var slopes = SIMD3<Double>.zero
        var edges: [EdgePoint] = []
        var open: [OpenEdge] = []
        /// Corners of the flat outline that nothing holds: where Bambu Studio measures from.
        var corners: [SIMD3<Double>] = []
        /// Lowest points, where the first layer would start in the air.
        var islands: [SIMD3<Double>] = []
        /// The farthest any of it is from an edge that holds.
        var reach = 0.0
        /// The same for the part of it so flat that each layer reaches past the one below by a line.
        var flatReach = 0.0
        var isLow = true
        var lowest: Double { parts.reduce(.infinity) { min($0, $1.lowest) } }
        /// About its highest point: that of the nodes.
        var highest = -Double.infinity
    }

    /// A lowest point or level line of a body, hanging in the air.
    private struct Island: Sendable {
        var points: [SIMD3<Double>]
        var middle: SIMD3<Double>
    }

    let columns: SolidColumns
    /// Height of the bed: the lowest point of everything that is printed.
    let bed: Double
    private(set) var nodes: [Node] = []
    private(set) var regions: [Region] = []
    /// Side of a cell.
    let cell: Double

    /// The part's outline near the bed, where feet are in its way: edges in no order, seen from above.
    let bedEdges: [(a: SIMD2<Double>, b: SIMD2<Double>)]
    private var origin = SIMD2<Double>.zero
    private var width = 1
    private var height = 1
    /// Nodes per cell: `starts[i]..<starts[i + 1]`.
    private var starts: [Int32] = [0, 0]
    /// Per triangle: leans out too far, on a body and face asked for.
    private let hangs: [Bool]
    private let islands: [Island]
    /// Cells with their middle in the shadow of each triangle that hangs, seen or not.
    private var shadows: [Int32: Int] = [:]
    /// The steepest an overhanging surface can be, rise over run.
    private let steepest: Double

    /// Less room below an overhang than this and nothing is stood there.
    static let minimumRoom = 1.0
    /// Height above the bed that has to be free for a foot.
    static let footRoom = 0.7
    static let pieceLength = 1.0
    /// How far around an island its surface counts as an overhang, however steep.
    static let islandRadius = 1.0
    /// Flatter than this (rise over run, 3°) counts as level.
    static let level = 0.0524
    /// Steeper than this (rise over run) a layer reaches past the one below by less than a line's
    /// width (0.2 mm up, 0.42 mm out), so the layers carry each other.
    static let carriesItself = 0.476

    /// - Parameters:
    ///   - targets: per body, whether its overhangs count.
    ///   - faces: per body, the faces to look at; nil for all of them.
    ///   - angle: degrees from vertical a surface may lean out before it counts.
    init(columns: SolidColumns, targets: [Bool], faces: [Set<Int>]?, angle: Double) {
        self.columns = columns
        bed = columns.low.z
        let limit = sin(angle * .pi / 180) + 1e-9
        steepest = 1 / tan(angle * .pi / 180)
        func counts(_ t: SolidColumns.Triangle) -> Bool {
            targets[Int(t.body)] && (faces.map { $0[Int(t.body)].contains(Int(t.face)) } ?? true)
        }
        let bed = bed
        let hangs = columns.triangles.map { -$0.up > limit && $0.highest > bed + 0.05 && counts($0) }
        self.hangs = hangs
        islands = Self.islands(in: columns, bed: bed, isTarget: { targets[Int($0.body)] }, counts: faces == nil ? nil : counts)
        bedEdges = Self.bedEdges(of: columns)

        var low = SIMD2<Double>(repeating: .infinity), high = SIMD2<Double>(repeating: -.infinity)
        func include(_ p: SIMD3<Double>, _ margin: Double) {
            low = simd_min(low, SIMD2(p.x, p.y) - margin)
            high = simd_max(high, SIMD2(p.x, p.y) + margin)
        }
        for (i, t) in columns.triangles.enumerated() where hangs[i] { include(t.a, 0); include(t.b, 0); include(t.c, 0) }
        for island in islands { for p in island.points { include(p, Self.islandRadius) } }
        guard low.x <= high.x else { cell = 0.5; return }
        let size = high - low
        // Fine enough for the smallest overhang that matters, coarse enough for a big part.
        cell = max(max(size.x, size.y) < 40 ? 0.25 : 0.5, (size.x * size.y / 250_000).squareRoot())
        // Off the round coordinates edges tend to lie on, and off the diagonals between them.
        origin = low - cell * SIMD2(0.3713, 0.4127)
        width = Int((high.x - origin.x) / cell) + 1
        height = Int((high.y - origin.y) / cell) + 1

        findNodes()
        connect()
        findEdges()
        findOpenEdges()
        measureReach()
        for island in islands {
            for p in island.points.count == 1 ? island.points : [island.middle] {
                if let r = region(at: SIMD2(p.x, p.y), z: p.z) { regions[r].islands.append(p) }
            }
        }
    }

    // MARK: Asking

    private func center(_ cell: Int32) -> SIMD2<Double> {
        origin + (SIMD2(Double(Int(cell) % width), Double(Int(cell) / width)) + 0.5) * self.cell
    }

    func point(_ node: Node) -> SIMD2<Double> { center(node.cell) }

    /// The overhang whose surface is at height `z` above `p`, from the nearest cell that has it.
    func region(at p: SIMD2<Double>, z: Double) -> Int? { node(at: p, z: z).map { Int(nodes[$0].region) } }

    /// The nearest node of the surface at height `z` above `p`.
    func node(at p: SIMD2<Double>, z: Double) -> Int? {
        let i = Int(((p.x - origin.x) / cell).rounded(.down)), j = Int(((p.y - origin.y) / cell).rounded(.down))
        guard i >= -1, j >= -1, i <= width, j <= height else { return nil }
        var best: Int?
        var nearest = Double.infinity
        for jj in max(j - 1, 0)...max(min(j + 1, height - 1), max(j - 1, 0)) where jj < height {
            for ii in max(i - 1, 0)...max(min(i + 1, width - 1), max(i - 1, 0)) where ii < width {
                let c = jj * width + ii
                for n in Int(starts[c])..<Int(starts[c + 1]) {
                    let d = simd_length(center(Int32(c)) - p), dz = abs(nodes[n].z - z)
                    guard dz <= 0.1 + d * max(steepest, columns.triangles[Int(nodes[n].triangle)].slopeSize) * 1.5 else { continue }
                    if d + dz < nearest { nearest = d + dz; best = n }
                }
            }
        }
        return best
    }

    /// The stretches of a line that pass under a region, within `halfWidth`, to the cell; ones less
    /// than `apart` from each other count as one.
    func stretches(under region: Int, along line: FinLine, halfWidth: Double, apart: Double) -> [ClosedRange<Double>] {
        // Where the line crosses the map.
        let corners = [SIMD2(0.0, 0), SIMD2(Double(width), 0), SIMD2(0, Double(height)), SIMD2(Double(width), Double(height))]
            .map { simd_dot(origin + $0 * cell, line.along) }
        var found: [ClosedRange<Double>] = []
        let step = cell * 0.7
        for k in 0...Int((corners.max()! - corners.min()!) / step) + 1 {
            let s = corners.min()! + Double(k) * step
            let isUnder = [-halfWidth, 0, halfWidth].contains { t in
                let p = (line.point(s) + line.across * t - origin) / cell
                guard p.x >= 0, p.y >= 0, p.x < Double(width), p.y < Double(height) else { return false }
                let c = Int(p.y) * width + Int(p.x)
                return nodes[Int(starts[c])..<Int(starts[c + 1])].contains { Int($0.region) == region }
            }
            guard isUnder else { continue }
            if let last = found.last, s - last.upperBound < apart {
                found[found.count - 1] = last.lowerBound...s
            } else {
                found.append(s...s)
            }
        }
        // The edge may be anywhere in the next cell.
        return found.map { $0.lowerBound - 2 * cell...$0.upperBound + 2 * cell }
    }

    /// Whether the surface `ceiling` above `p` is (part of) an overhang with room under it.
    func isOverhang(_ ceiling: SolidColumns.Surface, at p: SIMD2<Double>) -> Bool {
        hangs[Int(ceiling.triangle)] || island(near: SIMD3(p.x, p.y, ceiling.z), under: ceiling) != nil
    }

    /// The height to stay under where a surface only counts because an island is near, so a fin
    /// doesn't climb the sides of a horn. Nil on a real overhang.
    func cap(_ ceiling: SolidColumns.Surface, at p: SIMD2<Double>) -> Double? {
        hangs[Int(ceiling.triangle)] ? nil : island(near: SIMD3(p.x, p.y, ceiling.z), under: ceiling)?.middle.z
    }

    private func island(near p: SIMD3<Double>, under ceiling: SolidColumns.Surface) -> Island? {
        guard !islands.isEmpty else { return nil }
        let reach = columns.triangles[Int(ceiling.triangle)].slopeSize * Self.islandRadius * 1.5 + 0.1
        return islands.first { island in
            guard p.z >= island.middle.z - 0.01, p.z - island.middle.z <= reach else { return false }
            let q = SIMD2(p.x, p.y)
            if island.points.count == 1 { return simd_length(q - SIMD2(p: island.middle)) <= Self.islandRadius }
            return zip(island.points, island.points.dropFirst()).contains {
                distance(q, SIMD2(p: $0), SIMD2(p: $1)) <= Self.islandRadius
            }
        }
    }

    /// The overhanging surface near height `z` above `p`, and whether there is room under it.
    private func overhang(at p: SIMD2<Double>, near z: Double, within: Double) -> (surface: SolidColumns.Surface, isLow: Bool)? {
        for s in columns.freeStretches(at: p) {
            guard let c = s.ceiling, abs(c.z - z) <= within, isOverhang(c, at: p) else { continue }
            return (c, s.height(above: bed) < Self.minimumRoom)
        }
        return nil
    }

    /// Whether an overhang at height `z` is held at `p`, or simply goes on there: its first layer
    /// doesn't end in the air.
    func isHeld(at p: SIMD2<Double>, z: Double, outward: SIMD2<Double>) -> Bool {
        overhang(at: p, near: z, within: 0.1 + 0.1 * steepest) != nil || border(at: p, z: z, outward: outward).holds
    }

    /// What is at `p`, just past the edge of an overhang at height `z`, going `outward`.
    private func border(at p: SIMD2<Double>, z: Double, outward: SIMD2<Double>) -> Border {
        // A little under the edge, so a wall that starts at it is seen, and one further down isn't missed.
        let probe = z - 0.15
        guard let s = columns.freeStretches(at: p).first(where: {
            ($0.floor?.z ?? -.infinity) < probe && ($0.ceiling?.z ?? .infinity) > probe
        }) else { return .wall }
        guard let c = s.ceiling, c.z < z + 0.3 else { return .free }
        if s.height(above: bed) < Self.minimumRoom { return .wall }
        let rise = simd_dot(columns.triangles[Int(c.triangle)].slope, outward)
        return rise < -0.1 ? .slope : rise > 0.1 ? .rising : .free
    }

    // MARK: Finding

    /// Looks up from every cell that has an overhanging triangle above it.
    private mutating func findNodes() {
        var marked = [Bool](repeating: false, count: width * height)
        func columnRange(_ x0: Double, _ x1: Double) -> ClosedRange<Int>? {
            let i0 = max(Int(((x0 - origin.x) / cell - 0.5).rounded(.up)), 0), i1 = min(Int(((x1 - origin.x) / cell - 0.5).rounded(.down)), width - 1)
            return i0 <= i1 ? i0...i1 : nil
        }
        for (k, t) in columns.triangles.enumerated() where hangs[k] {
            // The cells whose middle lies in the triangle's shadow, row by row.
            let y0 = min(t.a.y, t.b.y, t.c.y), y1 = max(t.a.y, t.b.y, t.c.y)
            let j0 = max(Int(((y0 - origin.y) / cell - 0.5).rounded(.up)), 0), j1 = min(Int(((y1 - origin.y) / cell - 0.5).rounded(.down)), height - 1)
            guard j0 <= j1 else { continue }
            for j in j0...j1 {
                let y = origin.y + (Double(j) + 0.5) * cell
                var x0 = Double.infinity, x1 = -Double.infinity
                for (a, b) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] where min(a.y, b.y) <= y && max(a.y, b.y) >= y {
                    if a.y == b.y { x0 = min(x0, a.x, b.x); x1 = max(x1, a.x, b.x); continue }
                    let x = a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y)
                    x0 = min(x0, x); x1 = max(x1, x)
                }
                guard x0 <= x1, let r = columnRange(x0, x1) else { continue }
                shadows[Int32(k), default: 0] += r.count
                for i in r { marked[j * width + i] = true }
            }
        }
        for island in islands {
            for p in island.points {
                let n = Int(Self.islandRadius / cell) + 1
                let i = Int((p.x - origin.x) / cell), j = Int((p.y - origin.y) / cell)
                for jj in max(j - n, 0)...min(j + n, height - 1) {
                    for ii in max(i - n, 0)...min(i + n, width - 1) { marked[jj * width + ii] = true }
                }
            }
        }
        starts = [Int32](repeating: 0, count: width * height + 1)
        for c in marked.indices {
            if marked[c] {
                let p = center(Int32(c))
                for s in columns.freeStretches(at: p) {
                    guard let ceiling = s.ceiling, isOverhang(ceiling, at: p) else { continue }
                    let room = s.height(above: bed)
                    // Under the bed, or resting on what is below it.
                    guard room > SolidColumns.touching else { continue }
                    nodes.append(Node(cell: Int32(c), z: ceiling.z, triangle: ceiling.triangle, isLow: room < Self.minimumRoom,
                                      isOverBed: s.floor == nil))
                }
            }
            starts[c + 1] = Int32(nodes.count)
        }
    }

    /// Joins nodes of neighbouring cells whose surfaces meet, and gathers each connected overhang.
    private mutating func connect() {
        var root = Array(nodes.indices)
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i { root[i] = root[root[i]]; i = root[i] }
            return i
        }
        for i in nodes.indices {
            let c = Int(nodes[i].cell)
            for (k, step) in [(0, 1), (1, width)] {
                guard k == 1 ? c / width + 1 < height : c % width + 1 < width else { continue }
                var best: Int?
                var nearest = Double.infinity
                for j in Int(starts[c + step])..<Int(starts[c + step + 1]) where nodes[j].isLow == nodes[i].isLow {
                    let slope = max(steepest, columns.triangles[Int(nodes[i].triangle)].slopeSize, columns.triangles[Int(nodes[j].triangle)].slopeSize)
                    let dz = abs(nodes[j].z - nodes[i].z)
                    if dz <= cell * slope * 1.2 + 0.05, dz < nearest { nearest = dz; best = j }
                }
                guard let j = best, nodes[j].next[k + 2] < 0 else { continue }
                nodes[i].next[k] = Int32(j)
                nodes[j].next[k + 2] = Int32(i)
                root[find(i)] = find(j)
            }
        }
        // Cells per triangle, to give each its share of the triangle's exact area.
        var cells: [Int32: Int] = [:]
        for n in nodes { cells[n.triangle, default: 0] += 1 }
        var index: [Int: Int] = [:]
        for i in nodes.indices {
            let r = index[find(i)] ?? regions.count
            if r == regions.count { index[find(i)] = r; regions.append(Region()) }
            nodes[i].region = Int32(r)
            let t = columns.triangles[Int(nodes[i].triangle)], p = center(nodes[i].cell)
            // The exact share of a triangle; one that is hardly a few cells counts by the cell.
            let shadow = shadows[nodes[i].triangle] ?? 0, isWhole = shadow > 0 && cells[nodes[i].triangle] == shadow
            let area = shadow >= 4 ? t.area / Double(shadow) : cell * cell / max(-t.up, 0.2)
            regions[r].nodes.append(Int32(i))
            regions[r].highest = max(regions[r].highest, nodes[i].z)
            regions[r].isLow = regions[r].isLow && nodes[i].isLow
            regions[r].area += area
            // The side of a horn counts as an overhang near its tip: no steeper than the rest, or it alone
            // would say which way the overhang slopes.
            let size = t.slopeSize, slope = t.slope * min(1, steepest / max(size, 1e-9))
            regions[r].tilt += area * min(size, steepest)
            regions[r].slopes += area * SIMD3(slope.x * slope.x, slope.x * slope.y, slope.y * slope.y)
            let k = regions[r].parts.firstIndex { $0.body == Int(t.body) } ?? regions[r].parts.count
            if k == regions[r].parts.count { regions[r].parts.append(Part(body: Int(t.body))) }
            regions[r].parts[k].faces.insert(Int(t.face))
            regions[r].parts[k].area += area
            regions[r].parts[k].moment += area * (isWhole ? (t.a + t.b + t.c) / 3 : SIMD3(p.x, p.y, nodes[i].z))
            regions[r].parts[k].lowest = min(regions[r].parts[k].lowest, isWhole ? t.lowest : nodes[i].z)
        }
        for r in regions.indices { regions[r].tilt /= max(regions[r].area, 1e-9) }
    }

    /// Between each node and the empty cell beside it: where the overhang ends, and what is there.
    private mutating func findEdges() {
        let steps = [SIMD2(1.0, 0), SIMD2(0, 1.0), SIMD2(-1.0, 0), SIMD2(0, -1.0)]
        for i in nodes.indices {
            for k in 0..<4 where nodes[i].next[k] < 0 {
                let from = center(nodes[i].cell), outward = steps[k]
                var inside = 0.0, outside = cell, z = nodes[i].z
                let isLow = nodes[i].isLow
                for _ in 0..<6 {
                    let middle = (inside + outside) / 2
                    if let s = overhang(at: from + outward * middle, near: z, within: 0.1 + cell * steepest), s.isLow == isLow {
                        inside = middle
                        z = s.surface.z
                    } else {
                        outside = middle
                    }
                }
                let border = border(at: from + outward * (outside + 0.02), z: z, outward: outward)
                regions[Int(nodes[i].region)].edges.append(EdgePoint(point: from + outward * inside, z: z, border: border, outward: outward))
            }
        }
    }

    /// The mesh's own edges where an overhang ends in the air, cut in pieces so each is one thing.
    private mutating func findOpenEdges() {
        struct Edge: Hashable { var body: Int32; var a, b: SIMD3<Double> }
        func key(_ t: SolidColumns.Triangle, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Edge {
            let swap = (a.x, a.y, a.z) > (b.x, b.y, b.z)
            return Edge(body: t.body, a: swap ? b : a, b: swap ? a : b)
        }
        var inside: Set<Edge> = []
        var once: Set<Edge> = []
        for (i, t) in columns.triangles.enumerated() where hangs[i] {
            for (a, b) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] {
                let k = key(t, a, b)
                if !once.insert(k).inserted { inside.insert(k) }
            }
        }
        for (i, t) in columns.triangles.enumerated() where hangs[i] {
            for (a, b) in [(t.a, t.b), (t.b, t.c), (t.c, t.a)] where !inside.contains(key(t, a, b)) {
                let from = SIMD2(p: a), to = SIMD2(p: b), length = simd_length(to - from)
                guard length > 1e-6 else { continue }
                let along = (to - from) / length
                // The triangle is counter-clockwise from below, so seen from above it lies to the right.
                let outward = SIMD2(-along.y, along.x)
                let count = max(1, Int((length / Self.pieceLength).rounded(.up)))
                for n in 0..<count {
                    let p = from + (to - from) * (Double(n) / Double(count)), q = from + (to - from) * (Double(n + 1) / Double(count))
                    let middle = (p + q) / 2, z = t.height(at: middle)
                    guard let s = overhang(at: middle - outward * 0.03, near: z, within: 0.05 + 0.03 * steepest), !s.isLow,
                          let r = region(at: middle - outward * 0.03, z: s.surface.z)
                    else { continue }
                    let border = border(at: middle + outward * 0.03, z: z, outward: outward)
                    guard !border.holds else { continue }
                    regions[r].open.append(OpenEdge(a: p, b: q, z: z, outward: outward, isRising: border == .rising))
                    guard t.slopeSize < Self.level else { continue }
                    if n == 0 { regions[r].corners.append(a) }
                    if n == count - 1 { regions[r].corners.append(b) }
                }
            }
        }
        for r in regions.indices {
            var seen: Set<SIMD3<Double>> = []
            regions[r].corners = regions[r].corners.filter { seen.insert($0).inserted }
        }
    }

    /// How far every node is from the nearest edge that holds, spreading from those edges inward.
    private mutating func measureReach() {
        for r in regions.indices {
            var source: [Int32: SIMD2<Double>] = [:]
            var rings: [[Int32]] = [[]]
            func add(_ i: Int32, _ d: Double) {
                let ring = Int(d / cell * 2)
                while rings.count <= ring { rings.append([]) }
                rings[ring].append(i)
            }
            for e in regions[r].edges where e.border.holds {
                guard let i = node(at: e.point, z: e.z), Int(nodes[i].region) == r else { continue }
                let d = simd_length(center(nodes[i].cell) - e.point)
                if d < nodes[i].reach { nodes[i].reach = d; source[Int32(i)] = e.point; add(Int32(i), d) }
            }
            var ring = 0
            while ring < rings.count {
                var k = 0
                while k < rings[ring].count {
                    let i = Int(rings[ring][k])
                    k += 1
                    guard let p = source[Int32(i)], Int(nodes[i].reach / cell * 2) == ring else { continue }
                    for n in 0..<4 where nodes[i].next[n] >= 0 {
                        let j = Int(nodes[i].next[n]), d = simd_length(center(nodes[j].cell) - p)
                        if d < nodes[j].reach - 1e-9 { nodes[j].reach = d; source[Int32(j)] = p; add(Int32(j), max(d, nodes[i].reach)) }
                    }
                }
                ring += 1
            }
            for (i, p) in source { nodes[Int(i)].toward = p - center(nodes[Int(i)].cell) }
            for i in regions[r].nodes {
                let node = nodes[Int(i)]
                regions[r].reach = max(regions[r].reach, node.reach)
                if columns.triangles[Int(node.triangle)].slopeSize < Self.carriesItself { regions[r].flatReach = max(regions[r].flatReach, node.reach) }
            }
        }
    }

    /// The sides of everything that is lower than `footRoom` above the bed.
    private static func bedEdges(of columns: SolidColumns) -> [(a: SIMD2<Double>, b: SIMD2<Double>)] {
        let bed = columns.low.z, high = bed + footRoom
        var edges: [(a: SIMD2<Double>, b: SIMD2<Double>)] = []
        for t in columns.triangles where t.lowest < high && t.highest > bed + 0.01 {
            let corners = [t.a, t.b, t.c]
            var cut: [SIMD2<Double>] = []
            for i in 0..<3 {
                let a = corners[i], b = corners[(i + 1) % 3]
                if a.z <= high { cut.append(SIMD2(p: a)) }
                if (a.z < high && b.z > high) || (a.z > high && b.z < high) { cut.append(SIMD2(p: a + (b - a) * ((high - a.z) / (b.z - a.z)))) }
            }
            for i in cut.indices { edges.append((cut[i], cut[(i + 1) % cut.count])) }
        }
        return edges
    }

    /// The points and level lines of the bodies that are lower than everything around them on the
    /// surface, with nothing right below. A flat face that hangs free is an overhang already.
    ///
    /// All of a body's surface is looked at, also around picked faces: where a picked face meets one that
    /// isn't, its edge is no lowest point. `counts` then says which ones are picked.
    private static func islands(in columns: SolidColumns, bed: Double, isTarget: (SolidColumns.Triangle) -> Bool,
                                counts: ((SolidColumns.Triangle) -> Bool)?) -> [Island] {
        struct Corner: Hashable { var body: Int32; var p: SIMD3<Double> }
        var index: [Corner: Int] = [:]
        var points: [SIMD3<Double>] = []
        var root: [Int] = []
        func corner(_ body: Int32, _ p: SIMD3<Double>) -> Int {
            let k = Corner(body: body, p: p)
            if let i = index[k] { return i }
            index[k] = points.count
            root.append(points.count)
            points.append(p)
            return points.count - 1
        }
        func find(_ i: Int) -> Int {
            var i = i
            while root[i] != i { root[i] = root[root[i]]; i = root[i] }
            return i
        }
        let wanted = columns.triangles.filter { isTarget($0) && $0.lowest > bed + minimumRoom }
        var triangles: [SIMD3<Int>] = []
        triangles.reserveCapacity(wanted.count)
        for t in wanted { triangles.append(SIMD3(corner(t.body, t.a), corner(t.body, t.b), corner(t.body, t.c))) }
        let same = 1e-3
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] where abs(points[a].z - points[b].z) < same { root[find(a)] = find(b) }
        }
        var hasLower = [Bool](repeating: false, count: points.count)
        for t in triangles {
            let low = min(points[t.x].z, points[t.y].z, points[t.z].z)
            for i in [t.x, t.y, t.z] where points[i].z > low + same { hasLower[find(i)] = true }
        }
        // A triangle left out above goes below `minimumRoom`, so its corners do have something lower.
        for t in columns.triangles where isTarget(t) && t.lowest <= bed + minimumRoom {
            for p in [t.a, t.b, t.c] { if let i = index[Corner(body: t.body, p: p)] { hasLower[find(i)] = true } }
        }
        var groups: [Int: [Int]] = [:]
        for i in points.indices where !hasLower[find(i)] { groups[find(i), default: []].append(i) }
        if let counts {
            var picked: Set<Int> = []
            for (t, triangle) in zip(triangles, wanted) where counts(triangle) { picked.formUnion([find(t.x), find(t.y), find(t.z)]) }
            groups = groups.filter { picked.contains($0.key) }
        }

        var found: [(island: Island, corner: Int)] = []
        for corners in groups.values {
            let group = corners.map { points[$0] }
            let middle = group.reduce(.zero, +) / Double(group.count)
            var line = [middle]
            if group.count > 1 {
                // A level ridge: from end to end. A wide flat one is an overhang of its own.
                let far = group.max { simd_distance($0, group[0]) < simd_distance($1, group[0]) }!
                let other = group.max { simd_distance($0, far) < simd_distance($1, far) }!
                let length = simd_distance(far, other)
                let isLine = group.allSatisfy { distance(SIMD2(p: $0), SIMD2(p: far), SIMD2(p: other)) < 0.2 }
                guard isLine || length < 2 else { continue }
                if length > 1 {
                    let n = Int((length / islandRadius).rounded(.up))
                    line = (0...n).map { far + (other - far) * (Double($0) / Double(n)) }
                }
            }
            let at = SIMD2(p: middle)
            let hangsFree = [SIMD2(0, 0), SIMD2(0.05, 0), SIMD2(-0.05, 0), SIMD2(0, 0.05), SIMD2(0, -0.05)].contains { offset in
                columns.freeStretches(at: at + offset).contains { s in
                    guard let c = s.ceiling, abs(c.z - middle.z) < 0.02 + 0.05 * columns.triangles[Int(c.triangle)].slopeSize else { return false }
                    return s.height(above: bed) >= minimumRoom
                }
            }
            if hangsFree { found.append((Island(points: line, middle: middle), corners[0])) }
        }
        // The facets of a curved surface make a few lowest corners where the surface has one: points
        // with hardly a rise between them are the same. A real rise is in the next layer up.
        found.sort { ($0.island.middle.z, $0.island.middle.x, $0.island.middle.y) < ($1.island.middle.z, $1.island.middle.x, $1.island.middle.y) }
        guard found.count > 1 else { return found.map(\.island) }
        var next = [Int32](repeating: 0, count: points.count + 1)
        for t in triangles { for i in [t.x, t.y, t.z] { next[i + 1] += 2 } }
        for i in 1..<next.count { next[i] += next[i - 1] }
        var fill = next, neighbours = [Int32](repeating: 0, count: triangles.count * 6)
        for t in triangles {
            for (i, a, b) in [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)] {
                neighbours[Int(fill[i])] = Int32(a)
                neighbours[Int(fill[i]) + 1] = Int32(b)
                fill[i] += 2
            }
        }
        var claimed: Set<Int> = []
        var kept: [Island] = []
        for (island, corner) in found where !claimed.contains(corner) {
            kept.append(island)
            var stack = [corner]
            claimed.insert(corner)
            while let i = stack.popLast() {
                for j in neighbours[Int(next[i])..<Int(next[i + 1])] where points[Int(j)].z < island.middle.z + 0.03 && claimed.insert(Int(j)).inserted {
                    stack.append(Int(j))
                }
            }
        }
        return kept
    }
}

extension SolidColumns.Triangle {
    /// Rise over run of its surface; a wall counts as very steep.
    var slopeSize: Double { up == 0 ? 1e3 : simd_length(slope) }
}

extension SIMD2<Double> {
    /// A point seen from above.
    init(p: SIMD3<Double>) { self.init(p.x, p.y) }
}

/// Distance from `p` to the segment `a`–`b`.
func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let d = b - a, l = simd_length_squared(d)
    let t = l > 0 ? min(max(simd_dot(p - a, d) / l, 0), 1) : 0
    return simd_length(p - a - d * t)
}
