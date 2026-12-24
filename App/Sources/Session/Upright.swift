import FilletCore
import FilletKernel
import Foundation
import simd

extension Supports {
    /// Braces: something thin with a wedge leaning on it from both sides.
    static let braceSymbol = "arrowtriangle.right.and.line.vertical.and.arrowtriangle.left"
}

/// How one part of the open Supports step stands while it prints, and what the step does about it.
struct UprightPart: Identifiable, Equatable {
    enum Outcome: Equatable {
        /// Braces are off, or not asked for: with only some faces picked, or on a printer whose bed stays still.
        case off
        /// It isn't likely to tip, and braces weren't asked for.
        case firm
        case braced(SupportsReport.Braces)
        /// By an earlier step, with its name.
        case bracedBy(String)
        /// It stands on the feet of its fins too, and that is enough.
        case heldByFins
        case impossible(SupportsReport.Bracing.Reason)
    }

    /// The first of its bodies.
    var id: BodyRef
    var bodies = 1
    /// Only when the step is about several parts.
    var name: String?
    /// The worst moment of its print without braces.
    var alone: Stance
    /// The same without its fins, when those make the difference.
    var bare: Stance?
    var outcome: Outcome
    /// What it holds with braces, of this step or an earlier one.
    var braced: Double?
    /// Someone typed that its braces are lower than Fillet would make them.
    var isLow = false
    /// What helps when its braces hold too little.
    var wayOut = TipRemedy.WayOut.layDown
    /// How to switch braces on for it: by themselves when they are needed, or because they are asked for.
    var fix = Supports.Braces.on

    /// Nothing to say about it, unless someone asks: it stands by itself, without braces.
    var isFirm: Bool { outcome == .firm && alone.risk == .none }
    /// Braces hold it as firmly as Fillet aims for.
    var isHeld: Bool {
        switch outcome {
        case .braced(let b): b.holdsWell
        case .bracedBy: true
        case .off, .firm, .heldByFins, .impossible: false
        }
    }
}

/// What the panel or the print check says about parts that may tip over.
struct UprightLine: Equatable, Identifiable {
    /// What helps, with one tap.
    enum Fix: Equatable {
        case braces(Supports.Braces)
        /// Leaving the height to Fillet, which makes them higher.
        case automaticHeight

        var title: String { self == .automaticHeight ? "Make higher" : "Add braces" }
    }
    var state: CheckRow.State
    var title: String
    var detail = ""
    var fix: Fix?
    var id: String { title + detail }
}

/// Keeping a part upright: how the open step's parts stand, and the way there from the print check.
extension DesignSession {
    /// How parts stand, for a step that doesn't look at that itself because its braces are off.
    struct Standing {
        struct Subject: Hashable {
            var revision: Int
            var hidden: Set<BodyRef>
        }
        var subject: Subject
        var verdict: TipVerdict
    }

    /// What to look at now; nil when the open step's own report says how the parts stand.
    var standingSubject: Standing.Subject? {
        guard editingSupports?.braces == .off, !isRecomputing else { return nil }
        return Standing.Subject(revision: modelRevision, hidden: hiddenBodies)
    }

    /// Brings `standing` up to date.
    func findStanding() async {
        guard let subject = standingSubject, standing?.subject != subject else { return }
        let model = model, bodies = printedBodies
        let verdict = await Task.detached(priority: .userInitiated) { model.tipVerdict(of: bodies) }.value
        guard !Task.isCancelled, standingSubject == subject else { return }
        standing = Standing(subject: subject, verdict: verdict)
    }

    /// The bodies that show, which are the ones that are printed.
    var printedBodies: [EvaluatedBody] { model.bodies.filter { !hiddenBodies.contains($0.ref) && model.meshes[$0.ref] != nil } }

