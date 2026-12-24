import FilletKernel
import Foundation
import simd

/// Turns a ``SupportPlan`` into solids: one per piece that comes off, with its display mesh.
///
/// The kernel's part takes longer than the planning, so it is only done for pieces it hasn't made
/// before. Fins in a row are the same but for their place, and stay so when their spacing changes.
struct SupportBuilder {
    /// A piece where it belongs.
    struct Solid: Sendable {
        var shape: Shape
        var mesh: Mesh
        var volume: Double
    }

    /// A piece as it is built: at the origin, along the X axis, whatever its place in the design.
    private struct Block: Sendable {
        var shape: Shape
        var mesh: Mesh
        var volume: Double
        var lastUse: Int
    }

    private var made: [PieceShape: Block] = [:]
    private var uses = 0

    /// How many times something else is built before a piece is forgotten: enough to try some values and go
    /// back.
    private static let kept = 12

    /// A solid per piece of fins, in the plan's order.
    mutating func build(_ plan: SupportPlan) throws -> [Solid] { try build(plan.pieces.map { PieceShape.of($0, in: plan) }) }

    /// The solids of a frame of braces: one, or one per side when nothing ties those together.
    mutating func build(_ frame: BraceFrame) throws -> [Solid] {
        let solids = try build(frame.pieces.map { PieceShape.of($0) })
        guard solids.allSatisfy({ $0.shape.solidCount == 1 && $0.shape.isValid }) else { throw KernelError("The braces run into each other") }
        return solids
    }

    private mutating func build(_ pieces: [(PieceShape, Placement)]) throws -> [Solid] {
        uses += 1
        var new: Set<PieceShape> = []
        let missing = pieces.map(\.0).filter { made[$0] == nil && new.insert($0).inserted }
        // Concurrently: every piece has its own shapes.
        var results = [Result<Block, Error>?](repeating: nil, count: missing.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let out = Slots(buffer), use = uses
            DispatchQueue.concurrentPerform(iterations: missing.count) { i in
                out.buffer[i] = Result {
                    let shape = try missing[i].solid()
                    // All its faces are flat, so any tolerance gives the same mesh.
                    return Block(shape: shape, mesh: try shape.tessellate(parallel: false), volume: shape.volume, lastUse: use)
                }
            }
        }
        for (shape, result) in zip(missing, results) { made[shape] = try result!.get() }
        for (shape, _) in pieces { made[shape]?.lastUse = uses }
        made = made.filter { $0.value.lastUse > uses - Self.kept }
        return try pieces.map { shape, place in
            guard let block = made[shape] else { throw KernelError("A fin got lost") }
            return Solid(shape: try block.shape.placed(place.transform), mesh: block.mesh.placed(place), volume: block.volume)
        }
    }

    /// Lets `concurrentPerform` write each piece to a place of its own.
    private struct Slots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<Result<Block, Error>?>
        init(_ buffer: UnsafeMutableBufferPointer<Result<Block, Error>?>) { self.buffer = buffer }
    }

    /// One fin with its ribs and feet, as drawn or without anything that touches the part.
    static func solid(_ fin: SupportPlan.Fin, withTeeth: Bool = true) throws -> Shape {
        try PieceShape(fin, withTeeth: withTeeth).solid()
    }

    /// The same for a frame of braces, where it stands.
    static func solid(_ frame: BraceFrame, withTeeth: Bool = true) throws -> Shape {
        let (shape, place) = PieceShape.of(frame, withTeeth: withTeeth)
        return try shape.solid().placed(place.transform)
    }
}

/// Where a piece stands: turned about the vertical and moved over the bed.
struct Placement: Hashable, Sendable {
    var origin = SIMD2<Double>.zero
    /// Unit direction its X axis ends up in.
    var along = SIMD2<Double>(1, 0)

    var transform: Transform {
        Transform(matrix: [along.x, -along.y, 0, origin.x, along.y, along.x, 0, origin.y, 0, 0, 1, 0])
    }
}

