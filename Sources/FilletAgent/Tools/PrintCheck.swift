import FilletCore
import FilletKernel
import Foundation

extension Report {
    /// The most faces listed.
    private static let maxFacesListed = 10

    /// The `check_print` tool's answer for `bodies` on the design's printer, with the app's verdict on
    /// their overhangs. Without `angle` it looks from 45°, or from the angle the fins were made for.
    static func printCheck(_ bodies: [EvaluatedBody], _ r: Resolver, angle: Double?) -> JSONValue {
        let steps = SupportSteps(bodies, r)
        let angle = angle ?? steps.angle ?? 45
        let preset = r.document.printerPreset
        let (p, v) = r.model.overhangVerdict(of: bodies, preset: preset, from: angle)
        var out: [String: JSONValue] = [
            "printer": .string(preset.name), "bed": .vec(preset.bedSize, 0),
            "size": .vec(p.size, 2), "fits_on_bed": .bool(p.fitsOnBed), "fits_only_rotated": .bool(p.fitsOnlyRotated),
            "lowest_z": p.boundsMin.map { .rounded($0.z, 3) } ?? .null,
            "overhang_angle": .rounded(angle, 1), "needs_supports": .bool(v.needsSupports),
            "overhang_area_mm2": .rounded(v.open + v.gentle + v.carried, 1), "open_overhang_area_mm2": .rounded(v.open, 1),
            "gentle_overhang_area_mm2": .rounded(v.gentle, 1), "carried_overhang_area_mm2": .rounded(v.carried, 1),
            "watertight": .bool(p.isWatertight),
            "open_edges": .number(Double(p.boundaryEdgeCount)), "non_manifold_edges": .number(Double(p.nonManifoldEdgeCount)),
            "volume_mm3": .rounded(p.volume, 1), "pla_grams": .rounded(p.grams(.pla), 1),
            "pla_grams_note": "if printed solid; with infill a slicer says less",
            "bodies": .array(bodies.map { .string(r.bodyLabel($0)) }),
        ]
        if !steps.changed.isEmpty {
            out["fins_no_longer_fit"] = .array(steps.changed.map { ["fins": .string($0.fins), "changed_by": .string($0.change)] })
        }
        if !steps.leftOut.isEmpty { out["fins_left_out"] = .array(steps.leftOut.map { .string($0) }) }
        if let next = steps.next(v) { out["next"] = .string(next) }

        // What needs something under it first, then what usually prints, then what fins hold up.
        let meshes = bodies.map { r.model.meshes[$0.ref] ?? .empty }
        let found = p.overhangFaces(of: meshes).filter { v.faces[bodies[$0.mesh].ref]?.contains($0.face) == true }
        let isOpen = { (o: PrintAnalysis.OverhangFace) in v.openFaces[bodies[o.mesh].ref]?.contains(o.face) == true }
        var open = found.filter(isOpen), carried = p.carriedFaces(of: meshes)
        let gentle = found.filter { !isOpen($0) }
        // A face that fins hold for a part is in both lists, each with its own part of the area.
        for (i, o) in open.enumerated() {
            guard let part = v.openParts[bodies[o.mesh].ref]?[o.face] else { continue }
            let held = part.drawnArea - part.area
            open[i].area -= held
            open[i].center = part.place.simd
            if let k = carried.firstIndex(where: { $0.mesh == o.mesh && $0.face == o.face }) {
                carried[k].area += held
            } else if held > 0.05 {
                var rest = o
                rest.area = held
                carried.append(rest)
            }
        }
        open.sort { ($0.area, $1.mesh, $1.face) > ($1.area, $0.mesh, $0.face) }
        carried.sort { ($0.area, $1.mesh, $1.face) > ($1.area, $0.mesh, $0.face) }
        let all = open + gentle + carried
        guard !all.isEmpty else { return .object(out) }
        out["overhangs"] = .array(all.prefix(maxFacesListed).enumerated().map { i, o in
            let body = bodies[o.mesh]
            var face: [String: JSONValue] = [
                "body": .string(r.bodyLabel(body)), "face": .number(Double(o.face)),
                "area_mm2": .rounded(o.area, 1), "angle": .rounded(o.angle, 1), "center": .vec(o.center, 1),
            ]
            if i >= open.count + gentle.count {
                if let carrier = steps.carrier(of: o, on: body.ref) { face["carried_by"] = .string(carrier) }
            } else if i >= open.count {
                face["prints_without_fins"] = true
            } else if let region = v.bare.first(where: { $0.body == body.ref && $0.faces.contains(o.face) }), case .leftOut(let reason) = region.outcome {
                face["left_out"] = .string(reason.text)
            }
            return .object(face)
        })
        if all.count > maxFacesListed {
            out["overhangs_note"] = .string("\(maxFacesListed) of \(all.count) faces: first the \(open.count) that need supports, then \(gentle.count) that usually print without, then \(carried.count) carried by fins")
        }
        return .object(out)
    }
}

/// The Supports steps that have to do with some bodies in a print check.
private struct SupportSteps {
    /// The angle the fins were made for, when their steps looked at every part as it is now: what
    /// leans out less isn't counted then, and a lower angle in the answer would say it was.
    var angle: Double?
    /// Fins that no longer fit, and the step that changed the part after them.
    var changed: [(fins: String, change: String)] = []
    /// Fins under these bodies that aren't checked along: hidden, or not named.
    var leftOut: [String] = []
    private var steps: [(name: String, report: SupportsReport)] = []

    init(_ bodies: [EvaluatedBody], _ r: Resolver) {
        var angles: [BodyRef: Double] = [:]
        for (i, f) in r.document.features.enumerated() {
            guard let report = r.model.supports[f.id] else { continue }
            let fins = bodies.first { $0.ref.feature == f.id }
            guard report.fins == 0 || fins != nil else {
                if report.regions.contains(where: { region in bodies.contains { $0.ref == region.body } }) { leftOut.append(f.name) }
                continue
            }
            steps.append((f.name, report))
            guard let fins else { continue }
            if let change = r.model.changeAfterFins(of: f.id, in: r.document) { changed.append((f.name, change.name)) }
            for b in bodies where report.checked.contains(b.ref) {
                // Changed since, unless one step did the same to the part and its fins, like moving them.
                guard b.lastFeature == fins.lastFeature || r.document.index(of: b.lastFeature).map({ $0 < i }) ?? false else { continue }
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

    /// What to do about the overhangs, in the order the app offers it. Nil when nothing needs doing.
    func next(_ verdict: OverhangVerdict) -> String? {
        if let (fins, change) = changed.first {
            return "“\(change)” changed the part after “\(fins)” was made: delete “\(fins)” and add it again"
        }
        guard verdict.needsSupports else { return nil }
        if let fins = leftOut.first { return "“\(fins)” isn't checked along: show it, or name it in `bodies` too" }
        if verdict.unseen == 0, let step = steps.last(where: { step in verdict.bare.contains { step.report.regions.contains($0) } }) {
            return "“\(step.name)” has no fins there: get_feature says why, and what to try"
        }
        if verdict.unseen == 0, let step = steps.last(where: { step in verdict.partly.contains { step.report.regions.contains($0) } }) {
            return "“\(step.name)” doesn't hold all of it: get_feature says where it hangs free (`bare_spots`)"
        }
        return "turn the part, put a chamfer under it, or stand fins there with `supports`"
    }
}
