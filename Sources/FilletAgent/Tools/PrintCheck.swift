import FilletCore
import FilletKernel
import Foundation

extension Report {
    /// The `check_print` tool's answer for `bodies` on the design's printer. Without `angle`, overhangs
    /// count from the angle the fins were made for, else from 45°.
    static func printCheck(_ bodies: [EvaluatedBody], _ r: Resolver, angle: Double?) -> JSONValue {
        let steps = SupportSteps(bodies, r)
        let angle = angle ?? steps.angle ?? 45
        let meshes = bodies.map { r.model.meshes[$0.ref] ?? .empty }
        let preset = r.document.printerPreset
        let p = r.model.printAnalysis(of: bodies, preset: preset, overhangAngleDegrees: angle)
        let open = p.overhangFaces(of: meshes), carried = p.carriedFaces(of: meshes)
        var out: [String: JSONValue] = [
            "printer": .string(preset.name), "bed": .vec(preset.bedSize, 0),
            "size": .vec(p.size, 2), "fits_on_bed": .bool(p.fitsOnBed), "fits_only_rotated": .bool(p.fitsOnlyRotated),
            "lowest_z": p.boundsMin.map { .rounded($0.z, 3) } ?? .null,
            "overhang_angle": .rounded(angle, 1),
            "overhang_area_mm2": .rounded(p.overhangArea + p.carriedArea, 1), "open_overhang_area_mm2": .rounded(p.overhangArea, 1),
            "watertight": .bool(p.isWatertight),
            "open_edges": .number(Double(p.boundaryEdgeCount)), "non_manifold_edges": .number(Double(p.nonManifoldEdgeCount)),
            "volume_mm3": .rounded(p.volume, 1), "pla_grams": .rounded(p.grams(.pla), 1),
            "pla_grams_note": "if printed solid; with infill a slicer says less",
            "bodies": .array(bodies.map { .string(r.bodyLabel($0)) }),
        ]
        let overhangs = open.map { ($0, carrier: String?.none) } + carried.map { ($0, carrier: steps.carrier(of: $0, on: bodies[$0.mesh].ref)) }
        guard !overhangs.isEmpty else { return .object(out) }
        out["overhangs"] = .array(overhangs.prefix(10).map { o, carrier in
            var face: [String: JSONValue] = [
                "body": .string(r.bodyLabel(bodies[o.mesh])), "face": .number(Double(o.face)),
                "area_mm2": .rounded(o.area, 1), "angle": .rounded(o.angle, 1), "center": .vec(o.center, 1),
            ]
            if let carrier { face["carried_by"] = .string(carrier) }
            return .object(face)
        })
        if overhangs.count > 10 {
            out["overhangs_note"] = .string(carried.isEmpty ? "the 10 largest of \(overhangs.count) faces"
                : "10 of \(overhangs.count) faces: first the \(open.count) nothing holds up")
        }
        return .object(out)
    }
}

/// The Supports steps that count in a print check of some bodies: those whose fins are among them,
/// and those that found nothing to hold up. What their fins carry is `EvaluatedModel.printAnalysis`'s to say.
private struct SupportSteps {
    /// The angle the steps looked from, when they looked at every part as it is now: what leans out
    /// less isn't counted then, and a lower angle in the answer would say it was.
    var angle: Double?
    private var steps: [(name: String, report: SupportsReport)] = []

    init(_ bodies: [EvaluatedBody], _ r: Resolver) {
        var angles: [BodyRef: Double] = [:]
        for (i, f) in r.document.features.enumerated() {
            let fins = bodies.first { $0.ref.feature == f.id }
            guard let report = r.model.supports[f.id], report.fins == 0 || fins != nil else { continue }
            steps.append((f.name, report))
            for b in bodies where report.checked.contains(b.ref) {
                // Changed since, unless one step did the same to the part and its fins, like moving them.
                guard b.lastFeature == fins?.lastFeature || r.document.index(of: b.lastFeature).map({ $0 < i }) ?? false else { continue }
                angles[b.ref] = max(angles[b.ref] ?? 0, report.angle)
            }
        }
        let parts = bodies.filter { !$0.isSupport }
        if !parts.isEmpty, parts.allSatisfy({ angles[$0.ref] != nil }) { angle = angles.values.min() }
    }

    /// The name of the step whose fins hold a face up.
    func carrier(of face: PrintAnalysis.OverhangFace, on body: BodyRef) -> String? {
        steps.first { step in
            step.report.regions.contains { region in
                guard case .carried = region.outcome else { return false }
                return region.body == body && region.faces.contains(face.face)
            }
        }?.name
    }
}
