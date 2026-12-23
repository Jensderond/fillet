import FilletKernel
import Foundation
import simd
import Synchronization

extension EvaluatedModel {
    /// Print check of `bodies` (the visible ones) that knows about fins: like
    /// ``PrintAnalysis/analyze(meshes:preset:overhangAngleDegrees:)`` on their display meshes, but
    /// ``PrintAnalysis/overhangTriangles`` are only the overhangs still in the air. What fins hold is
    /// in ``PrintAnalysis/carriedTriangles``. In neither: what a Supports step left out because it
    /// prints without, what leans out less than that step's angle, and the fins' own undersides.
    ///
    /// Fins only count when their body is among `bodies`, and only on the shape they were made for. Of an
    /// overhang they hold for a part, the area that hangs free is the step's own
    /// (``SupportsReport/Region/bareArea``), and a few triangles near it stand for it.
    public func printAnalysis(of bodies: [EvaluatedBody], preset: PrinterPreset, overhangAngleDegrees: Double = 45) -> PrintAnalysis {
        supportedAnalysis(of: bodies, preset: preset, overhangAngleDegrees: overhangAngleDegrees).analysis
    }

    /// What of an overhang hangs free although it has fins.
    struct OpenPart {
        var region: SupportsReport.Region
        /// In mm², as the step measured it.
        var area: Double
        /// The triangles that stand for it: whole ones, so together they are mostly larger.
        var triangles: [MeshTriangle]
        /// The worst place, where the step knows one.
        var place: Vec3?
    }

    func supportedAnalysis(of bodies: [EvaluatedBody], preset: PrinterPreset, overhangAngleDegrees: Double) -> (analysis: PrintAnalysis, open: [OpenPart]) {
        let meshes = bodies.map { self.meshes[$0.ref] ?? .empty }
        let topologies = TopologyCache.shared.topologies(of: bodies, meshes)
        var analysis = PrintAnalysis.analyze(meshes: meshes, topologies: topologies, preset: preset, overhangAngleDegrees: overhangAngleDegrees)
        let steps = supports.filter { step, report in report.fins == 0 || bodies.contains { $0.ref == BodyRef(step) } }
        guard !steps.isEmpty || bodies.contains(where: \.isSupport) else { return (analysis, []) }

        // Per body and step: the overhangs on each of its faces.
        struct Known { var report: SupportsReport; var isChecked: Bool; var regions: [Int: [SupportsReport.Region]] = [:] }
        let known = bodies.map { body in
            steps.filter { isCurrent(body.ref, for: $0.key) }.map { step in
                var k = Known(report: step.value, isChecked: step.value.checked.contains(body.ref))
                for region in step.value.regions where region.body == body.ref { for face in region.faces { k.regions[face, default: []].append(region) } }
                return k
            }
        }
        /// Triangles of overhangs that hang free for a part, with their area, and that part's nearest place and how far off it is.
        var partly: [SupportsReport.Region: [(triangle: MeshTriangle, area: Double, place: Vec3?, away: Double)]] = [:]
        let all = analysis.overhangTriangles
        analysis.overhangTriangles = []
        analysis.overhangArea = 0
        for t in all where !bodies[t.mesh].isSupport {
            let mesh = meshes[t.mesh]
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t.triangle + $0])]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0]), length = simd_length(normal)
            let lean = asin(min(1, max(0, -normal.z / max(length, 1e-12)))) * 180 / .pi, middle = Vec3((p[0] + p[1] + p[2]) / 3)
            let face = mesh.triangleFaces.indices.contains(t.triangle) ? Int(mesh.triangleFaces[t.triangle]) : -1
            var isSettled = false, isCarried = false
            for step in known[t.mesh] {
                if step.isChecked, lean <= step.report.angle + 0.01 { isSettled = true }
                // A face can have several overhangs: the nearest one is this triangle's.
                let region = step.regions[face]?.min { $0.center.distance(to: middle) < $1.center.distance(to: middle) }
                switch region?.outcome {
                case .carried:
                    isCarried = true
                    if let region, region.bareArea > 0 {
                        let place = step.report.bareSpots.filter { $0.reason == .tooFar }.map(\.point).min { $0.distance(to: middle) < $1.distance(to: middle) }
                        partly[region, default: []].append((t, length / 2, place, place?.distance(to: middle) ?? .infinity))
                    }
                case .leftOut(let reason): isSettled = isSettled || reason.printsWithout
                // Not in the air then: buried in another body, or resting on one.
                case nil: isSettled = isSettled || step.isChecked
                }
            }
            if isCarried {
                analysis.carriedTriangles.append(t)
                analysis.carriedArea += length / 2
            } else if !isSettled {
                analysis.overhangTriangles.append(t)
                analysis.overhangArea += length / 2
            }
        }
        // The area that hangs free is known, not its outline: a flat overhang can be two big triangles. The
        // ones nearest to it stand for it.
        var parts: [OpenPart] = []
        for (region, triangles) in partly.sorted(by: { ($0.key.bareArea, $1.key.lowest) > ($1.key.bareArea, $0.key.lowest) }) {
            let near = triangles.sorted { $0.away < $1.away }
            var open: Set<MeshTriangle> = [], area = 0.0
            for t in near where area < region.bareArea {
                open.insert(t.triangle)
                area += t.area
            }
            let standing = open.sorted { ($0.mesh, $0.triangle) < ($1.mesh, $1.triangle) }
            analysis.carriedTriangles.removeAll(where: open.contains)
            analysis.overhangTriangles += standing
            let free = min(region.bareArea, triangles.reduce(0) { $0 + $1.area })
            analysis.carriedArea -= free
            analysis.overhangArea += free
            parts.append(OpenPart(region: region, area: free, triangles: standing, place: near.first?.place))
        }
        return (analysis, parts)
    }

    /// Whether a body is still as the Supports step `step` found it, so its fins fit. A step that did
    /// the same to both, like moving them, leaves them fitting.
    func isCurrent(_ body: BodyRef, for step: UUID) -> Bool {
        guard let found = checkedBodies[step]?.first(where: { $0.ref == body }), let now = self.body(body) else { return false }
        return now.shape === found.shape || now.lastFeature == self.body(BodyRef(step))?.lastFeature
    }
}

/// How the edges of the display meshes fit together, kept per body: the app asks for a print check after
/// every change, and a change to the fins leaves all other bodies as they were.
private final class TopologyCache: Sendable {
    static let shared = TopologyCache()

    /// The shape is kept, so nothing else gets its identity.
    private struct Entry { var shape: Shape; var textures: [BodyTexture]; var triangles: Int; var topology: PrintAnalysis.Topology }
    private let known = Mutex<[Entry]>([])
    private static let kept = 96

    func topologies(of bodies: [EvaluatedBody], _ meshes: [Mesh]) -> [PrintAnalysis.Topology] {
        var found = known.withLock { known in
            zip(bodies, meshes).map { body, mesh in
                known.first { $0.shape === body.shape && $0.triangles == mesh.triangleCount && $0.textures == body.textures }?.topology
            }
        }
        let missing = found.indices.filter { found[$0] == nil }
        for (i, topology) in zip(missing, PrintAnalysis.topologies(of: missing.map { meshes[$0] })) { found[i] = topology }
        known.withLock { known in
            known += missing.map { Entry(shape: bodies[$0].shape, textures: bodies[$0].textures, triangles: meshes[$0].triangleCount, topology: found[$0]!) }
            known.removeFirst(max(known.count - max(Self.kept, bodies.count), 0))
        }
        return found.map { $0! }
    }
}
