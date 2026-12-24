import Foundation
import simd

/// How firmly something stands on the bed at the worst moment of its print, calculated without a brim.
///
/// The nozzle catches on the top layer and the bed throws the part about; the plastic stuck to the bed has
/// to take that. It is PrusaSlicer's model for finding what comes loose (`SupportSpotsGenerator`) with its
/// numbers for PLA. The order it puts parts in can be trusted, its scale less: the limits below come from
/// parts that are known to fall or to print. See docs/snap-off-supports.md.
public struct Stance: Hashable, Sendable {
    /// How many times over the bed holds it.
    public var hold: Double
    /// How high the print is by then, in mm above the bed.
    public var height: Double
    /// The way it falls, in degrees from the X axis, 0 up to 360.
    public var direction: Double
    /// What it stands on by then, in mm².
    public var contact: Double
    /// The middle of that, on the bed.
    public var middle: SIMD2<Double>
    /// It stands loose until it meets the rest of the part, or fins that reach it, at this height. Nil when it is
    /// the finished part.
    public var looseUntil: Double?
    /// It is one of several pieces that stand on the bed and meet higher up, like a leg of an arch. False when it is
    /// all of the part that stands there, also while its fins don't reach it yet.
    public var isLeg = false
    /// Without its fins it would be likely to tip, and with them it holds less than ``enoughOnFins``.
    var needsFins = false
    /// What it would hold at that moment if the bed stayed still.
    var calm = 0.0
    /// The bed stays still, and this is how likely it is to tip on one that moves back and forth.
    var shaken: Risk?

    public enum Risk: Int, Hashable, Sendable, Comparable {
        case none, possible, likely
        public static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
    }

    /// By how firmly it stands and how high it is by then: what is low hardly sways, and people print pins and
    /// standoffs that hold no more than this every day.
    public var risk: Risk {
        let own = needsFins ? max(bareRisk, .possible) : bareRisk
        // All that is known to fall or to stand did so on a bed that moves. What would fall there may do so here.
        return shaken.map { $0 == .likely ? .possible : min(own, .possible) } ?? own
    }

    /// `automatic` braces it when the bed moves: it is likely to tip then, or only fins that hold too little keep it from that.
    var isUnsafe: Bool { (shaken ?? risk) == .likely || needsFins }

    private var bareRisk: Risk {
        if height >= Self.high - 1e-6 { return hold < Self.likely ? .likely : hold < Self.possible ? .possible : .none }
        return height >= Self.low - 1e-6 && hold < Self.likely ? .possible : .none
    }

    func isWorse(than other: Stance) -> Bool { (other.risk, other.shaken ?? .none, hold) < (risk, shaken ?? .none, other.hold) }

    /// Below this nearly everything needs a brim or something to lean on, below `possible` it may.
    public static let likely = 0.7, possible = 1.0
    /// What a part has to hold with its fins to do without braces, at its worst moment, however low it is by then:
    /// how far thin fins bend and what their teeth take isn't in the model.
    static let enoughOnFins = 2.0
    /// Nothing is said of what stands loose to less than `low` mm, and nothing is likely to tip below `high`.
    public static let low = 30.0, high = 40.0

    /// How hard a square millimetre of PLA holds on to the bed, N.
    static let grip = 0.02
    /// The nozzle catching on the top layer, N: 10 gram-force.
    static let knock = 0.0981
    /// A bed that moves starting and stopping, m/s²: the A1 mini's own default.
    static let shaking = 6.0
    static let gravity = 9.81
    /// Lower than this nothing is judged: pegs and lettering would give false alarms.
    static let lowest = 15.0
}

/// Something on the bed, printed up to some height.
struct Standing: Hashable, Sendable {
    var footprint: Footprint
    /// Of its plastic, in kg.
    var mass: Double
    /// Its centre, with its height above the bed.
    var center: SIMD3<Double>
    var height: Double
    /// How hard the bed throws it about, m/s².
    var shaking = Stance.shaking

    /// The same on a bed that stays still.
    var calm: Standing {
        var standing = self
        standing.shaking = 0
        return standing
    }

    private var weight: Double { mass * Stance.gravity }

    /// What the bed takes before it lets go, N·mm.
    func takes(_ modulus: Double) -> Double { modulus * (Stance.grip + weight / max(footprint.area, 1e-9)) }

    /// What tips it towards `direction`, N·mm.
    func tips(towards direction: SIMD2<Double>) -> Double {
        Stance.knock * height + mass * shaking * center.z + weight * max(0, simd_dot(SIMD2(p: center) - footprint.middle, direction))
    }

    /// The same when no more than this height of it was printed, as if it were as heavy all the way up.
    func when(upTo height: Double) -> Standing {
        let share = min(height / self.height, 1)
        return Standing(footprint: footprint, mass: mass * share, center: center * SIMD3(1, 1, share), height: self.height * share, shaking: shaking)
    }

    /// Several things that stand and shake together.
    static func += (a: inout Standing, b: Standing) {
        a.center = (a.center * a.mass + b.center * b.mass) / (a.mass + b.mass)
        a.mass += b.mass
        a.footprint += b.footprint
        a.height = max(a.height, b.height)
    }

    /// Joins it to something else on the bed, whose mass has its centre `height` high over the middle of its foot.
    mutating func stands(on foot: Footprint, mass more: Double, height: Double) {
        center = (center * mass + SIMD3(foot.middle, height) * more) / (mass + more)
        mass += more
        footprint += foot
    }

    /// The least it holds in any direction, and that direction.
    var weakest: (hold: Double, direction: SIMD2<Double>) {
        footprint.weakest.map { (takes($0.modulus) / tips(towards: $0.direction), $0.direction) }.min { $0.0 < $1.0 } ?? (0, SIMD2(1, 0))
    }
}
