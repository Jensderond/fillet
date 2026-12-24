import Foundation
import simd

/// Where the fins and braces of a ``Supports`` step go and what each looks like, before the kernel builds them.
struct SupportPlan: Sendable {
    /// One upright plate along a line on the bed.
    struct Fin: Sendable {
        var line: FinLine
        var thickness: Double
        /// Outline of the plate, as (along the line, height): counter-clockwise, teeth included.
        var outline: [SIMD2<Double>]
        /// The same without its teeth, which keeps every gap.
        var body: [SIMD2<Double>]
        /// Contact points with the overhang above.
        var teeth: [Tooth]
        /// Contact points with the part it stands on.
        var footTeeth: [Tooth]
        /// What widens its bottom: flat strips on the bed, and its wide toes on the part.
        var feet: [Foot]
        /// Plates square to it that start in its middle.
        var ribs: [Rib] = []
        /// Index of its overhang in ``SupportPlan/overhangs``.
        var overhang: Int

        var from: Double { outline.reduce(.infinity) { min($0, $1.x) } }
        var to: Double { outline.reduce(-.infinity) { max($0, $1.x) } }
        var bottom: Double { outline.reduce(.infinity) { min($0, $1.y) } }
        var top: Double { outline.reduce(-.infinity) { max($0, $1.y) } }

        /// How far `p` is from the plate, seen from above.
        func distance(to p: SIMD2<Double>) -> Double {
            let s = simd_dot(p, line.along), t = simd_dot(p, line.across) - line.offset
            return simd_length(SIMD2(max(from - s, s - to, 0), max(abs(t) - thickness / 2, 0)))
        }
    }

    /// A plate that braces a fin, or reaches out from it under the overhang beside it.
    struct Rib: Sendable {
        /// Runs outwards from the fin's middle.
        var line: FinLine
        /// Like the fin's own, as (along the rib's line, height).
        var outline: [SIMD2<Double>]
        var body: [SIMD2<Double>]
        var teeth: [Tooth]
    }

    struct Tooth: Hashable, Sendable {
        /// Middle, along the fin's line.
        var s: Double
        var width: Double
        /// Middle of the contact, in the design's coordinates.
        var point: SIMD3<Double>
    }

    /// A block across a fin, from one place along its line to another.
    struct Foot: Hashable, Sendable {
        var from, to: Double
        /// Seen from the fin's end, as (to its left, height): counter-clockwise.
        var outline: [SIMD2<Double>]
        /// Stands on the part, not on the bed: a contact point, so the gap ends at it.
        var isToe = false

        var width: Double { outline.reduce(-.infinity) { max($0, $1.x) } - outline.reduce(.infinity) { min($0, $1.x) } }
        var bottom: Double { outline.reduce(.infinity) { min($0, $1.y) } }
        var top: Double { outline.reduce(-.infinity) { max($0, $1.y) } }
    }

    /// A tie between two fins, in the plane of its line.
    struct Tie: Sendable {
        var line: FinLine
        var outline: [SIMD2<Double>]
        /// Goes from side to side of the fins, instead of into them.
        var isTouching: Bool
    }

    /// Fins that come off in one piece: alone, crossing in a star, or tied.
    struct Piece: Sendable {
        /// Indices in ``SupportPlan/fins``.
        var fins: [Int]
        var ties: [Tie]
        /// How hard its top pushes back, N/mm.
        var stiffness: Double
        /// How many times over what it stands on takes a knock at its top.
        var hold: Double
        /// What it stands on the bed with; empty when it only stands on the part.
        var footprint = Footprint()
    }

    /// What became of one overhang.
    struct Overhang: Sendable {
        /// Index in ``OverhangMap/regions``.
        var region: Int
        var outcome: SupportsReport.Outcome
        /// Corners of its outline too far from anything that holds them.
        var loose: [SIMD3<Double>] = []
        /// Where fins were left out because they couldn't stand, or couldn't come out.
        var fallen: [(point: SIMD3<Double>, isEnclosed: Bool)] = []
        /// Heights of the lowest points whose fin stands less firmly than it should.
        var shaky: [Double] = []
        /// What of it hangs free although it has fins, the largest first.
        var bare: [SupportPlanner.Bare] = []
    }

    var fins: [Fin] = []
    var pieces: [Piece] = []
    var overhangs: [Overhang] = []
    /// Braces against the sides of parts that would tip, a frame for each.
    var frames: [BraceFrame] = []

    /// Leaves out all fins, when they can't be built.
    mutating func dropFins() {
        (fins, pieces) = ([], [])
        for (i, o) in overhangs.enumerated() { if case .carried = o.outcome { overhangs[i] = Overhang(region: o.region, outcome: .leftOut(.failed)) } }
    }
}
