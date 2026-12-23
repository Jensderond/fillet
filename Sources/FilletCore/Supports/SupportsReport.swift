import FilletKernel
import Foundation

/// What a ``Supports`` step found and made, for the inspector and the agent tool.
/// What the user should check is in ``EvaluatedModel/stepWarnings``, like any step's.
public struct SupportsReport: Hashable, Sendable {
    /// Fins standing under the overhangs.
    public var fins = 0
    /// The pieces they come off in: fins too thin to stand alone are tied together in groups. In the
    /// order of the solids of the fins' body.
    public var pieces: [Piece] = []
    /// How stiff the weakest piece is: the force in N that moves its top 1 mm aside. Nil without fins.
    public var stiffness: Double?
    /// How firmly the weakest piece stands: the knock against its top it can take, as a multiple of the
    /// 0.3 N a nozzle gives. Below 1 it would come loose while it prints. Nil without fins.
    public var hold: Double?
    /// Contact points between the fins and the overhangs they carry.
    public var teeth = 0
    /// Contact points under fins that stand on the part instead of on the bed.
    public var footTeeth = 0
    /// Height of the tallest fin in mm; 0 without fins.
    public var tallest = 0.0
    /// Every overhang found, also the ones left out.
    public var regions: [Region] = []
    /// The directions the fins run in, each once, ascending: degrees from the X axis, below 180.
    /// Under a round overhang they stand in a star, in many.
    public var directions: [Double] = []
    /// The narrowest and widest foot in mm; nil without feet.
    public var footWidths: ClosedRange<Double>?
    /// Degrees from vertical past which it looked for overhangs.
    public var angle = 0.0
    /// The bodies it looked at all over; empty when it only looked at picked faces.
    public var checked: [BodyRef] = []

    public init(fins: Int = 0, teeth: Int = 0, footTeeth: Int = 0, tallest: Double = 0, regions: [Region] = []) {
        self.fins = fins; self.teeth = teeth; self.footTeeth = footTeeth; self.tallest = tallest; self.regions = regions
    }

    /// Places on overhangs with fins that have none themselves although they need one.
    public var bareSpots: [BareSpot] = []

    /// A place on an overhang where a fin is missing.
    public struct BareSpot: Hashable, Sendable {
        public enum Reason: Hashable, Sendable {
            /// A fin there couldn't stand while it prints.
            case unsteady
            /// It couldn't come out of the part.
            case stuck
            /// A corner of the outline without room for a fin near it.
            case noRoom
            /// Farther from the fins than its first layer can bridge.
            case tooFar
        }

        /// On the overhang's surface.
        public var point: Vec3
        public var reason: Reason

        public init(point: Vec3, reason: Reason) { self.point = point; self.reason = reason }
    }

    /// Whether a knock can tip the weakest piece over: only when someone set feet too narrow for it.
    public var tipsOver: Bool { hold.map { $0 < 0.995 } ?? false }
    /// Whether the weakest piece sways under the nozzle.
    public var sways: Bool { stiffness.map { $0 < SupportPlanner.leastStiffness * 0.995 } ?? false }

    /// The overhangs that got no fins although they need them.
    public var unsupported: [Region] {
        regions.filter { if case .leftOut(let reason) = $0.outcome { !reason.printsWithout } else { false } }
    }

    /// What needs fins and has none near enough, in mm²: overhangs without and bare bits of the others.
    public var openArea: Double { unsupported.reduce(0) { $0 + $1.area } + regions.reduce(0) { $0 + $1.bareArea } }

    /// Fins that come off together: one solid of the fins' body.
    public struct Piece: Hashable, Sendable {
        /// Its faces, as indices on the fins' body as the step made it.
        public var faces: Range<Int>
        /// How many fins it has.
        public var fins: Int
        /// In mm³.
        public var volume: Double
        /// Height of its tallest fin in mm.
        public var height: Double

        public init(faces: Range<Int>, fins: Int, volume: Double, height: Double) {
            self.faces = faces; self.fins = fins; self.volume = volume; self.height = height
        }
    }

    /// Volume of all fins together, in mm³.
    public var volume: Double { pieces.reduce(0) { $0 + $1.volume } }

    /// The piece a face of the fins' body belongs to, as an index in ``pieces``.
    public func piece(ofFace face: Int) -> Int? { pieces.firstIndex { $0.faces.contains(face) } }

    /// The overhangs a piece holds up, as indices in ``regions``: more than one where a fin leans on
    /// one of another overhang, or where an overhang runs over several bodies.
    public func regions(heldBy piece: Int) -> [Int] { regions.indices.filter { regions[$0].pieces.contains(piece) } }

    /// One overhang: a connected stretch of a body's surface that leans out too far, over as many
    /// faces as it runs on.
    public struct Region: Hashable, Sendable {
        public var body: BodyRef
        /// Its faces, as indices on the body as the step found it, ascending.
        public var faces: [Int]
        /// In mm², measured along the surface.
        public var area: Double
        /// The middle of the surface.
        public var center: Vec3
        /// Height of its lowest point, in mm.
        public var lowest: Double
        public var outcome: Outcome
        /// What of its area hangs free although it has fins, in mm²: too far from any for its first layer.
        public var bareArea = 0.0
        /// The pieces that hold it up, as indices in ``SupportsReport/pieces``.
        public var pieces: [Int] = []

        public init(body: BodyRef, faces: [Int], area: Double, center: Vec3, lowest: Double, outcome: Outcome) {
            self.body = body; self.faces = faces; self.area = area; self.center = center; self.lowest = lowest
            self.outcome = outcome
        }
    }

    public enum Outcome: Hashable, Sendable {
        case carried(fins: Int)
        case leftOut(LeftOut)
    }

    /// Why an overhang got no fins.
    public enum LeftOut: String, Hashable, Sendable, CaseIterable {
        /// It reaches out so little that it prints in the air.
        case lip
        /// It spans so little between supported sides that the slicer bridges it, like the top of a
        /// small sideways hole.
        case bridge
        /// Too close to what is below it for a fin to stand there.
        case tooLow
        /// The walls around it leave no room for a fin.
        case noRoom
        /// Rounded up from the bed or from the part, in steps so small that its layers carry each other.
        case gradual
        /// There is only room for a fin too thin for its height: it would sway under the nozzle.
        case unsteady
        /// Inside a hollow without a way out for the fins.
        case enclosed

        /// Whether it prints well without fins, so leaving it out costs nothing.
        public var printsWithout: Bool {
            switch self {
            case .lip, .bridge, .gradual: true
            case .tooLow, .noRoom, .unsteady, .enclosed: false
            }
        }

        /// In words, after the overhang it is about: "reaches out too little to need fins".
        public var text: String {
            switch self {
            case .lip: "reaches out too little to need fins"
            case .bridge: "is narrow enough to bridge"
            case .tooLow: "is too close to what is below it"
            case .noRoom: "leaves no room for a fin"
            case .gradual: "grows out in steps small enough to print"
            case .unsteady: "only has room for a fin too thin to stand"
            case .enclosed: "is in a hollow that fins can't come out of"
            }
        }
    }
}
