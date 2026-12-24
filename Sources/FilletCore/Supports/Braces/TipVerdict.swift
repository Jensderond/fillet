import FilletKernel
import Foundation
import Synchronization

/// What there is to say about a design falling over while it prints, the same in the app's print check and
/// in `check_print`. Calculated without a brim: Fillet can't see how the slicer is set.
public struct TipVerdict: Hashable, Sendable {
    /// A part that doesn't stand firmly by itself.
    public struct Part: Hashable, Sendable {
        /// Its bodies: ones that touch are one part.
        public var bodies: [BodyRef]
        /// The worst moment of its print without braces. Without its fins too, when those are what holds it.
        public var stance: Stance
        /// In mm.
        public var height: Double
        /// The Supports step that braces it, and what it holds with them.
        public var braces: (step: UUID, hold: Double)? { step.map { ($0, hold) } }
        /// The Supports steps whose fins hold it, when those are enough: it stands on their feet too.
        public var fins: Set<UUID> = []

        fileprivate var step: UUID?
        fileprivate var hold = 0.0
    }

    /// The parts that may fall over, the least firm first.
    public var open: [Part] = []
    /// The parts that would, if braces or fins didn't hold them.
    public var held: [Part] = []

    /// How likely it is that something falls over as the design is now.
    public var risk: Stance.Risk { open.map(\.stance.risk).max() ?? .none }
}

extension EvaluatedModel {
    /// Whether `bodies`, the ones that are printed, stay standing while they print. Braces and fins count when
    /// their body is among them and what they hold is still as they were made for.
    public func tipVerdict(of bodies: [EvaluatedBody]) -> TipVerdict {
        let parts = bodies.filter { !$0.isSupport }, all = parts.map { meshes[$0.ref] ?? .empty }
        var verdict = TipVerdict()
        let followed = StandingCache.shared.parts(of: parts, all), bare = followed.map { $0.onBed(thatMoves: bedMoves) }
        guard bare.contains(where: { $0.worst.risk > .none }) else { return verdict }
        let printed = supports.filter { step, _ in bodies.contains { $0.ref == BodyRef(step) } }.sorted { $0.key.uuidString < $1.key.uuidString }
        let fins = printed.filter { step, report in report.regions.allSatisfy { $0.pieces.isEmpty || isCurrent($0.body, for: step) } }
        let props = fins.flatMap { $0.value.pieces.compactMap(\.prop) }
        let standing = props.isEmpty ? bare
            : StandingPart.judged(StandingCache.shared.parts(of: parts, all, on: props), without: followed).map { $0.onBed(thatMoves: bedMoves) }
        for alone in bare where alone.worst.risk > .none {
            guard let part = standing.first(where: { $0.bodies.isSuperset(of: alone.bodies) }) else { continue }
            let own = alone.bodies.sorted().map { parts[$0].ref }
            var found = TipVerdict.Part(bodies: own, stance: part.worst, height: alone.height)
            for (step, report) in printed {
                for bracing in report.bracing {
                    guard let braces = bracing.braces, Set(bracing.bodies).isSuperset(of: own), braces.hold > found.hold,
                          own.allSatisfy({ isCurrent($0, for: step) }) else { continue }
                    (found.step, found.hold) = (step, braces.hold)
                }
            }
            if part.worst.risk == .none {
                found.stance = alone.worst
                found.fins = Set(fins.filter { $0.value.regions.contains { !$0.pieces.isEmpty && own.contains($0.body) } }.map(\.key))
            }
            if part.worst.risk == .none || found.hold >= Stance.possible { verdict.held.append(found) } else { verdict.open.append(found) }
        }
        if !bedMoves { verdict.open.sort { $0.stance.isWorse(than: $1.stance) } }
        return verdict
    }
}

/// How the parts stood the last times somebody asked: the app checks after every change, and most
/// changes leave most designs' bodies as they were.
private final class StandingCache: Sendable {
    static let shared = StandingCache()

    private let known = Mutex<[(shapes: [Shape], textures: [[BodyTexture]], props: [StandingPart.Prop], parts: [StandingPart])]>([])
    private static let kept = 8

    func parts(of bodies: [EvaluatedBody], _ meshes: [Mesh], on props: [StandingPart.Prop] = []) -> [StandingPart] {
        // A texture is in the mesh and not in the shape.
        let shapes = bodies.map(\.shape), textures = bodies.map(\.textures)
        if let found = known.withLock({ known in known.first { $0.props == props && $0.textures == textures && $0.shapes.elementsEqual(shapes, by: ===) }?.parts }) { return found }
        let parts = StandingPart.parts(of: meshes, on: props)
        known.withLock { known in
            known.append((shapes, textures, props, parts))
            known.removeFirst(max(known.count - Self.kept, 0))
        }
        return parts
    }
}
