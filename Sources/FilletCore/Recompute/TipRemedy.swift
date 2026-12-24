import FilletKernel
import Foundation

/// What can keep a part upright that may tip over while it prints: the way out that the app's print check
/// has a button for and `check_print` puts in words.
public enum TipRemedy: Hashable, Sendable {
    /// This step braces it, or holds it with its fins, but they aren't printed along.
    case show(step: UUID)
    /// This step looks after the part without braces: switch them on there.
    case switchOn(step: UUID)
    /// This step looked at the part before the step `after` moved or changed something on the bed: put it
    /// behind that one, and it looks again.
    case refit(step: UUID, after: UUID)
    /// Someone typed how high this step's braces are, and lower ones than Fillet's own hold too little.
    case raise(step: UUID)
    /// This step made braces, and they don't hold enough.
    case weak(step: UUID, WayOut)
    /// This step couldn't make any. What helps then is a ``WayOut`` too.
    case stuck(step: UUID, SupportsReport.Bracing.Reason)
    /// No step can: add one.
    case add
}

extension TipRemedy {
    /// What to do about a part that braces can't help, the same in the app and in `check_print`. Fillet has no
    /// brim, so that comes last, as something of the slicer's.
    public enum WayOut: Hashable, Sendable {
        /// Something stands beside it.
        case moveApart
        /// With braces it is larger than the printer's bed.
        case largerBed
        /// A texture keeps the teeth away.
        case smoothen
        /// The step's own fins stand where braces would.
        case fewerFins
        /// It isn't about where it stands, but about its shape.
        case layDown

        /// As something to do: "move the parts further apart".
        public var text: String {
            switch self {
            case .moveApart: "move the parts further apart"
            case .largerBed: "lay it down or choose a printer with a larger bed"
            case .smoothen: "leave the texture off the lower half, or let it stand out less than \(Expr(SupportsReport.Bracing.Reason.mostRelief)) mm"
            case .fewerFins: "lay it down or hold up fewer overhangs there"
            case .layDown: "give it a wider foot or lay it down"
            }
        }
    }

    /// The way out when a step can't brace a part for this reason.
    public static func wayOut(for reason: SupportsReport.Bracing.Reason) -> WayOut {
        switch reason {
        case .noRoom: .moveApart
        case .offBed: .largerBed
        case .relief: .smoothen
        case .fins: .fewerFins
        case .noSide, .foot, .tooSmall, .failed: .layDown
        }
    }
}

extension PrinterPreset {
    /// Why something that may tip gets braces by itself on this printer, or doesn't: the same in the app and for
    /// agents. A bed that moves back and forth shakes a print the most. It doesn't say that nothing falls on one
    /// that stays still, as nobody tested that. Nil for a printer Fillet doesn't know.
    public var braceReason: String? {
        guard id != Self.customID else { return nil }
        return bedMoves ? "this printer's bed moves back and forth" : "this printer's bed stays still, so braces are often not needed"
    }
}

extension SupportsReport.Bracing {
    /// Someone typed that its braces are lower than Fillet would make them, and higher ones hold more. Also when they
    /// would hold so little that there are none, for which the part's foot gets the blame.
    public func isLow(in step: Supports, using ev: Evaluator) -> Bool {
        guard let typed = step.braceHeight.flatMap({ try? ev.length($0) }), typed < height * Supports.automaticBraceReach - 1 else { return false }
        switch outcome {
        case .braced, .impossible(.tooSmall): return true
        case .firm, .heldByFins, .unasked, .stillBed, .bracedBefore, .impossible: return false
        }
    }
}

extension SupportsReport.Braces {
    /// They hold as much as Fillet aims for, which they can on one side of a part too.
    public var holdsWell: Bool { hold >= BraceForm.aim }
}

extension TipVerdict.Part {
    /// Braces hold it, as much as Fillet aims for.
    public var isHeldWell: Bool { braces.map { $0.hold >= BraceForm.aim } ?? false }
}

extension TipVerdict {
    /// The part to do something about first: of the ones most likely to fall over the least firm.
    public var worst: Part? { open.first { $0.stance.risk == risk } }
}

extension EvaluatedModel {
    /// What to do about a part in the ``TipVerdict/open`` of `bodies`.
    public func remedy(for part: TipVerdict.Part, among bodies: [EvaluatedBody], in document: Document) -> TipRemedy {
        let own = Set(part.bodies)
        /// The last step after the one at `at` that did something to what is printed, when that one can go behind it.
        func change(after at: Int) -> UUID? {
            let last = bodies.filter { !$0.isSupport }.compactMap { document.index(of: $0.lastFeature) }.max() ?? at
            return last > at && document.canMoveFeature(document.features[at].id, to: last) ? document.features[last].id : nil
        }
        var free: [(step: UUID, isPicked: Bool)] = []
        for feature in document.activeFeatures {
            guard case .supports(let s) = feature.kind, let report = supports[feature.id], let at = document.index(of: feature.id) else { continue }
            let scope = s.faces.isEmpty ? s.bodies : s.faces.map(\.body)
            guard scope.isEmpty || !own.isDisjoint(with: scope) else { continue }
            if let bracing = report.bracing.first(where: { !own.isDisjoint(with: $0.bodies) }) {
                let fits = own.allSatisfy { isCurrent($0, for: feature.id) }, isPrinted = bodies.contains { $0.ref == BodyRef(feature.id) }
                switch bracing.outcome {
                case .braced where fits && !isPrinted, .heldByFins where fits && !isPrinted: return .show(step: feature.id)
                case .braced where fits && bracing.isLow(in: s, using: parameters.evaluator), .impossible where bracing.isLow(in: s, using: parameters.evaluator):
                    return .raise(step: feature.id)
                case .braced where fits, .impossible:
                    // Whatever kept braces away may be gone.
                    if let change = change(after: at) { return .refit(step: feature.id, after: change) }
                    if case .impossible(let reason) = bracing.outcome { return .stuck(step: feature.id, reason) }
                    return .weak(step: feature.id, wayOut(ofWeakBracesOn: bracing.bodies))
                case .firm, .unasked, .stillBed, .heldByFins: break
                case .braced, .bracedBefore: continue
                }
            }
            // Braces only fit the part as it is at the step's place in the timeline.
            guard own.allSatisfy({ ref in body(ref).flatMap { document.index(of: $0.lastFeature) }.map { $0 < at } == true }) else { continue }
            free.append((feature.id, !s.faces.isEmpty))
        }
        // One about whole parts before one that was made for a few picked faces.
        return (free.last { !$0.isPicked } ?? free.last).map { .switchOn(step: $0.step) } ?? .add
    }

    /// What to do when braces hold these bodies too little. With a deep texture on the widest sides they only
    /// stand where there is none.
    public func wayOut(ofWeakBracesOn bodies: [BodyRef]) -> TipRemedy.WayOut {
        let reliefs = bodies.compactMap(body).flatMap(\.textures).compactMap { TextureCatalog.make($0.pattern, $0.values).map { Relief($0) } }
        let isDeep = reliefs.contains { $0.out >= SupportsReport.Bracing.Reason.mostRelief || $0.sunk > SupportsReport.Bracing.Reason.deepestHollow }
        return isDeep ? .smoothen : .layDown
    }
}
