import FilletKernel
import Foundation
import simd

/// What there is to say about the overhangs of a design, the same wherever it is said: in the print
/// check, in the shading, and in a Supports step.
///
/// Two angles matter. Past ``SupportsValue/angle``'s default a surface needs something under it, and
/// that is where a new Supports step starts. From the check's own angle up to there it is steep
/// enough to look at, but usually prints without.
public struct OverhangVerdict: Sendable {
    /// Surface that needs something under it and has nothing, in mm².
    public var open = 0.0
    /// The overhangs in ``open`` that a Supports step found but couldn't put fins under, largest first.
    public var bare: [SupportsReport.Region] = []
    /// The overhangs in ``open`` that have fins but hang free for a part, that part largest first. Only
    /// their ``SupportsReport/Region/bareArea`` is in ``open``; the rest is in ``carried``.
    public var partly: [SupportsReport.Region] = []
    /// What of ``open`` isn't in ``bare`` or ``partly``: no step looked at it, in mm².
    public var unseen = 0.0
    /// Surface that leans out past the check's angle but usually prints without supports, in mm².
    public var gentle = 0.0
    /// Surface that fins hold up, in mm².
    public var carried = 0.0
    /// Per body, the faces with some of ``open`` or ``gentle``.
    public var faces: [BodyRef: Set<Int>] = [:]
    /// The ones in ``faces`` with some of ``open``.
    public var openFaces: [BodyRef: Set<Int>] = [:]
    /// Per body, the faces on which something in ``partly`` hangs free.
    public var openParts: [BodyRef: [Int: OpenPart]] = [:]
    /// The largest face with some of ``open``, or else of ``gentle``: where to look.
    public var worst: Place?

    /// What hangs free of a face that has fins too.
    public struct OpenPart: Hashable, Sendable {
        /// In mm².
        public var area: Double
        /// The area of the triangles that stand for it in the ``PrintAnalysis``, in mm²: mostly more.
        public var drawnArea: Double
        /// The worst place of it.
        public var place: Vec3
    }

    public struct Place: Hashable, Sendable {
        public var body: BodyRef
        public var center: Vec3
        /// In mm².
        public var area: Double
    }

    /// Whether anything needs doing.
    public var needsSupports: Bool { open > 0 }
}

extension SupportsReport.Region {
    /// It got no fins and that is nothing to act on: it prints without, or it is a sliver, which
    /// prints whatever is under it.
    public var isSettled: Bool {
        guard case .leftOut(let reason) = outcome else { return false }
        return reason.printsWithout || area <= 4
    }
}

