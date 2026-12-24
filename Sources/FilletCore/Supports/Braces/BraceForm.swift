import Foundation

/// What braces look like. The sizes are those of a hand-made frame that held a tall, thin part in one print,
/// and whose teeth let go easily. Before changing one, read docs/snap-off-supports.md.
enum BraceForm {
    /// Of a plate, in mm: four lines of a 0.4 mm nozzle.
    static let thickness = 1.6
    /// Air between a plate and the part it leans on.
    static let gap = 0.3
    /// The same up to `bedHeight`, where a squashed first layer would join them, and to anything else.
    static let clearance = SupportPlanner.footGap
    static let bedHeight = 1.0
    /// Room beside the upper half of a plate, where someone pushes it sideways until its teeth let go.
    static let sideRoom = 2.5
    /// Of a tooth, upright. It is as wide as the plate is thick.
    static let toothHeight = 1.0
    /// On a part this slim both ways, or this thin, a tooth that big could break the part first or cut it in
    /// two: it gets one of this width and height.
    static let slim = 7.0
    static let thin = 3.0
    static let slimToothWidth = 0.8
    static let slimToothHeight = 0.6
    /// How far it goes into the part: enough to touch whatever the mesh is off. On a side that is turned a
    /// bit it goes on until all of its width touches, up to `deepestTooth`.
    static let toothDepth = 0.05
    static let deepestTooth = 0.2
    /// From tooth to tooth at most, how high the first one is, and how far the last stays below the top.
    static let toothSpacing = 8.0
    static let firstTooth = 6.0
    static let lastTooth = 2.0
    /// How high braces reach, as a share of the part's height, and how deep their foot is, as a share of
    /// their own.
    static let reach = Supports.automaticBraceReach
    static let depth = 0.57
    /// What the foot may shrink to where there is little room, and grow to where it isn't enough.
    static let leastDepth = 0.15
    static let mostDepth = 1.0
    /// Width of a plate at its top.
    static let top = 2.0
    /// The rails on the bed that tie the plates together: one around the outside, and one through the middle
    /// of a row of plates, which keeps them from bending sideways.
    static let railWidth = 1.6
    static let railHeight = 4.0
    /// Of the outer one where feet as deep as fit still don't hold enough.
    static let wideRailWidth = 3.0
    static let innerRailHeight = 6.0
    /// Where the inner one stands, as a share of the way from the part to the outer one: closer to the teeth the plates
    /// twist less. Half-way where something is in the way there.
    static let innerRailPlaces = [1.0 / 3, 1.0 / 2]
    /// How hard a plate bends over its thickness, N/mm²: PLA across its layers.
    static let modulus = 2400.0
    /// How much of a rail on both sides of a plate helps that to hold the bed, in mm: further on it bends.
    static let railReach = 8.0
    /// Between a rail at the end of the frame and the part: a finger pushes the rail outwards from there.
    static let endRoom = 4.0
    /// The lowest a brace may be.
    static let lowest = 10.0
    /// Where the sides of a frame hold on to each other: this long, wide and high, to snap by hand.
    static let neckLength = 1.0
    static let neckWidth = 0.8
    static let neckHeight = 1.0
    /// The farthest one pair of braces may stand from the next.
    static let spacing = Supports.automaticBraceSpacing
    /// How many times over everything has to hold with braces.
    static let aim = 3.0
    /// The most a surface may be turned or lean away from a plate for a tooth to touch it squarely: the
    /// cosine of 37°.
    static let squarely = 0.8
}
