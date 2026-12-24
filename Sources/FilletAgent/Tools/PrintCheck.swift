import FilletCore
import FilletKernel
import Foundation

extension Report {
    /// The most faces listed.
    private static let maxFacesListed = 10

    /// The `check_print` tool's answer for `bodies` on the design's printer, with the app's verdict on
    /// their overhangs and on whether they stay upright. Without `angle` it looks from 45°, or from the angle the fins were made for.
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
        let tipping = r.model.tipVerdict(of: bodies)
        out["may_tip_over"] = .bool(!tipping.open.isEmpty)
        // Nothing about parts that stand firmly.
        if !tipping.open.isEmpty || !tipping.held.isEmpty {
            out["tipping"] = .array((tipping.open + tipping.held).map { standing($0, r) })
            out["tipping_note"] = .string("calculated for PLA without a brim, and not tested in a print: with `braced_by` or `held_by_fins` a part should hold, which is no promise. `hold` is how many times over the bed holds it at the worst moment; `risk` goes by that and by its height. The order of holds is surer than their size. `held_by_fins`: it stands on the feet of its fins too, and `hold` is without them"
                + (preset.bedMoves ? "" : ". This printer's bed stays still, so no shaking is counted"))
        }
        // One thing at a time when fins no longer fit: braces go with them.
        let next = [steps.next(v, tipping: preset.bedMoves ? tipping.risk : .none), steps.changed.isEmpty ? tipping.worst.flatMap { steps.next($0, after: v, bodies, r) } : nil].compactMap(\.self)
        if !next.isEmpty { out["next"] = .string(next.joined(separator: ". Then: ")) }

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

extension Report {
    /// A part that may fall over while it prints, or that only braces keep from it.
    private static func standing(_ part: TipVerdict.Part, _ r: Resolver) -> JSONValue {
        var o: [String: JSONValue] = [
            "bodies": .array(part.bodies.map { .string(r.name(of: $0)) }), "hold": .rounded(part.stance.hold, 2),
            "worst_at_height": .rounded(part.stance.height, 1), "bed_contact_mm2": .rounded(part.stance.contact, 0),
        ]
        if let height = part.stance.looseUntil { o["loose_until_height"] = .rounded(height, 1) }
        if let braces = part.braces {
            o["braced_by"] = .string(r.document.feature(braces.step)?.name ?? "a Supports step")
            o["hold_with_braces"] = .rounded(braces.hold, 1)
        } else if !part.fins.isEmpty {
            o["held_by_fins"] = .array(r.document.features.filter { part.fins.contains($0.id) }.map { .string($0.name) })
        } else {
            o["risk"] = .string(part.stance.risk == .likely ? "likely" : "possible")
        }
        return .object(o)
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
            let braced = report.bracing.filter { $0.braces != nil }.flatMap(\.bodies)
            guard report.fins == 0 && braced.isEmpty || fins != nil else {
                if bodies.contains(where: { b in braced.contains(b.ref) || report.regions.contains { $0.body == b.ref } }) { leftOut.append(f.name) }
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

    /// What to do about a part that may tip over, as the app offers it. Nil while supports are left out that
    /// the overhangs ask for already: with them it may well stand.
    @MainActor func next(_ part: TipVerdict.Part, after verdict: OverhangVerdict, _ bodies: [EvaluatedBody], _ r: Resolver) -> String? {
        guard !verdict.needsSupports || leftOut.isEmpty else { return nil }
        let what = part.bodies.first.map { "“\(r.name(of: $0))”" } ?? "the part"
        func name(_ step: UUID) -> String { "“\(r.document.feature(step)?.name ?? "Supports")”" }
        func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        /// On a printer whose bed stays still braces are up to the user.
        func calm(_ how: String) -> String {
            "\(what) may tip over, but \(r.document.printerPreset.braceReason ?? "braces are often not needed"). If the user wants them all the same: \(how)"
        }
        /// What braces can't do, in the app's words, with the tool for it where there is one.
        func otherwise(_ way: TipRemedy.WayOut) -> String {
            let tool = switch way {
            case .moveApart: " (`move_bodies`)"
            case .smoothen: " (`edit_feature`)"
            case .fewerFins: " (`lay_flat`, `faces`)"
            case .layDown, .largerBed: " (`lay_flat`)"
            }
            return "\(sentence(way.text))\(tool), or tell the user to turn on a brim in the slicer"
        }
        switch r.model.remedy(for: part, among: bodies, in: r.document) {
        case .show(let step): return "\(name(step)) holds \(what) upright but isn't checked along: show it, or name it in `bodies` too"
        case .switchOn(let step) where !r.document.printerPreset.bedMoves:
            return calm("`edit_feature` \(name(step)) with changes {\"kind\": {\"braces\": \"on\"}}")
        case .switchOn(let step):
            return "brace \(what), which may tip over: `edit_feature` \(name(step)) with changes {\"kind\": {\"braces\": \"on\"}}"
        case .refit(let step, let change):
            return "\(name(change)) came after \(name(step)), which looked at the parts as they were: delete \(name(step)) and add it again"
        case .raise(let step):
            return "the braces of \(name(step)) are too low to hold \(what): `edit_feature` it with changes {\"kind\": {\"braceHeight\": null}}"
        case .stuck(let step, let reason): return "\(name(step)) can't brace \(what): it \(reason.text). \(otherwise(TipRemedy.wayOut(for: reason)))"
        case .weak(let step, let way): return "the braces of \(name(step)) hold \(what) too little. \(otherwise(way))"
        // The step that the overhangs ask for looks after this too.
        case .add where verdict.needsSupports: return nil
        case .add where !r.document.printerPreset.bedMoves: return calm("a `supports` step with braces: \"on\"")
        case .add:
            let braces = part.stance.risk == .likely ? "it braces what is likely to tip over" : "with braces: \"on\""
            return "brace \(what), which may tip over: add a `supports` step, \(braces)"
        }
    }

    /// What to do about the overhangs, in the order the app offers it. Nil when nothing needs doing.
    /// - Parameter tipping: something may tip over too, which the same step looks after.
    func next(_ verdict: OverhangVerdict, tipping: Stance.Risk) -> String? {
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
        let braces = switch tipping {
        case .none: ""
        case .possible: " and braces: \"on\", as a part may tip over too"
        case .likely: ", which braces the part that is likely to tip over too"
        }
        return "turn the part, put a chamfer under it, or stand fins there with `supports`\(braces)"
    }
}
