import Foundation
import simd

/// Braces against the sides of a part that would tip, tied together by rails on the bed: one solid.
///
/// It has a side for every side of the part that has braces: one, two or four. They let go of each other at
/// thin necks, and each goes straight out from the part, so nothing grips around it.
struct BraceFrame: Sendable {
    /// The middle of a tooth's contact with the part.
    struct Contact: Sendable {
        /// With its height above the bed.
        var point: SIMD3<Double>
        /// Index of the part's triangle there.
        var triangle: Int32
    }

    /// An upright plate, square to the part's side.
    struct Brace: Sendable {
        /// Runs outwards from the part.
        var line: FinLine
        /// As (along the line, height): counter-clockwise, teeth included.
        var outline: [SIMD2<Double>]
        /// The same without its teeth, which keeps every gap.
        var body: [SIMD2<Double>]
        /// Outlines of its teeth when they are narrower than the plate, and so not in `outline`.
        var narrowTeeth: [[SIMD2<Double>]]
        var teeth: [Contact]
        /// What it stands on between the part and the rail, and where that ends.
        var from, to, foot: Double
        var height: Double

        /// All of the plate as one block in the way of something else.
        func obstacle(bed: Double) -> BraceObstacle {
            BraceObstacle(corners: Rail(from: line.point(from), to: line.point(foot), width: BraceForm.thickness).corners(), low: bed, high: bed + height)
        }

        /// Of its side, in mm².
        var area: Double {
            body.indices.reduce(0) { sum, i in
                let a = body[i], b = body[(i + 1) % body.count]
                return sum + (a.x * b.y - a.y * b.x) / 2
            }
        }
    }

    /// A low wall on the bed.
    struct Rail: Hashable, Sendable {
        var line: FinLine
        var from, to: Double
        var width, height: Double

        init(from a: SIMD2<Double>, to b: SIMD2<Double>, width: Double = BraceForm.railWidth, height: Double = BraceForm.railHeight) {
            let along = simd_normalize(b - a)
            line = FinLine(along: along, offset: simd_dot(a, SIMD2(-along.y, along.x)))
            (self.width, self.height) = (width, height)
            from = simd_dot(a, along)
            to = simd_dot(b, along)
        }

        /// Its corners seen from above, with `room` around it.
        func corners(room: Double = 0) -> [SIMD2<Double>] {
            let half = line.across * (width / 2 + room), a = line.point(from - room), b = line.point(to + room)
            return [a - half, b - half, b + half, a + half]
        }
    }

    /// What comes off in one piece.
    struct Side: Sendable {
        /// The way it goes, away from the part.
        var way: SIMD2<Double>
        var braces: [Brace]
        var rails: [Rail]

        var footprint: Footprint {
            var sum = Footprint()
            for b in braces { sum += Footprint(along: b.line, from: b.from, to: b.to, width: BraceForm.thickness) }
            for r in rails { sum += Footprint(along: r.line, from: r.from, to: r.to, width: r.width) }
            return sum
        }

        /// Printed solid, as thin as it is, in kg.
        var mass: Double {
            let volume = braces.reduce(0) { $0 + $1.area * BraceForm.thickness } + rails.reduce(0) { $0 + ($1.to - $1.from) * $1.width * $1.height }
            return volume * Material.pla.density * 1e-6
        }

        /// Only these of its plates, with the stretches of rail beside them.
        func near(_ plates: [Brace]) -> Side {
            let reach = BraceForm.thickness / 2 + BraceForm.railReach
            return Side(way: way, braces: plates, rails: rails.flatMap { rail in
                plates.filter { abs(simd_dot($0.line.along, rail.line.along)) < 0.5 }.map { simd_dot($0.line.point(0), rail.line.along) }.sorted().reduce(into: [Rail]()) { near, at in
                    var stretch = rail
                    // Once where two plates are close together.
                    stretch.from = max(rail.from, at - reach, near.last?.to ?? -.infinity)
                    stretch.to = min(rail.to, at + reach)
                    if stretch.to > stretch.from { near.append(stretch) }
                }
            })
        }
    }

    var sides: [Side]
    var necks: [Rail]
    /// The height of the bed.
    var bed: Double

    /// What comes out of the printer in one piece: all of it, or each side where no necks tie them.
    var pieces: [BraceFrame] { necks.isEmpty ? sides.map { BraceFrame(sides: [$0], necks: [], bed: bed) } : [self] }