    /// How the parts of the open Supports step stand, the least firm first. Nil until that is known, also
    /// after braces were switched on or off.
    var uprightParts: [UprightPart]? {
        guard let s = editingSupports, let id = editing?.feature, case .supports(let made)? = modelDocument.feature(id)?.kind,
              made.braces == s.braces, made.faces.isEmpty == s.faces.isEmpty
        else { return nil }
        func name(_ bodies: [BodyRef], ofSeveral: Bool) -> String? { ofSeveral ? bodies.first.flatMap { model.body($0)?.name } : nil }
        // With faces picked only what is asked for is made.
        func fix(_ alone: Stance) -> Supports.Braces { alone.risk == .likely && s.faces.isEmpty ? .automatic : .on }
        guard s.braces == .off else {
            guard let report = supportsReport(id) else { return nil }
            return report.bracing.compactMap { part in
                guard let first = part.bodies.first else { return nil }
                var found = UprightPart(id: first, bodies: part.bodies.count, name: name(part.bodies, ofSeveral: report.bracing.count > 1), alone: part.alone, outcome: .firm,
                                        isLow: part.isLow(in: s, using: model.parameters.evaluator), fix: fix(part.alone))
                switch part.outcome {
                case .firm: break
                case .heldByFins: found.outcome = .heldByFins
                case .unasked, .stillBed: found.outcome = .off
                case .impossible(let reason): found.outcome = .impossible(reason)
                case .braced(let braces):
                    (found.outcome, found.braced) = (.braced(braces), braces.hold)
                    if braces.hold < Stance.possible { found.wayOut = model.wayOut(ofWeakBracesOn: part.bodies) }
                case .bracedBefore(let step):
                    found.outcome = .bracedBy(document.feature(step)?.name ?? "an earlier step")
                    found.braced = supportsReport(step)?.bracing.first { !Set($0.bodies).isDisjoint(with: part.bodies) }?.braces?.hold
                }
                found.bare = part.withoutFins
                return found
            }
        }
        guard let standing, standing.subject.hidden == hiddenBodies else { return nil }
        // Only what the step is about.
        let scope = s.faces.isEmpty ? s.bodies : s.faces.map(\.body)
        let several = Set(scope).count != 1 && printedBodies.count { !$0.isSupport } > 1
        return (standing.verdict.open + standing.verdict.held).filter { scope.isEmpty || !Set($0.bodies).isDisjoint(with: scope) }.compactMap { part in
            guard let first = part.bodies.first else { return nil }
            let other = part.braces.flatMap { braces in braces.step == id ? nil : document.feature(braces.step).map { ($0.name, braces.hold) } }
            return UprightPart(id: first, bodies: part.bodies.count, name: name(part.bodies, ofSeveral: several), alone: part.stance,
                               outcome: other.map { .bracedBy($0.0) } ?? (part.braces == nil && !part.fins.isEmpty ? .heldByFins : .off),
                               braced: other?.1, fix: fix(part.stance))
        }
    }

    /// Switches braces on or off in the open step.
    func setBraces(_ braces: Supports.Braces) {
        updateEditing { feature in
            guard case .supports(var s) = feature.kind else { return }
            s.braces = braces
            feature.kind = .supports(s)
        }
    }

    /// Does what a line at the top of the panel offers.
    func apply(_ fix: UprightLine.Fix) {
        switch fix {
        case .braces(let braces): setBraces(braces)
        case .automaticHeight:
            updateEditing { feature in
                guard case .supports(var s) = feature.kind else { return }
                s.braceHeight = nil
                feature.kind = .supports(s)
            }
        }
    }

    // MARK: Exporting

    /// What an export can go without, by what there is.
    var supportsNoun: String {
        let made = supportsMade
        return made.braces == 0 ? "supports" : made.pieceNoun
    }

    /// What it means for the part to go without: one that braces or fins hold upright may fall then.
    var withoutSupportsNote: String {
        let made = supportsMade
        let braced = made.bracing.contains { $0.braces != nil && $0.alone.risk > .none }, onFins = made.bracing.contains { $0.outcome == .heldByFins }
        return braced || onFins ? "Without its \(braced ? "braces" : "fins") the part may tip over" : "The part goes without its supports"
    }

