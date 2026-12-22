import FilletCore
import FilletKernel
import Foundation

extension Report {
    /// The `check_print` tool's answer for `bodies` on the design's printer.
    static func printCheck(_ bodies: [EvaluatedBody], _ r: Resolver, angle: Double) -> JSONValue {
        let meshes = bodies.map { r.model.meshes[$0.ref] ?? .empty }
        let preset = r.document.printerPreset
        let p = PrintAnalysis.analyze(meshes: meshes, preset: preset, overhangAngleDegrees: angle)
        // Fins are printed and weighed like the rest, but what leans out on them is meant to.
        let faces = p.overhangFaces(of: meshes)
        let onFins = faces.filter { bodies[$0.mesh].isSupport }.reduce(0) { $0 + $1.area }
        let overhangCare = OverhangCare(bodies, r)
        let overhangs = faces.filter { !bodies[$0.mesh].isSupport }
            .map { (face: $0, care: overhangCare.care(for: $0, on: bodies[$0.mesh].ref)) }
        let open = overhangs.filter { $0.care == .open }, tended = overhangs.filter { $0.care != .open }
        let area = p.overhangArea - onFins
        var out: [String: JSONValue] = [
            "printer": .string(preset.name), "bed": .vec(preset.bedSize, 0),
            "size": .vec(p.size, 2), "fits_on_bed": .bool(p.fitsOnBed), "fits_only_rotated": .bool(p.fitsOnlyRotated),
            "lowest_z": p.boundsMin.map { .rounded($0.z, 3) } ?? .null,
            "overhang_area_mm2": .rounded(area, 1),
            "open_overhang_area_mm2": .rounded(max(0, area - tended.reduce(0) { $0 + $1.face.area }), 1),
            "watertight": .bool(p.isWatertight),
            "open_edges": .number(Double(p.boundaryEdgeCount)), "non_manifold_edges": .number(Double(p.nonManifoldEdgeCount)),
            "volume_mm3": .rounded(p.volume, 1), "pla_grams": .rounded(p.grams(.pla), 1),
            "pla_grams_note": "if printed solid; with infill a slicer says less",
            "bodies": .array(bodies.map { .string(r.bodyLabel($0)) }),
        ]
        guard !overhangs.isEmpty else { return .object(out) }
        out["overhang_angle"] = .rounded(angle, 1)
        out["overhangs"] = .array((open + tended).prefix(10).map { o in
            var face: [String: JSONValue] = [
                "body": .string(r.bodyLabel(bodies[o.face.mesh])), "face": .number(Double(o.face.face)),
                "area_mm2": .rounded(o.face.area, 1), "angle": .rounded(o.face.angle, 1), "center": .vec(o.face.center, 1),
            ]
            switch o.care {
            case .open: break
            case .carried(let step): face["carried_by"] = .string(step)
            case .printsWithout(let reason): face["prints_without_fins"] = .string(reason)
            }
            return .object(face)
        })
        if overhangs.count > 10 {
            out["overhangs_note"] = .string(tended.isEmpty ? "the 10 largest of \(overhangs.count) faces"
                : "10 of \(overhangs.count) faces: first the \(open.count) nothing holds up")
        }
        return .object(out)
    }
}

/// What becomes of the overhangs in a print check of some bodies: fins carry them, they print
/// without, or they are still open.
struct OverhangCare {
    enum Care: Equatable {
        case open
        /// Fins of the step with this name stand under it.
        case carried(by: String)
        /// A Supports step left it out for this reason, which costs nothing.
        case printsWithout(String)
    }

    /// Per Supports step in the check: the overhangs it dealt with, by body.
    private var steps: [(name: String, regions: [BodyRef: [SupportsReport.Region]], finsIncluded: Bool)] = []

    /// - Parameter bodies: the bodies checked. Fins that aren't among them (hidden, or not asked for) carry nothing.
    init(_ bodies: [EvaluatedBody], _ r: Resolver) {
        for (i, f) in r.document.features.enumerated() {
            guard let report = r.model.supports[f.id] else { continue }
            // The report counts faces on the part as the step found it: a later change renumbers them,
            // and may have moved the overhang off its fins.
            let unchanged = Set(bodies.filter { b in r.document.index(of: b.lastFeature).map { $0 < i } ?? false }.map(\.ref))
            steps.append((f.name, Dictionary(grouping: report.regions.filter { unchanged.contains($0.body) }, by: \.body),
                          bodies.contains { $0.ref.feature == f.id }))
        }
    }

    /// This is the one place that decides. It goes by whole faces, so one that is only partly
    /// carried is open.
    func care(for overhang: PrintAnalysis.OverhangFace, on body: BodyRef) -> Care {
        var care = Care.open
        for step in steps {
            let regions = step.regions[body, default: []].filter { $0.faces.contains(overhang.face) }
            guard !regions.isEmpty, !regions.contains(where: { $0.need == .unsupported }) else { continue }
            if regions.contains(where: { $0.need == .carried }) {
                if step.finsIncluded { return .carried(by: step.name) }
            } else if case .leftOut(let reason) = regions[0].outcome {
                care = .printsWithout(reason.text)
            }
        }
        return care
    }
}