/// What a piece looks like apart from its place: its walls and feet. Two alike are equal, though the
/// arithmetic of their places left them a hair apart.
private struct PieceShape: Hashable, Sendable {
    /// An upright wall, or a foot: a flat outline and its sweep.
    private struct Prism: Sendable {
        var corners: [SIMD3<Double>]
        var sweep: SIMD3<Double>
    }

    /// What is joined first: per fin its walls and feet, and all ties that go into the fins; per side of a
    /// frame its plates and rails.
    private var clusters: [[Prism]] = []
    /// What is in a cluster only touches.
    private var isTouching = false
    /// Ties and necks that only touch them.
    private var bridges: [Prism] = []
    /// The same to a millionth of a millimetre. Only for comparing: built like this, walls that meet
    /// would lie askew by as much, and that is enough to fail joining them.
    private var key: [SIMD3<Int64>] = []

    static func == (a: PieceShape, b: PieceShape) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    /// A piece of a plan seen from its first fin, and where that is.
    static func of(_ piece: SupportPlan.Piece, in plan: SupportPlan) -> (PieceShape, Placement) {
        let first = plan.fins[piece.fins[0]]
        let place = Placement(origin: first.line.point(first.from), along: first.line.along)
        var shape = PieceShape()
        // Rays of a star cross, and so do ties that go into fins: those are one cluster.
        let isApart = !piece.ties.isEmpty && piece.ties.allSatisfy(\.isTouching) && Set(piece.fins.map { plan.fins[$0].line.along }).count == 1
        for i in piece.fins {
            if isApart || shape.clusters.isEmpty { shape.clusters.append([]) }
            shape.add(plan.fins[i], withTeeth: true, from: place)
        }
        for tie in piece.ties {
            let prism = shape.wall(tie.line, tie.outline, thickness: first.thickness, from: place)
            if isApart { shape.bridges.append(prism) } else { shape.clusters[0].append(prism) }
        }
        return (shape, place)
    }

    /// The same for a frame of braces, seen from its first brace.
    static func of(_ frame: BraceFrame, withTeeth: Bool = true) -> (PieceShape, Placement) {
        let first = frame.braces[0].line, place = Placement(origin: first.point(frame.braces[0].from), along: first.along)
        var shape = PieceShape()
        func rail(_ rail: BraceFrame.Rail) -> Prism {
            let low = frame.bed, high = low + rail.height
            return shape.wall(rail.line, [SIMD2(rail.from, low), SIMD2(rail.to, low), SIMD2(rail.to, high), SIMD2(rail.from, high)],
                              thickness: rail.width, from: place)
        }
        // Everything of it only touches: plates and rails, and the necks between its sides.
        for side in frame.sides {
            shape.clusters.append(side.braces.flatMap { brace in
                [shape.wall(brace.line, withTeeth ? brace.outline : brace.body, thickness: BraceForm.thickness, from: place)]
                    + (withTeeth ? brace.narrowTeeth : []).map { shape.wall(brace.line, $0, thickness: BraceForm.slimToothWidth, from: place) }
            } + side.rails.map(rail))
        }
        shape.bridges = frame.necks.map(rail)
        shape.isTouching = true
        return (shape, place)
    }

    private init() {}

    init(_ fin: SupportPlan.Fin, withTeeth: Bool) {
        clusters = [[]]
        add(fin, withTeeth: withTeeth, from: Placement())
    }

    /// Adds a fin to the last cluster.
    private mutating func add(_ fin: SupportPlan.Fin, withTeeth: Bool, from place: Placement) {
        var all = [wall(fin.line, withTeeth ? fin.outline : fin.body, thickness: fin.thickness, from: place)]
        for rib in fin.ribs { all.append(wall(rib.line, withTeeth ? rib.outline : rib.body, thickness: fin.thickness, from: place)) }
        for foot in fin.feet where withTeeth || !foot.isToe {
            let start = fin.line.point(foot.from), end = fin.line.point(foot.to)
            all.append(prism(foot.outline.map { Self.local(start + fin.line.across * $0.x, $0.y, place) }, sweep: Self.local(end, 0, place) - Self.local(start, 0, place)))
        }
        clusters[clusters.count - 1] += all
    }