    /// What all the steps made, in one: hidden ones too, as an export goes without those.
    private var supportsMade: SupportsReport {
        model.bodies.filter(\.isSupport).compactMap { model.supports[$0.ref.feature] }.reduce(into: SupportsReport()) { all, report in
            all.fins += report.fins
            all.bracing += report.bracing
        }
    }

    // MARK: From the print check

    /// How the braces that hold the parts of the print check come off, of all their steps together.
    func bracesOff(_ verdict: TipVerdict) -> WaysOff {
        Set(verdict.held.compactMap { $0.braces?.step }).map(waysOff).filter(\.braced).reduce(into: WaysOff(oneSided: true)) { all, ways in
            all = WaysOff(tied: all.tied || ways.tied, loose: all.loose || ways.loose, braced: true, snaps: all.snaps || ways.snaps,
                          oneSided: all.oneSided && ways.oneSided)
        }
    }

    /// What to do about a part of the print check that may tip over.
    func remedy(for part: TipVerdict.Part) -> TipRemedy { model.remedy(for: part, among: printedBodies, in: document) }

    /// Opens the Supports step that can brace `part`, or a new one, with braces in it: Done keeps them.
    func brace(_ part: TipVerdict.Part) {
        // Likely to tip: then they come by themselves, and go when a change makes the part stand firmly.
        let braces: Supports.Braces = part.stance.risk == .likely ? .automatic : .on
        switch remedy(for: part) {
        case .switchOn(let step):
            // Its fins may be hidden: nobody means to print without what is made next.
            hiddenBodies.remove(BodyRef(step))
            beginEdit(step)
            // With faces picked only what is asked for is made.
            setBraces(editingSupports?.faces.isEmpty == false ? .on : braces)
        case .show(let step): hiddenBodies.remove(BodyRef(step))
        case .refit(let step, let change): refitSupports(step, after: change)
        case .raise(let step), .weak(let step, _), .stuck(let step, _): beginEdit(step)
        // Around whatever else may tip as well.
        case .add: startSupports(braces: braces)
        }
        // The panel starts with them, and the view shows all of them.
        if editingSupports != nil { openedForBraces = editing.map { ($0.feature, false) } }
    }

    /// The open step has only to do with keeping parts upright: no overhang needs fins, and something may tip.
    var isOnlyBracing: Bool {
        guard let s = editingSupports, s.faces.isEmpty else { return false }
        guard let report = supportsReport(editing?.feature) else { return openedForBraces != nil }
        return report.fins == 0 && report.needingFins == 0 && (report.braces > 0 || report.bracing.contains { $0.alone.risk > .none } || uprightParts?.lines.isEmpty == false)
    }

    /// What to start for a part that braces can't help. Nil when only another shape or the slicer's brim does.
    func wayOut(for part: TipVerdict.Part) -> (title: String, symbol: String, start: () -> Void)? {
        let way: TipRemedy.WayOut
        switch remedy(for: part) {
        case .stuck(_, let reason): way = TipRemedy.wayOut(for: reason)
        case .weak(_, let helps): way = helps
        case .add, .switchOn, .show, .refit, .raise: return nil
        }
        let isOnly = printedBodies.count { !$0.isSupport } == 1, name = isOnly ? "it" : part.bodies.first.flatMap { model.body($0)?.name } ?? "it"
        func layDown() -> (title: String, symbol: String, start: () -> Void)? {
            faceToLieOn(part).map { body, face in
                ("Lay \(name) down", "arrow.down.to.line", { [self] in
                    selection = [.face(body, face)]
                    startLayFlat()
                })
            }
        }
        switch way {
        case .moveApart:
            return ("Move \(name)", FeatureKind.move(Move(bodies: [])).symbol, { [self] in
                selection = part.bodies.map(Selection.body)
                startMove()
            })
        case .smoothen:
            let texture = document.activeFeatures.last { if case .texture(let t) = $0.kind { part.bodies.contains(t.body) } else { false } }
            return texture.map { step in (title: "Edit \(step.name)", symbol: step.kind.symbol, start: { [self] in beginEdit(step.id) }) }
        case .fewerFins, .largerBed, .layDown: return layDown()
        }
    }

