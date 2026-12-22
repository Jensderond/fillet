import FilletKernel
import Foundation

/// What a ``Supports`` step found and made, for the inspector and the agent tool.
/// What the user should check is in ``EvaluatedModel/stepWarnings``, like any step's.
public struct SupportsReport: Hashable, Sendable {
    /// Fins standing under the overhangs.
    public var fins = 0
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

    /// The overhangs that got no fins although they need them.
    public var unsupported: [Region] {
        regions.filter { if case .leftOut(let reason) = $0.outcome { !reason.printsWithout } else { false } }
    }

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

        /// Whether it prints well without fins, so leaving it out costs nothing.
        public var printsWithout: Bool {
            switch self {
            case .lip, .bridge: true
            case .tooLow, .noRoom: false
            }
        }

        /// In words, after the overhang it is about: "reaches out too little to need fins".
        public var text: String {
            switch self {
            case .lip: "reaches out too little to need fins"
            case .bridge: "is narrow enough to bridge"
            case .tooLow: "is too close to what is below it"
            case .noRoom: "leaves no room for a fin"
            }
        }
    }
}
