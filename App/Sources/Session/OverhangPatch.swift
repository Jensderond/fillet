import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import simd

/// The bit of an overhang that hangs free although the rest has fins, to draw over the part.
///
/// A ``SupportsReport`` has the area of such a bit and its worst place, not its outline. The surface
/// nearest to that place, as large as the area, stands for it. What is right above a fin is left out.
struct OverhangPatch: Sendable {
    /// Just off the surface, on its free side.
    var mesh: Mesh
    var bounds: Bounds3
    /// In mm².
    var area: Double

    /// Where a fin is missing on an overhang that holds without it: large enough to see.
    static let markerArea = 12.0

    /// The triangles of some faces that lean out, in mm.
    typealias Surface = [(a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>)]

    /// The faces of an overhang as `mesh` has them, only where they lean out more than `angle`.
    static func surface(_ faces: Set<Int>, of mesh: Mesh, past angle: Double) -> Surface {
        let threshold = sin(angle * .pi / 180) - 0.02
        return mesh.triangleFaces.indices.compactMap { t in
            guard faces.contains(Int(mesh.triangleFaces[t])) else { return nil }
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t + $0])]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0]), length = simd_length(normal)
            return length > 1e-9 && -normal.z >= threshold * length ? (p[0], p[1], p[2]) : nil
        }
    }

    /// `area` mm² of `surface`, the nearest to `spots` first. Nil when there is nothing near them.
    init?(of surface: Surface, around spots: [SIMD3<Double>], area: Double, fins: Mesh?) {
        guard !spots.isEmpty, area > 0 else { return nil }
        func distance(_ p: SIMD3<Double>) -> Double { spots.reduce(.infinity) { min($0, simd_distance($1, p)) } }
        let share = (area / Double(spots.count)).squareRoot(), grain = min(max(share / 12, 0.3), 1.5)
        var reach = 1.5 * share + 1, kept: [(piece: Surface.Element, away: Double, area: Double)] = []
        // Wider until there is enough of it: a narrow strip is long for its area.
        for _ in 0..<6 {
            var isWhole = true, left = surface
            kept = []
            let tops = Self.tops(of: fins, near: spots, within: reach + 2)
            while let t = left.popLast() {
                let middle = (t.a + t.b + t.c) / 3, away = distance(middle)
                let sides = [simd_distance(t.a, t.b), simd_distance(t.b, t.c), simd_distance(t.c, t.a)], longest = sides.max()!
                guard away - longest <= reach else { isWhole = false; continue }
                if longest > grain {
                    // Cut across the longest side, so the bits stay about as wide as they are long.
                    let k = sides.firstIndex(of: longest)!, p = [t.a, t.b, t.c]
                    let from = p[k], to = p[(k + 1) % 3], tip = p[(k + 2) % 3], half = (from + to) / 2
                    left.append((from, half, tip))
                    left.append((half, to, tip))
                } else if !Self.isOnFin(middle, tops) {
                    kept.append((t, away, simd_length(simd_cross(t.b - t.a, t.c - t.a)) / 2))
                }
            }
            if isWhole || kept.reduce(0, { $0 + $1.area }) >= area { break }
            reach *= 1.8
        }
        kept.sort { $0.away < $1.away }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], sum = 0.0
        for k in kept where sum < area {
            let normal = simd_normalize(simd_cross(k.piece.b - k.piece.a, k.piece.c - k.piece.a))
            positions += [k.piece.a, k.piece.b, k.piece.c].map { SIMD3<Float>($0 + normal * 0.06) }
            normals += Array(repeating: SIMD3<Float>(normal), count: 3)
            sum += k.area
        }
        guard let bounds = Bounds3(points: positions.map { Vec3($0) }) else { return nil }
        self.area = area
        self.bounds = bounds
        mesh = Mesh(positions: positions, normals: normals, indices: positions.indices.map(UInt32.init),
                    triangleFaces: Array(repeating: 0, count: positions.count / 3), edges: [])
    }

    /// Whether a place is on the patch, or so close beside it that it is the same trouble.
    func isNear(_ p: Vec3) -> Bool { mesh.positions.contains { simd_distance($0, p.float) < 4 } }

    /// Patches as the viewport draws them: faintly where the part or a fin is in front.
    static func sceneBody(_ patches: [OverhangPatch]) -> SceneBody {
        let positions = patches.flatMap(\.mesh.positions)
        let mesh = Mesh(positions: positions, normals: patches.flatMap(\.mesh.normals), indices: positions.indices.map(UInt32.init),
                        triangleFaces: Array(repeating: 0, count: positions.count / 3), edges: [])
        // The overhang tint's red, brighter: undersides are in the shade, and this has to stand out.
        let red = OverhangStyle().color, bright = ViewportColor(red.r * 1.4, red.g * 1.4, red.b * 1.4)
        return SceneBody(id: id, mesh: mesh, version: mesh.positions.hashValue, color: bright, opacity: 0.85, showsEdges: false, pickable: false)
    }

    private static let id = UUID()

    /// The edges of fins near `spots`, seen from above.
    private static func tops(of fins: Mesh?, near spots: [SIMD3<Double>], within reach: Double) -> [(a: SIMD3<Double>, b: SIMD3<Double>)] {
        (fins?.edges ?? []).flatMap { line in
            zip(line, line.dropFirst()).compactMap { a, b in
                let a = SIMD3<Double>(a), b = SIMD3<Double>(b)
                let isNear = spots.contains { max(a.z, b.z) > $0.z - reach && level(from: $0, toA: a, b).distance < reach }
                return isNear ? (a, b) : nil
            }
        }
    }

    /// How far `p` is from a line seen from above, and how high the line is there.
    private static func level(from p: SIMD3<Double>, toA a: SIMD3<Double>, _ b: SIMD3<Double>) -> (distance: Double, z: Double) {
        let d = SIMD2(b.x - a.x, b.y - a.y), q = SIMD2(p.x - a.x, p.y - a.y), length = simd_length_squared(d)
        guard length > 1e-9 else { return (simd_length(q), max(a.z, b.z)) }
        let t = min(max(simd_dot(q, d) / length, 0), 1)
        return (simd_distance(q, d * t), a.z + (b.z - a.z) * t)
    }

    private static func isOnFin(_ p: SIMD3<Double>, _ tops: [(a: SIMD3<Double>, b: SIMD3<Double>)]) -> Bool {
        tops.contains { top in
            let l = level(from: p, toA: top.a, top.b)
            return l.distance < 1 && l.z > p.z - 1.5 && l.z < p.z + 0.5
        }
    }

    /// From `p` to the nearest place on `surface`.
    static func distance(from p: SIMD3<Double>, to surface: Surface) -> Double {
        surface.reduce(.infinity) { least, t in
            let normal = simd_normalize(simd_cross(t.b - t.a, t.c - t.a)), corners = [t.a, t.b, t.c]
            let isAbove = (0..<3).allSatisfy { simd_dot(simd_cross(corners[($0 + 1) % 3] - corners[$0], p - corners[$0]), normal) >= 0 }
            if isAbove { return min(least, abs(simd_dot(p - t.a, normal))) }
            return (0..<3).reduce(least) { least, k in
                let a = corners[k], d = corners[(k + 1) % 3] - a, s = simd_length_squared(d)
                return min(least, simd_distance(p, a + d * (s > 0 ? min(max(simd_dot(p - a, d) / s, 0), 1) : 0)))
            }
        }
    }
}

