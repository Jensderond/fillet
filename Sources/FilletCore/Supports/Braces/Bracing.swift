import FilletKernel
import Foundation

extension SupportsReport {
    /// A part that stands on the bed by itself: how firmly, and the braces a step made for it.
    public struct Bracing: Hashable, Sendable {
        /// Its bodies: ones that touch or overlap are one part. Parts so near each other that their braces would
        /// meet share one frame, and are here together.
        public var bodies: [BodyRef]
        /// The worst moment of its print without braces. Fins that hold on to it with their teeth count from
        /// where they reach it.
        public var alone: Stance
        /// The same without its fins, when those are what keeps it from being likely to tip.
        public var withoutFins: Stance?
        /// Its height in mm.
        public var height: Double
        public var outcome: Outcome

        public init(bodies: [BodyRef], alone: Stance, height: Double, outcome: Outcome) {
            self.bodies = bodies; self.alone = alone; self.height = height; self.outcome = outcome
        }

        /// The braces the step made for it, if any.
        public var braces: Braces? { if case .braced(let braces) = outcome { braces } else { nil } }
    }
}

extension SupportsReport.Bracing {
    public typealias Braces = SupportsReport.Braces

    public enum Outcome: Hashable, Sendable {
        case braced(Braces)
        /// It isn't likely to tip, and braces weren't asked for, or only for the other parts of the step, which may.
        case firm
        /// It would be likely to tip, but its fins hold it: it stands on their feet too (``withoutFins``).
        case heldByFins
        /// It is likely to tip, but the step picks faces and has `automatic` braces: someone who picks says
        /// what to hold up, and gets no frame around the part for it.
        case unasked
        /// On a bed that moves back and forth it would get braces, but this printer's stays still, and there `automatic`
        /// makes none. Nobody has tested whether a part like this stands by itself then: it still may tip.
        case stillBed
        /// An earlier Supports step braces it already.
        case bracedBefore(step: UUID)
        case impossible(Reason)
    }

    /// Why a part has no braces that needs them.
    public enum Reason: String, Error, Hashable, Sendable, CaseIterable {
        /// Nothing upright to lean on halfway up.
        case noSide
        /// It has one, but its own foot reaches out so far that a brace can't get to it.
        case foot
        /// Another part stands in the way.
        case noRoom
        /// Fins of the step stand in the way.
        case fins
        /// A texture on its sides stands out or goes in too far for a tooth to reach through.
        case relief
        /// Together with them everything would be bigger than the printer's bed. Where it stands on that doesn't
        /// matter: the slicer puts it in the middle.
        case offBed
        /// Its foot is so small that it stays likely to tip with them, like a ball on a thin stem: they can't touch
        /// it low enough, or only bend along.
        case tooSmall
        /// Fillet couldn't make a sound frame around its shape.
        case failed

        /// How far a texture may stand out, and how deep its hollows may be, for the teeth of a brace to reach
        /// through, in mm.
        public static let mostRelief = 0.6, deepestHollow = 1.0

        /// In words, after what it is about: "has no upright side for a brace to lean on".
        public var text: String {
            switch self {
            case .noSide: "has no upright side high enough for a brace to lean on"
            case .foot: "stands on a foot that reaches out too far for a brace to get to its side"
            case .noRoom: "has something beside it where braces would stand"
            case .fins: "has fins where braces would stand"
            case .relief: "has a texture too deep for the teeth of braces to reach through"
            case .offBed: "leaves no room for braces on the printer's bed"
            case .tooSmall: "stands on too small a foot for braces to help enough"
            case .failed: "has a shape that Fillet couldn't fit braces around"
            }
        }
    }
}

extension SupportsReport {
    /// The braces around one part: a frame that comes off side by side.
    public struct Braces: Hashable, Sendable {
        /// How many plates.
        public var count: Int
        /// How high they reach, in mm.
        public var height: Double
        /// How far out from the part they stand on the bed, in mm.
        public var foot: Double
        /// Contact points with the part.
        public var teeth: Int
        /// The least it holds with these braces at any moment, as ``Stance/hold`` counts it. The thin necks
        /// between its sides aren't counted.
        public var hold: Double
        /// What they hold the bed with, in mm².
        public var contact: Double
        /// In mm³.
        public var volume: Double
        /// The way each side of the frame comes off, away from the part: degrees from the X axis, 0 up to
        /// 360. Mostly two; four around a slim part, one when there was only room on one side.
        public var directions: [Double]
        /// Indices in ``SupportsReport/pieces``: mostly one, but where there was no room to tie the sides of
        /// the frame together each of them is a piece.
        public var pieces: Range<Int>
        /// The faces they touch, as indices on the bodies as the step found them.
        public var faces: [BodyRef: Set<Int>]

        public func grams(_ material: Material = .pla) -> Double { volume / 1000 * material.density }
        public var isOneSided: Bool { directions.count == 1 }
        /// Why there are none on the other side, when they stand on one side only.
        public var oneSidedBy: Reason?
        /// How high someone wanted them, when that was typed. They get no higher than the part, or than where it has
        /// a side to lean on (``height``).
        public var typedHeight: Double?

        public typealias Reason = SupportsReport.Bracing.Reason
    }
}

extension SupportsReport.Braces {
    init(_ plan: BracePlanner.Plan, volume: Double, pieces: Range<Int>, faces: [BodyRef: Set<Int>]) {
        let frame = plan.frame, braces = frame.braces
        count = braces.count
        height = frame.height
        foot = braces.reduce(0) { max($0, $1.foot - $1.from) }
        teeth = braces.reduce(0) { $0 + $1.teeth.count }
        hold = plan.hold
        oneSidedBy = plan.oneSidedBy
        contact = frame.contact
        self.volume = volume
        directions = frame.sides.map { ((atan2($0.way.y, $0.way.x) * 180 / .pi * 10).rounded() / 10 + 360).truncatingRemainder(dividingBy: 360) }
        self.pieces = pieces
        self.faces = faces
    }
}