extension EvaluatedModel {
    /// The print check of `bodies` with its verdict on their overhangs.
    ///
    /// A Supports step that made no fins has no say in what needs them: its angle may be set to
    /// anything. What it found out about an overhang, like that it is too short to need fins, holds.
    public func overhangVerdict(of bodies: [EvaluatedBody], preset: PrinterPreset, from angle: Double = 45,
                                needing needed: Double = SupportsValue.angle.defaultValue ?? 60) -> (check: PrintAnalysis, verdict: OverhangVerdict) {
        var model = self
        for (step, report) in supports where report.fins == 0 { model.supports[step]?.checked = [] }
        let (check, parts) = model.supportedAnalysis(of: bodies, preset: preset, overhangAngleDegrees: angle)

        var verdict = OverhangVerdict()
        verdict.carried = check.carriedArea
        let meshes = bodies.map { self.meshes[$0.ref] ?? .empty }
        let steps = supports.filter { step, _ in supports[step]?.fins == 0 || bodies.contains { $0.ref == BodyRef(step) } }
        // The overhangs a step left without fins, on the bodies that are still as it found them.
        var left: [BodyRef: [SupportsReport.Region]] = [:]
        for (step, report) in steps {
            for region in report.regions where isCurrent(region.body, for: step) {
                if case .leftOut = region.outcome { left[region.body, default: []].append(region) }
            }
        }
        struct Face: Hashable { var body: BodyRef, face: Int }
        var sums: [Face: (open: Double, gentle: Double, middle: SIMD3<Double>)] = [:]
        var bare: Set<SupportsReport.Region> = []
        let threshold = max(needed, angle)
        func measure(_ t: MeshTriangle) -> (face: Int, normal: SIMD3<Double>, length: Double, middle: SIMD3<Double>) {
            let mesh = meshes[t.mesh]
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t.triangle + $0])]) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0])
            return (mesh.triangleFaces.indices.contains(t.triangle) ? Int(mesh.triangleFaces[t.triangle]) : -1, normal, simd_length(normal), (p[0] + p[1] + p[2]) / 3)
        }
        // What hangs free beside fins counts for the area the step measured, not for the triangles that
        // stand for it: on a flat overhang one of those can be half of it.
        for part in parts {
            verdict.partly.append(part.region)
            verdict.open += part.area
            let standing = part.triangles.map { (body: bodies[$0.mesh].ref, at: measure($0)) }, whole = standing.reduce(0) { $0 + $1.at.length }
            for t in standing where whole > 0 {
                let area = part.area * t.at.length / whole, place = part.place ?? Vec3(t.at.middle)
                var sum = sums[Face(body: t.body, face: t.at.face)] ?? (0, 0, .zero)
                sum.open += area
                sum.middle += place.simd * area
                sums[Face(body: t.body, face: t.at.face)] = sum
                var open = verdict.openParts[t.body]?[t.at.face] ?? OverhangVerdict.OpenPart(area: 0, drawnArea: 0, place: place)
                open.area += area
                open.drawnArea += t.at.length / 2
                verdict.openParts[t.body, default: [:]][t.at.face] = open
            }
        }
        let standing = Set(parts.flatMap(\.triangles))
        for t in check.overhangTriangles where !standing.contains(t) {
            let body = bodies[t.mesh].ref, (face, normal, length, middle) = measure(t)
            var sum = sums[Face(body: body, face: face)] ?? (0, 0, .zero)
            if asin(min(1, max(0, -normal.z / max(length, 1e-12)))) * 180 / .pi > threshold + 0.01 {
                let region = left[body]?.filter { $0.faces.contains(face) }.min { $0.center.distance(to: Vec3(middle)) < $1.center.distance(to: Vec3(middle)) }
                if let region {
                    if region.isSettled { continue }
                    bare.insert(region)
                } else {
                    verdict.unseen += length / 2
                }
                verdict.open += length / 2
                sum.open += length / 2
            } else {
                verdict.gentle += length / 2
                sum.gentle += length / 2
            }
            sum.middle += middle * length / 2
            sums[Face(body: body, face: face)] = sum
        }
        verdict.bare = bare.sorted { ($0.area, $1.lowest) > ($1.area, $0.lowest) }
        for (at, sum) in sums {
            verdict.faces[at.body, default: []].insert(at.face)
            if sum.open > 0 { verdict.openFaces[at.body, default: []].insert(at.face) }
        }
        verdict.worst = sums.max { ($0.value.open, $0.value.gentle, $1.key.face) < ($1.value.open, $1.value.gentle, $0.key.face) }.map { at, sum in
            OverhangVerdict.Place(body: at.body, center: Vec3(sum.middle / (sum.open + sum.gentle)), area: sum.open + sum.gentle)
        }
        return (check, verdict)
    }

    /// The last step that changed a part after the Supports step `step` made fins or braces for it: they
    /// fit the part as it was. Nil while they fit.
    public func changeAfterFins(of step: UUID, in document: Document) -> Feature? {
        guard let report = supports[step], let own = document.index(of: step), body(BodyRef(step)) != nil else { return nil }
        let held = report.regions.filter { if case .carried = $0.outcome { true } else { false } }.map(\.body)
            + report.bracing.filter { $0.braces != nil }.flatMap(\.bodies)
        return Set(held).filter { !isCurrent($0, for: step) }.compactMap { ref in
            body(ref).flatMap { document.index(of: $0.lastFeature) }
        }.filter { $0 > own }.max().map { document.features[$0] }
    }
}

extension Mesh {
    /// Enclosed volume in mm³ (meaningful for a closed mesh).
    public var enclosedVolume: Double {
        var sum = 0.0
        for t in 0..<indices.count / 3 {
            let a = SIMD3<Double>(positions[Int(indices[3 * t])]), b = SIMD3<Double>(positions[Int(indices[3 * t + 1])])
            sum += simd_dot(a, simd_cross(b, SIMD3<Double>(positions[Int(indices[3 * t + 2])])))
        }
        return abs(sum) / 6
    }
}
