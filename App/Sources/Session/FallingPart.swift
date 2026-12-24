import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import simd

/// The ghost of the last part shown, kept while it is: the scene is rebuilt far more often than that.
@MainActor
private enum FallingPartCache {
    static var last: (part: TipVerdict.Part, shapes: [Shape], body: SceneBody?)?
}

/// Showing how a part would fall over: a ghost of it that leans that way, over the edge it stands on.
extension DesignSession {
    /// Shows the least firm part of the print check falling, seen from beside it.
    func showFall() {
        guard let part = printCheck?.tipping.worst else { return }
        shownFall = part
        guard let bounds = Bounds3(points: part.bodies.compactMap { model.body($0)?.shape.bounds }.flatMap { [$0.min, $0.max] }) else { return }
        var c = camera
        c.roll = 0
        c.pitch = 0.3
        // From beside the way it falls, with what falls in front: on the side of the leg that stands loose,
        // or else the one nearest to where the user looks from now. A bit off straight on, so it stays a body.
        let way: Double = part.stance.direction * .pi / 180
        let now = SIMD2<Double>(sin(c.yaw), -cos(c.yaw))
        var from = SIMD2<Double>(sin(way), -cos(way))
        let off = part.stance.middle - SIMD2(bounds.center.x, bounds.center.y), side = simd_dot(from, off)
        if abs(side) > 5 ? side < 0 : simd_dot(from, now) < 0 { from = -from }
        c.yaw = atan2(from.x, -from.y) + .pi / 9
        let lean = bounds.size.z * sin(FallingPart.lean)
        camera = c.framing(Bounds3(min: bounds.min - Vec3(lean, lean, 0), max: bounds.max + Vec3(lean, lean, 0)),
                           viewSize: viewSize, insets: viewInsets, margin: Self.bodyMargin)
    }

    /// The ghost, while the print check still says so.
    var fallingPart: SceneBody? {
        guard let part = shownFall, editing == nil, selection.isEmpty, printCheck?.tipping.open.contains(part) == true else { return nil }
        let bodies = part.bodies.compactMap(model.body)
        if let last = FallingPartCache.last, last.part == part, last.shapes.elementsEqual(bodies.map(\.shape), by: ===) { return last.body }
        let bed = bodies.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
        let ghost = FallingPart.mesh(bodies.compactMap { model.meshes[$0.ref] }, part.stance, bed: Float(bed)).map(FallingPart.sceneBody)
        FallingPartCache.last = (part, bodies.map(\.shape), ghost)
        return ghost
    }
}

/// A part, or the leg of it that stands loose at the worst moment, leaning over.
enum FallingPart {
    /// How far: enough to see, and clearly not how it stands.
    static let lean = 12 * Double.pi / 180
    private static let id = UUID()

    /// In the red of what hangs free: that is what would go wrong here.
    static func sceneBody(_ mesh: Mesh) -> SceneBody {
        SceneBody(id: id, mesh: mesh, version: mesh.positions.hashValue, color: OverhangStyle().color, opacity: 0.45, pickable: false)
    }

    static func mesh(_ meshes: [Mesh], _ stance: Stance, bed: Float) -> Mesh? {
        var triangles = meshes.flatMap { mesh in
            stride(from: 0, to: mesh.indices.count - 2, by: 3).map { t in (0..<3).map { mesh.positions[Int(mesh.indices[t + $0])] } }
        }
        var edges = meshes.flatMap(\.edges)
        if let height = stance.looseUntil {
            (triangles, edges) = leg(below: bed + Float(height) - 0.3, near: SIMD2<Float>(stance.middle), triangles, edges, bed: bed)
        }
        let angle: Double = stance.direction * .pi / 180
        let way = SIMD2<Float>(Float(cos(angle)), Float(sin(angle)))
        func across(_ p: SIMD3<Float>) -> Float { simd_dot(SIMD2(p.x, p.y), way) }
        guard let edge = triangles.joined().filter({ $0.z < bed + onBed }).map(across).max() else { return nil }
        let (c, s) = (Float(cos(lean)), Float(sin(lean)))
        func turn(_ p: SIMD3<Float>) -> SIMD3<Float> {
            let u = across(p) - edge, up = p.z - bed, move = u * c + up * s - u
            return SIMD3(p.x + way.x * move, p.y + way.y * move, bed + up * c - u * s)
        }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        for corners in triangles {
            let turned = corners.map(turn)
            let normal = simd_cross(turned[1] - turned[0], turned[2] - turned[0])
            guard simd_length(normal) > 1e-9 else { continue }
            positions += turned
            normals += Array(repeating: simd_normalize(normal), count: 3)
        }
        return Mesh(positions: positions, normals: normals, indices: positions.indices.map(UInt32.init),
                    triangleFaces: Array(repeating: 0, count: positions.count / 3), edges: edges.map { $0.map(turn) })
    }

