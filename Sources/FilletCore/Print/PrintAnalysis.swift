import FilletKernel
import Foundation
import simd
import Synchronization

/// Filament materials for weight estimates.
public enum Material: String, Hashable, Sendable, Codable, CaseIterable {
    case pla, petg

    /// Density in g/cm³.
    public var density: Double {
        switch self {
        case .pla: 1.24
        case .petg: 1.27
        }
    }
}

/// A triangle of one of the analysed meshes.
public struct MeshTriangle: Hashable, Sendable {
    /// Index into the `meshes` array passed to ``PrintAnalysis/analyze(meshes:preset:overhangAngleDegrees:)``.
    public var mesh: Int
    /// Triangle index within that mesh.
    public var triangle: Int
}

/// Printability report for a set of meshes (all bodies of a design).
public struct PrintAnalysis: Sendable {
    /// Combined bounds of all meshes (mm); nil when there are no vertices.
    public var boundsMin: SIMD3<Double>?
    public var boundsMax: SIMD3<Double>?
    /// Bounding-box size (zero when empty).
    public var size: SIMD3<Double>
    /// The parts fit the build volume as oriented, or rotated 90° around Z.
    public var fitsOnBed: Bool
    /// They fit only when rotated 90° around Z.
    public var fitsOnlyRotated: Bool
    /// Downward-facing triangles steeper than the threshold, excluding those resting on the bed.
    public var overhangTriangles: [MeshTriangle]
    /// Total area of ``overhangTriangles`` in mm².
    public var overhangArea: Double
    /// Overhangs that fins hold up, and so aren't in ``overhangTriangles``. Only filled in by
    /// ``EvaluatedModel/printAnalysis(of:preset:overhangAngleDegrees:)``, which knows the fins.
    public var carriedTriangles: [MeshTriangle] = []
    /// Total area of ``carriedTriangles`` in mm².
    public var carriedArea = 0.0
    /// Enclosed volume in mm³ (signed tetrahedra; meaningful for closed meshes).
    public var volume: Double
    /// Every mesh is closed and consistently oriented.
    public var isWatertight: Bool
    /// Edges used by only one triangle (holes), over all meshes.
    public var boundaryEdgeCount: Int
    /// Edges used by more than two triangles or twice in the same direction.
    public var nonManifoldEdgeCount: Int

    public var overhangCount: Int { overhangTriangles.count }

    /// Why the meshes aren't watertight, e.g. "85 non-manifold edges"; nil when they are.
    public var watertightIssue: String? {
        guard !isWatertight else { return nil }
        func edges(_ n: Int, _ kind: String) -> String { n == 1 ? "1 \(kind) edge" : "\(n) \(kind) edges" }
        var issues: [String] = []
        if boundaryEdgeCount > 0 { issues.append(edges(boundaryEdgeCount, "open")) }
        if nonManifoldEdgeCount > 0 { issues.append(edges(nonManifoldEdgeCount, "non-manifold")) }
        return issues.isEmpty ? "A body has no surface" : issues.joined(separator: ", ")
    }

    /// Estimated filament weight in grams for a solid (100 % infill) print.
    public func grams(_ material: Material) -> Double { abs(volume) / 1000 * material.density }

    /// Analyses meshes for printing on `preset`.
    ///
    /// - Parameter overhangAngleDegrees: a downward-facing surface counts as an
    ///   overhang when it is tilted more than this from vertical (a vertical
    ///   wall is 0°, a flat ceiling 90°).
    public static func analyze(meshes: [Mesh], preset: PrinterPreset, overhangAngleDegrees: Double = 45) -> PrintAnalysis {
        analyze(meshes: meshes, topologies: topologies(of: meshes), preset: preset, overhangAngleDegrees: overhangAngleDegrees)
    }

    /// How the edges of a mesh fit together, which takes most of an analysis to find out.
    struct Topology: Hashable, Sendable {
        var boundary = 0, nonManifold = 0
    }

    /// The topology of each mesh, worked out concurrently.
    static func topologies(of meshes: [Mesh]) -> [Topology] {
        let found = Mutex([Topology](repeating: Topology(), count: meshes.count))
        DispatchQueue.concurrentPerform(iterations: meshes.count) { i in
            let mesh = meshes[i], one = edgeTopology(mesh, mesh.positions.map { SIMD3<Double>($0) })
            found.withLock { $0[i] = Topology(boundary: one.boundary, nonManifold: one.nonManifold) }
        }
        return found.withLock { $0 }
    }