    /// An upright wall along a line, `outline` seen from its side.
    private mutating func wall(_ line: FinLine, _ outline: [SIMD2<Double>], thickness: Double, from place: Placement) -> Prism {
        let half = line.across * (thickness / 2)
        let a = Self.local(line.point(0) - half, 0, place), b = Self.local(line.point(0) + half, 0, place)
        return prism(outline.map { Self.local(line.point($0.x) - half, $0.y, place) }, sweep: b - a)
    }

    private mutating func prism(_ corners: [SIMD3<Double>], sweep: SIMD3<Double>) -> Prism {
        key += (corners + [sweep, SIMD3(repeating: Double(corners.count))]).map { SIMD3<Int64>($0 * 1e6, rounding: .toNearestOrEven) }
        return Prism(corners: corners, sweep: sweep)
    }

    private static func local(_ p: SIMD2<Double>, _ z: Double, _ place: Placement) -> SIMD3<Double> {
        let d = p - place.origin
        return SIMD3(simd_dot(d, place.along), d.y * place.along.x - d.x * place.along.y, z)
    }

    func solid() throws -> Shape {
        // Gluing what only touches is several times faster than cutting it, but it fails where two overlap a hair.
        @Sendable func joined(_ shapes: [Shape], touching: Bool, tidy: Bool = false) throws -> Shape {
            guard touching else { return try Shape.joiningPrisms(shapes, tidy: tidy) }
            do { return try Shape.joiningPrisms(shapes, touching: true, tidy: tidy) } catch { return try Shape.joiningPrisms(shapes, tidy: tidy) }
        }
        @Sendable func made(_ p: Prism) throws -> Shape { try Shape.prism(p.corners.map(Vec3.init), sweep: Vec3(p.sweep)) }
        if clusters.count == 1, bridges.isEmpty { return try joined(clusters[0].map(made), touching: isTouching, tidy: true) }
        // Each has shapes of its own, so they can be joined at the same time.
        var results = [Result<Shape, Error>?](repeating: nil, count: clusters.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: clusters.count) { i in out[i] = Result { try joined(clusters[i].map(made), touching: isTouching) } }
        }
        let parts = try results.map { try $0!.get() }
        return try joined(parts + bridges.map(made), touching: true, tidy: true)
    }
}

extension Mesh {
    /// Meshes of separate solids as the one of their compound: faces, edges and corners count on.
    init(joining meshes: [Mesh]) {
        self = .empty
        for m in meshes {
            let corner = UInt32(positions.count), face = triangleFaces.last.map { $0 + 1 } ?? 0
            positions += m.positions
            normals += m.normals
            indices += m.indices.map { $0 + corner }
            triangleFaces += m.triangleFaces.map { $0 + face }
            edges += m.edges
            brepVertices += m.brepVertices
        }
    }

    fileprivate func placed(_ place: Placement) -> Mesh {
        let a = place.along, o = place.origin
        func turn(_ v: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(Float(a.x) * v.x - Float(a.y) * v.y, Float(a.y) * v.x + Float(a.x) * v.y, v.z)
        }
        func move(_ v: SIMD3<Float>) -> SIMD3<Float> {
            let x = Double(v.x), y = Double(v.y)
            return SIMD3(Float(a.x * x - a.y * y + o.x), Float(a.y * x + a.x * y + o.y), v.z)
        }
        return Mesh(positions: positions.map(move), normals: normals.map(turn), indices: indices, triangleFaces: triangleFaces,
                    edges: edges.map { $0.map(move) }, brepVertices: brepVertices.map(move))
    }
}