extension OverhangVerdict {
    /// A whole number, "1,893": it is about how much, not how exactly.
    static func area(_ mm2: Double) -> String {
        max(mm2, 1).formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US")))
    }
}

extension SupportsReport.Region {
    /// It has fins, but a part of it hangs free all the same.
    var hangsPartly: Bool { bareArea > 0 }
}

extension SupportsReport {
    /// The overhangs that hang free for a part, each with a patch over that part where it can be found.
    /// - Parameter surface: an overhang's faces as they are shown.
    func openPatches(fins: Mesh?, surface: (Region) -> OverhangPatch.Surface) -> [(region: Region, patch: OverhangPatch?)] {
        let partly = regions.filter(\.hangsPartly).map { (region: $0, surface: surface($0)) }
        var spots: [[SIMD3<Double>]] = Array(repeating: [], count: partly.count)
        for spot in bareSpots where spot.reason == .tooFar {
            let p = spot.point.simd, away = partly.map { OverhangPatch.distance(from: p, to: $0.surface) }
            if let k = away.indices.min(by: { away[$0] < away[$1] }), away[k] < 2 { spots[k].append(p) }
        }
        return partly.indices.map { k in
            (partly[k].region, OverhangPatch(of: partly[k].surface, around: spots[k], area: partly[k].region.bareArea, fins: fins))
        }
    }
}