    /// Whether two sides run into each other, or are nearer than a squashed first layer bridges. Then they
    /// can't come off either.
    var isTangled: Bool {
        let boxes = sides.map { side in
            side.braces.map { BraceFrame.Rail(from: $0.line.point($0.from), to: $0.line.point($0.to), width: BraceForm.thickness) } + side.rails
        }
        return boxes.indices.contains { i in
            boxes.indices.contains { j in
                i < j && boxes[i].contains { a in boxes[j].contains { !BraceSurvey.Shadow($0.corners(room: BraceForm.clearance - 1e-3)).isApart(from: BraceSurvey.Shadow(a.corners())) } }
            }
        }
    }

    /// All of it seen from above, as if it were closed. Two frames whose outlines overlap stand around each other,
    /// and only come off in one order.
    var outline: BraceSurvey.Shadow { BraceSurvey.Shadow(Footprint.hull(of: obstacles.flatMap(\.corners))) }

    var braces: [Brace] { sides.flatMap(\.braces) }
    var height: Double { braces.reduce(0) { max($0, $1.height) } }

    /// Its plates and rails as things in the way of another frame.
    var obstacles: [BraceObstacle] {
        braces.map { $0.obstacle(bed: bed) } + (sides.flatMap(\.rails) + necks).map { BraceObstacle(corners: $0.corners(), low: bed, high: bed + $0.height) }
    }
    /// What it holds the bed with, in mm².
    var contact: Double { sides.reduce(0) { $0 + $1.footprint.area } + necks.reduce(0) { $0 + ($1.to - $1.from) * $1.width } }

    /// What the bed takes with the teeth of these plates on a piece of the part. They hold as one with it when it falls
    /// the way one of them stands, or when they are far enough apart. Otherwise they only bend over their thickness:
    /// what counts is what they push back when the piece's top has moved a millimetre, and its own foot.
    private static func hold(of piece: Standing, with plates: [Brace], as one: Standing, towards way: SIMD2<Double>) -> Double {
        let row = plates.map { simd_dot($0.line.point(0), way) }
        guard row.max()! - row.min()! < BracePlanner.shortRow, plates.allSatisfy({ abs(simd_dot($0.line.along, way)) < 0.5 }) else {
            return one.takes(one.footprint.modulus(towards: way)) / one.tips(towards: way)
        }
        let push = plates.reduce(0) { sum, b in
            // Fixed at the bed: 3·E·I / h³ at its own top, N/mm.
            let depth = b.area / b.height, inertia = depth * BraceForm.thickness * BraceForm.thickness * BraceForm.thickness / 12
            let stiffness = 3 * BraceForm.modulus * inertia / (b.height * b.height * b.height), share = min(b.height / piece.height, 1)
            return sum + stiffness * share * b.height
        }
        return (piece.takes(piece.footprint.modulus(towards: way)) + push) / piece.tips(towards: way)
    }

    /// The least that a part holds with these braces at any moment of its print.
    ///
    /// Teeth are full welds and take far more than anything pushes. So all of a part and every side that has teeth on
    /// it hold the bed as one. A piece that is still loose, like a leg or one of several letters, only has the plates
    /// that touch it, with the rail close to them: the rest of the frame bends along. Below its first tooth it still
    /// stands alone. The thin necks aren't counted.
    /// - Parameter asOne: as if nothing of the frame bends along: enough to tell which of two frames is better.
    func hold(_ part: StandingPart, asOne: Bool = false) -> Double {
        part.stages.filter { !$0.isFirm }.reduce(.infinity) { least, stage in
            let piece = stage.standing, touching = sides.map { $0.braces.filter { $0.teeth.contains { stage.has($0.point) } } }, plates = touching.flatMap(\.self)
            let first = plates.flatMap(\.teeth).map(\.point).filter(stage.has).map(\.z).min() ?? piece.height
            var together = piece, least = least
            if first > Stance.lowest { least = min(least, piece.when(upTo: first).weakest.hold) }
            for (side, own) in zip(sides, touching) where !own.isEmpty {
                let side = stage.isWhole || asOne ? side : side.near(own)
                together.stands(on: side.footprint, mass: side.mass, height: side.braces.reduce(0) { max($0, $1.height) } / 3)
            }
            if stage.isWhole || asOne || plates.isEmpty { least = min(least, together.weakest.hold) }
            let ways = plates.flatMap { [$0.line.along, -$0.line.along, $0.line.across, -$0.line.across] }
            return ways.reduce(least) { min($0, Self.hold(of: piece, with: plates, as: together, towards: $1)) }
        }
    }
}