    /// The largest flat side of a part that it can lie on: nothing of the part sticks out past it. Nil for one of
    /// several bodies, as laying one down would leave the others standing.
    private func faceToLieOn(_ part: TipVerdict.Part) -> (BodyRef, Int)? {
        guard part.bodies.count == 1, let body = part.bodies.first, let shape = model.body(body)?.shape, let mesh = model.meshes[body] else { return nil }
        let faces = shape.faceInfos.enumerated().filter { $0.element.surface == .plane && abs($0.element.normal.z) < 0.99 }
        return faces.sorted { $0.element.area > $1.element.area }.first { i, info in
            guard let plane = shape.facePlane(i) else { return false }
            let normal = info.normal.simd, level = simd_dot(plane.origin.simd, normal)
            return mesh.positions.allSatisfy { simd_dot(SIMD3<Double>($0), normal) < level + 0.05 }
        }.map { (body, $0.offset) }
    }
}

// MARK: - In words

extension WaysOff {
    /// One thing to do, or not to do, to take the braces off.
    struct Step: Hashable, Identifiable {
        /// In ``BraceDrawing`` too.
        enum Mark { case first, second, only, not }
        var mark: Mark
        var text: String
        var id: Mark { mark }
    }

    /// How the braces come off, in the order it goes; empty without braces. ``BraceDrawing`` shows it. Pulling the
    /// frame straight off takes about ten times the force (calculated), and is what everybody tries first.
    /// On which sides of the frame its thin spots are depends on the part, so the words don't say.
    var steps: [Step] {
        guard braced else { return [] }
        let first = tied || loose ? "Braces first. " : ""
        let push = "Hold the part close to a brace and push that brace sideways near its top until it cracks loose. After the last one, lift the frame away."
        return (snaps ? [Step(mark: .first, text: first + "Break the frame at its thin spots: push it outwards there, or twist a small screwdriver in the slit."),
                         Step(mark: .second, text: push)] : [Step(mark: .only, text: first + push)])
            + [Step(mark: .not, text: "Don't pull the frame straight off: it can break the part.")]
    }

    /// How the fins come off.
    var finHints: [(text: String, symbol: String)] {
        (tied ? [("Tall fins are tied together. Start with the outer one: pull its foot outward until its ties let go.", "arrow.left.to.line")] : [])
            + (loose ? [("After printing, rock \(tied ? "the other fins" : "each fin") sideways until \(tied ? "their" : "its") teeth let go.", "arrow.left.and.right")] : [])
    }
}

extension Stance.Risk {
    var title: String { self == .likely ? "Likely to tip over while it prints" : "May tip over while it prints" }
}

extension Stance {
    /// Why it may fall, in a line.
    var reason: String {
        func number(_ v: Double) -> String { "\(Int(v.rounded()))" }
        if let looseUntil {
            return isLeg ? "One leg stands loose up to \(number(looseUntil)) mm, without a brim"
                : "Stands loose until its fins reach it at \(number(looseUntil)) mm, without a brim"
        }
        return "\(number(height)) mm high on \(number(contact)) mm² of bed, without a brim"
    }
}

private extension SupportsReport.Braces {
    var said: String { count == 1 ? "1 brace" : "\(count) braces" }
    /// "40 mm high, 10.8 g".
    var size: String { "\(Int(height.rounded())) mm high, \(ExprField.format((grams() * 10).rounded() / 10)) g" }
}

