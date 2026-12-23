import FilletKernel
import Foundation
import simd

extension EvaluatedModel {
    /// Print check of `bodies` (the visible ones) that knows about fins: like
    /// ``PrintAnalysis/analyze(meshes:preset:overhangAngleDegrees:)`` on their display meshes, but
    /// ``PrintAnalysis/overhangTriangles`` are only the overhangs still in the air. What fins hold is
    /// in ``PrintAnalysis/carriedTriangles``. In neither: what a Supports step left out because it
    /// prints without, what leans out less than that step's angle, and the fins' own undersides.
    ///
    /// Fins only count when their body is among `bodies`, and only on the shape they were made for.
    public func printAnalysis(of bodies: [EvaluatedBody], preset: PrinterPreset, overhangAngleDegrees: Double = 45) -> PrintAnalysis {
        let meshes = bodies.map { self.meshes[$0.ref] ?? .empty }
        var analysis = PrintAnalysis.analyze(meshes: meshes, preset: preset, overhangAngleDegrees: overhangAngleDegrees)
        let steps = supports.filter { step, report in report.fins == 0 || bodies.contains { $0.ref == BodyRef(step) } }
        guard !steps.isEmpty || bodies.contains(where: \.isSupport) else { return analysis }

        let all = analysis.overhangTriangles
        analysis.overhangTriangles = []
        analysis.overhangArea = 0
        for t in all where !bodies[t.mesh].isSupport {
            let body = bodies[t.mesh], mesh = meshes[t.mesh]
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t.triangle + $0])]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0]), length = simd_length(normal)
            let lean = asin(min(1, max(0, -normal.z / max(length, 1e-12)))) * 180 / .pi, middle = Vec3((p[0] + p[1] + p[2]) / 3)
            let face = mesh.triangleFaces.indices.contains(t.triangle) ? Int(mesh.triangleFaces[t.triangle]) : -1
            var isSettled = false, isCarried = false
            for (step, report) in steps where isCurrent(body.ref, for: step) {
                if report.checked.contains(body.ref), lean <= report.angle + 0.01 { isSettled = true }
                // A face can have several overhangs: the nearest one is this triangle's.
                let region = report.regions.filter { $0.body == body.ref && $0.faces.contains(face) }
                    .min { $0.center.distance(to: middle) < $1.center.distance(to: middle) }
                switch region?.outcome {
                case .carried: isCarried = true
                case .leftOut(let reason): isSettled = isSettled || reason.printsWithout
                // Not in the air then: buried in another body, or resting on one.
                case nil: isSettled = isSettled || report.checked.contains(body.ref)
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
        return analysis
    }

    /// Whether a body is still as the Supports step `step` found it, so its fins fit. A step that did
    /// the same to both, like moving them, leaves them fitting.
    func isCurrent(_ body: BodyRef, for step: UUID) -> Bool {
        guard let found = checkedBodies[step]?.first(where: { $0.ref == body }), let now = self.body(body) else { return false }
        return now.shape === found.shape || now.lastFeature == self.body(BodyRef(step))?.lastFeature
    }
}