    /// The analysis of meshes whose topologies are known.
    static func analyze(meshes: [Mesh], topologies: [Topology], preset: PrinterPreset, overhangAngleDegrees: Double) -> PrintAnalysis {
        var lo: SIMD3<Double>?
        var hi: SIMD3<Double>?
        for m in meshes {
            guard let b = m.bounds else { continue }
            let bmin = SIMD3<Double>(b.min), bmax = SIMD3<Double>(b.max)
            lo = lo.map { simd_min($0, bmin) } ?? bmin
            hi = hi.map { simd_max($0, bmax) } ?? bmax
        }
        var size = SIMD3<Double>.zero
        if let lo, let hi { size = hi - lo }
        let bed = preset.bedSize
        let eps = 1e-6
        let fitsAsIs = size.x <= bed.x + eps && size.y <= bed.y + eps && size.z <= bed.z + eps
        let fitsRotated = size.y <= bed.x + eps && size.x <= bed.y + eps && size.z <= bed.z + eps

        // Overhangs: overhang angle from vertical = asin(-n.z) for downward normals.
        let threshold = sin(max(0, min(90, overhangAngleDegrees)) * .pi / 180)
        let bedZ = lo?.z ?? 0
        let bedTolerance = 0.01
        var overhangs: [MeshTriangle] = []
        var overhangArea = 0.0
        var volume = 0.0
        var watertight = !meshes.isEmpty
        var boundary = 0
        var nonManifold = 0

        for (mi, mesh) in meshes.enumerated() {
            let pos = mesh.positions.map { SIMD3<Double>($0) }
            let triCount = mesh.indices.count / 3
            for t in 0..<triCount {
                guard let (a, b, c) = triangle(mesh, pos, t) else { continue }
                volume += simd_dot(a, simd_cross(b, c)) / 6
                let cross = simd_cross(b - a, c - a)
                let area2 = simd_length(cross)
                guard area2 > 1e-12 else { continue }
                let n = cross / area2
                guard -n.z > threshold + 1e-9 else { continue }
                if max(a.z, b.z, c.z) <= bedZ + bedTolerance { continue }  // resting on the bed
                overhangs.append(MeshTriangle(mesh: mi, triangle: t))
                overhangArea += area2 / 2
            }
            let topo = topologies[mi]
            boundary += topo.boundary
            nonManifold += topo.nonManifold
            if topo.boundary > 0 || topo.nonManifold > 0 || triCount == 0 { watertight = false }
        }

        return PrintAnalysis(
            boundsMin: lo, boundsMax: hi, size: size, fitsOnBed: fitsAsIs || fitsRotated,
            fitsOnlyRotated: !fitsAsIs && fitsRotated, overhangTriangles: overhangs, overhangArea: overhangArea,
            volume: volume, isWatertight: watertight, boundaryEdgeCount: boundary, nonManifoldEdgeCount: nonManifold)
    }

    /// The overhang on one face of a body.
    public struct OverhangFace: Hashable, Sendable {
        /// Index into the analysed meshes.
        public var mesh: Int
        /// Index of the B-rep face.
        public var face: Int
        /// In mm².
        public var area: Double
        /// How far it leans out at its worst: degrees from vertical, 90 for a flat ceiling.
        public var angle: Double
        /// The middle of the overhanging part.
        public var center: SIMD3<Double>
    }

    /// ``overhangTriangles`` put together per face, the largest first. `meshes` are the ones analysed.
    public func overhangFaces(of meshes: [Mesh]) -> [OverhangFace] { Self.faces(of: overhangTriangles, in: meshes) }

    /// ``carriedTriangles`` put together per face, the largest first.
    public func carriedFaces(of meshes: [Mesh]) -> [OverhangFace] { Self.faces(of: carriedTriangles, in: meshes) }

    private static func faces(of triangles: [MeshTriangle], in meshes: [Mesh]) -> [OverhangFace] {
        struct Key: Hashable { var mesh, face: Int }
        var faces: [Key: OverhangFace] = [:]
        for t in triangles {
            let mesh = meshes[t.mesh]
            guard mesh.triangleFaces.indices.contains(t.triangle) else { continue }
            let corners = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t.triangle + $0])]) }
            let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0]), length = simd_length(cross)
            let area = length / 2, angle = asin(min(1, -cross.z / length)) * 180 / .pi
            let key = Key(mesh: t.mesh, face: Int(mesh.triangleFaces[t.triangle]))
            var f = faces[key] ?? OverhangFace(mesh: key.mesh, face: key.face, area: 0, angle: 0, center: .zero)
            f.area += area
            f.angle = max(f.angle, angle)
            f.center += (corners[0] + corners[1] + corners[2]) / 3 * area
            faces[key] = f
        }
        return faces.values.map { f in
            var f = f
            f.center /= f.area
            return f
        }.sorted { ($0.area, $1.mesh, $1.face) > ($1.area, $0.mesh, $0.face) }
    }

    /// The three corners of triangle `t`, or nil when an index is out of range.
    static func triangle(_ mesh: Mesh, _ pos: [SIMD3<Double>], _ t: Int) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)? {
        let i0 = Int(mesh.indices[3 * t]), i1 = Int(mesh.indices[3 * t + 1]), i2 = Int(mesh.indices[3 * t + 2])
        guard i0 < pos.count, i1 < pos.count, i2 < pos.count else { return nil }
        return (pos[i0], pos[i1], pos[i2])
    }

    /// Counts boundary and non-manifold edges after welding vertices within 1e-4 mm.
    /// A closed, consistently oriented mesh uses every undirected edge exactly
    /// twice, once in each direction.
    static func edgeTopology(_ mesh: Mesh, _ pos: [SIMD3<Double>]) -> (boundary: Int, nonManifold: Int) {
        var welder = MeshWelder(tolerance: 1e-4)
        let remap = pos.map { welder.index(of: $0) }
        struct EdgeKey: Hashable { var a: Int, b: Int }
        var uses: [EdgeKey: (forward: Int, backward: Int)] = [:]
        for t in 0..<(mesh.indices.count / 3) {
            let raw = (0..<3).map { Int(mesh.indices[3 * t + $0]) }
            guard raw.allSatisfy({ $0 < remap.count }) else { continue }
            let v = raw.map { remap[$0] }
            guard v[0] != v[1], v[1] != v[2], v[0] != v[2] else { continue }  // degenerate after welding
            for k in 0..<3 {
                let a = v[k], b = v[(k + 1) % 3]
                let key = EdgeKey(a: min(a, b), b: max(a, b))
                var u = uses[key] ?? (0, 0)
                if a < b { u.forward += 1 } else { u.backward += 1 }
                uses[key] = u
            }
        }
        var boundary = 0, nonManifold = 0
        for u in uses.values {
            if u.forward == 1 && u.backward == 1 { continue }
            if u.forward + u.backward == 1 { boundary += 1 } else { nonManifold += 1 }
        }
        return (boundary, nonManifold)
    }
}