private extension SupportsReport.Bracing.Reason {
    /// What is on the side of a part without braces, when they stand on the other.
    var otherSide: String {
        switch self {
        case .fins: "Fins stand on the other"
        case .noRoom: "Something else stands on the other"
        case .offBed: "The bed ends on the other"
        case .relief: "The texture is too deep on the other"
        case .noSide, .foot, .tooSmall, .failed: "They can't lean on the other"
        }
    }
}

extension TipRemedy {
    /// The same in the panel and in the print check: why braces don't help, and what does. Fillet makes no brim,
    /// so that is the slicer's.
    static func words(for reason: SupportsReport.Bracing.Reason) -> String { "It \(reason.text). \(instead(wayOut(for: reason)))" }

    static func words(forWeak way: WayOut) -> String {
        "\(way == .smoothen ? "Its texture keeps braces from holding enough" : "Its braces hold too little"). \(instead(way))"
    }

    private static func instead(_ way: WayOut) -> String { "\(way.text.sentence), or turn on a brim in your slicer" }

    static let tooLow = "Braces this low hold too little"
}

extension UprightPart {
    /// What to say about it at the top of the panel; nil when it stands firmly or braces hold it.
    var concern: UprightLine? {
        func detail(_ text: String) -> String { text.about(name) }
        switch outcome {
        case .off, .firm:
            guard alone.risk > .none else { return nil }
            return UprightLine(state: alone.risk == .likely ? .warn : .info, title: alone.risk.title, detail: detail(alone.reason), fix: .braces(fix))
        case .impossible(let reason):
            guard alone.risk > .none else { return UprightLine(state: .info, title: "No braces", detail: detail("It \(reason.text)")) }
            return UprightLine(state: .warn, title: alone.risk.title, detail: detail(isLow ? TipRemedy.tooLow : TipRemedy.words(for: reason)),
                               fix: isLow ? .automaticHeight : nil)
        case .braced(let b) where b.hold < Stance.possible:
            return UprightLine(state: .warn, title: TipVerdict.stillTips, detail: detail(isLow ? TipRemedy.tooLow : TipRemedy.words(forWeak: wayOut)),
                               fix: isLow ? .automaticHeight : nil)
        case .braced(let b) where !isHeld:
            // Past the mark, but not by much.
            let advice = isLow ? "Higher ones hold it better" : "They hold less firmly than Fillet aims for, so turn on a brim in your slicer too"
            return UprightLine(state: .warn, title: "Fillet added \(b.said)" + (b.isOneSided ? ", on one side" : ""),
                               detail: detail([b.oneSidedBy?.otherSide, advice, b.size].compactMap(\.self).joined(separator: ". ")), fix: isLow ? .automaticHeight : nil)
        case .braced, .bracedBy, .heldByFins: return nil
        }
    }
}

