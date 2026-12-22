import Foundation
import simd

/// Where the fins of a ``Supports`` step go and what each looks like, before the kernel builds them.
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
        /// Flat strips on the bed that widen its bottom.
        var feet: [Foot]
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

    struct Tooth: Hashable, Sendable {
        /// Middle, along the fin's line.
        var s: Double
        var width: Double
        /// Middle of the contact, in the design's coordinates.
        var point: SIMD3<Double>
    }

    struct Foot: Hashable, Sendable {
        var from, to: Double
        /// To both sides of the fin's middle.
        var halfWidth: Double
        var height: Double
    }

    /// What became of one overhang.
    struct Overhang: Sendable {
        /// Index in ``OverhangMap/regions``.
        var region: Int
        var outcome: SupportsReport.Outcome
        /// Corners of its outline too far from anything that holds them.
        var loose: [SIMD3<Double>] = []
    }

    var fins: [Fin] = []
    var overhangs: [Overhang] = []
}