    /// How far above the bed still counts as standing on it.
    private static let onBed: Float = 0.2

    /// What is below a height and hangs together with what stands on the bed near a place.
    private static func leg(below top: Float, near middle: SIMD2<Float>, _ triangles: [[SIMD3<Float>]], _ edges: [[SIMD3<Float>]], bed: Float)
        -> (triangles: [[SIMD3<Float>]], edges: [[SIMD3<Float>]])
    {
        let cut = triangles.flatMap { clip($0, below: top) }
        // Corners at the same place are one; triangles that share one hang together.
        var ids: [SIMD3<Int32>: Int] = [:], parent: [Int] = []
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3<Int32>(SIMD3(p.x * 500, p.y * 500, p.z * 500).rounded(.toNearestOrEven)) }
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        let corners = cut.map { t in
            t.map { p in
                let place = key(p)
                if let id = ids[place] { return id }
                ids[place] = parent.count
                parent.append(parent.count)
                return parent.count - 1
            }
        }
        for t in corners { for i in t.dropFirst() { parent[root(i)] = root(t[0]) } }
        // The one whose foot's middle is nearest.
        var feet: [Int: (sum: SIMD2<Float>, area: Float)] = [:]
        for (t, own) in zip(cut, corners) where t.allSatisfy({ $0.z < bed + onBed }) {
            let area = simd_length(simd_cross(t[1] - t[0], t[2] - t[0])), sum = t[0] + t[1] + t[2]
            feet[root(own[0]), default: (.zero, 0)].sum += SIMD2(sum.x, sum.y) / 3 * area
            feet[root(own[0]), default: (.zero, 0)].area += area
        }
        let away = feet.filter { $0.value.area > 0 }.mapValues { simd_distance($0.sum / $0.area, middle) }
        guard let found = away.min(by: { $0.value < $1.value })?.key else { return (triangles, edges) }
        let own = edges.filter { line in line.first { $0.z <= top }.flatMap { ids[key($0)] }.map(root) == found }
        return (zip(cut, corners).filter { root($1[0]) == found }.map(\.0), own.flatMap { clip(line: $0, below: top) })
    }

    /// The stretches of a line below a height.
    private static func clip(line: [SIMD3<Float>], below top: Float) -> [[SIMD3<Float>]] {
        var kept: [[SIMD3<Float>]] = [[]]
        for (i, p) in line.enumerated() {
            if i > 0, (line[i - 1].z <= top) != (p.z <= top) {
                kept[kept.count - 1].append(line[i - 1] + (p - line[i - 1]) * ((top - line[i - 1].z) / (p.z - line[i - 1].z)))
                if p.z > top { kept.append([]) }
            }
            if p.z <= top { kept[kept.count - 1].append(p) }
        }
        return kept.filter { $0.count >= 2 }
    }

    /// The part of a triangle below a height, as triangles.
    private static func clip(_ t: [SIMD3<Float>], below top: Float) -> [[SIMD3<Float>]] {
        guard t.contains(where: { $0.z > top }) else { return [t] }
        var kept: [SIMD3<Float>] = []
        for i in 0..<3 {
            let a = t[i], b = t[(i + 1) % 3]
            if a.z <= top { kept.append(a) }
            if (a.z <= top) != (b.z <= top) { kept.append(a + (b - a) * ((top - a.z) / (b.z - a.z))) }
        }
        return kept.count < 3 ? [] : (1..<kept.count - 1).map { [kept[0], kept[$0], kept[$0 + 1]] }
    }
}