extension [UprightPart] {
    /// What the top of the panel says about them: first what may still tip, then what braces do. Nothing
    /// about parts that stand by themselves.
    var lines: [UprightLine] {
        let concerns = compactMap(\.concern)
        var lines = Array<UprightLine>(concerns.prefix(3))
        if concerns.count > 3 { lines.append(UprightLine(state: .warn, title: "And \(concerns.count - 3) more like that")) }
        let made = compactMap { part -> (braces: SupportsReport.Braces, risk: Stance.Risk, bodies: Int)? in
            if case .braced(let b) = part.outcome, part.isHeld { (b, part.alone.risk, part.bodies) } else { nil }
        }
        if !made.isEmpty {
            var all = made[0].braces
            for other in made.dropFirst() {
                all.count += other.braces.count
                all.volume += other.braces.volume
                all.height = Swift.max(all.height, other.braces.height)
            }
            // Who made them and why: nobody asked for them when they came by themselves.
            let risk = made.map(\.risk).max() ?? .none, risky = made.filter { $0.risk == risk }
            // Several bodies can be one part, or parts so near each other that they share a frame.
            let what = risky.contains { $0.bodies > 1 } ? "parts" : risky.count > 1 ? "\(risky.count) parts" : made.count > 1 ? "one of the parts" : "it"
            let why = switch risk {
            case .likely: "Without them \(what) would likely tip over"
            case .possible: "Without them \(what) may tip over"
            case .none: "As asked: \(made.count > 1 ? "the parts stand" : "it stands") firmly without them too"
            }
            let sides = made.allSatisfy(\.braces.isOneSided) ? ", on one side" : ""
            let other = made.count == 1 ? made[0].braces.oneSidedBy.map { ". \($0.otherSide)" } ?? "" : ""
            lines.append(UprightLine(state: .ok, title: "Fillet added \(all.said)\(sides)", detail: "\(why)\(other). \(all.size)"))
        }
        for name in Set(compactMap { if case .bracedBy(let name) = $0.outcome { name } else { nil } }).sorted() {
            lines.append(UprightLine(state: .ok, title: "Braced already", detail: "By \(name)"))
        }
        let onFins = count { $0.outcome == .heldByFins }
        if onFins > 0 {
            lines.append(UprightLine(state: .ok, title: onFins == 1 ? "Its fins should hold it upright" : "Fins should hold \(onFins) parts upright",
                                     detail: "Without them \(onFins == 1 ? "it" : "they") would likely tip over"))
        }
        return lines
    }
}

extension TipVerdict {
    static let stillTips = "May still tip over while it prints"

    /// The print check's line; nil when every part stands firmly by itself.
    /// - Parameter name: what to call a part, when there are others.
    func line(name: (Part) -> String?, step: (UUID) -> String?, remedy: (Part) -> TipRemedy) -> UprightLine? {
        guard let worst else {
            func names(_ steps: Set<UUID>) -> String { steps.compactMap(step).sorted().formatted(.list(type: .and)) }
            let braced = Set(held.compactMap { $0.braces?.step }), onFins = held.filter { $0.braces == nil && !$0.fins.isEmpty }
            guard !held.isEmpty else { return nil }
            let how = braced.isEmpty ? "Held by the fins of \(names(onFins.reduce(into: []) { $0.formUnion($1.fins) }))"
                : "Braced by \(names(braced))" + (onFins.isEmpty ? "" : ". Fins hold the rest")
            // Not that it does: it is calculated, and nobody has printed these braces.
            let isTight = held.contains { $0.braces != nil && !$0.isHeldWell }
            return UprightLine(state: isTight ? .info : .ok, title: "Should stay upright", detail: how + (isTight ? ". Turn on a brim in your slicer too" : ""))
        }
        let count = open.count { $0.stance.risk == risk }, remedy = remedy(worst)
        let isWeak = switch remedy {
        case .weak, .raise: true
        case .stuck, .refit, .show, .switchOn, .add: false
        }
        let title = count == 1 ? isWeak ? Self.stillTips : risk.title : "\(count) parts \(risk == .likely ? "are likely to" : "may") tip over while they print"
        let why = switch remedy {
        // About the step, and not about the part.
        case .refit(let old, let change): "\(step(old) ?? "Supports") was made before \(step(change) ?? "the last change")"
        case .raise: TipRemedy.tooLow.about(name(worst))
        case .stuck(_, let reason): TipRemedy.words(for: reason).about(name(worst))
        case .weak(_, let way): TipRemedy.words(forWeak: way).about(name(worst))
        case .show, .switchOn, .add: worst.stance.reason.about(name(worst))
        }
        return UprightLine(state: risk == .likely ? .warn : .info, title: title, detail: why)
    }
}

private extension String {
    /// "It is too low", or with a name "Body 2: it is too low".
    func about(_ name: String?) -> String { name.map { "\($0): " + prefix(1).lowercased() + dropFirst() } ?? self }
}
