import FilletKernel
import Foundation
import Testing
import simd

@testable import FilletCore

/// Parts to stand fins under, and everything the step makes for them.
struct Supported {
    var parts: [Shape]
    var settings: SupportSettings
    var map: OverhangMap
    var plan: SupportPlan
    var report: SupportsReport
    var warnings: [String]
    var fins: Shape?

    init(_ parts: [Shape], _ values: [SupportsValue: Expr] = [:]) throws {
        self.parts = parts
        var step = Supports(values)
        step.braces = .off
        settings = try step.settings(using: .empty)
        let bodies = parts.enumerated().map { i, shape in
            EvaluatedBody(ref: BodyRef(UUID()), name: "Body \(i + 1)", shape: shape, lastFeature: UUID())
        }
        var engine = SupportEngine()
        let made = try engine.fins(under: bodies, step, picked: nil, settings)
        map = engine.overhangs(of: bodies, step, picked: nil, angle: settings.angle)
        plan = SupportPlanner.plan(map, settings)
        report = made.report
        warnings = made.warnings
        fins = made.shape
    }

    init(_ part: Shape, _ values: [SupportsValue: Expr] = [:]) throws { try self.init([part], values) }

    /// Degrees from the X axis the fins run in, each once.
    var directions: [Double] {
        Set(plan.fins.map { ((atan2($0.line.along.y, $0.line.along.x) * 180 / .pi).rounded() + 180).truncatingRemainder(dividingBy: 180) }).sorted()
    }

    var outcomes: [SupportsReport.Outcome] { report.regions.map(\.outcome) }

    /// Checks by measuring the solids: gaps kept, teeth touching, valid, watertight, corners held.
    /// - Parameters:
    ///   - slope: steepest carried surface, degrees from level; a vertical gap is less square to a slope.
    ///   - tolerance: how far the export mesh may be off a curved surface.
    func verify(slope: Double = 0, tolerance: Double = 1e-3, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let fins = try #require(fins, sourceLocation: sourceLocation)
        #expect(fins.isValid, sourceLocation: sourceLocation)
        #expect(fins.solidCount == plan.pieces.count, "\(fins.solidCount) solids for \(plan.pieces.count) pieces", sourceLocation: sourceLocation)
        #expect(plan.pieces.flatMap(\.fins).sorted() == Array(plan.fins.indices), sourceLocation: sourceLocation)
        for piece in plan.pieces { #expect(piece.stiffness >= 0.15, "\(piece.fins) sway: \(piece.stiffness) N/mm", sourceLocation: sourceLocation) }
        for piece in plan.pieces where settings.foot == nil { #expect(piece.hold >= 1, "\(piece.fins) tip over at \(piece.hold) of the knock they have to take", sourceLocation: sourceLocation) }
        let mesh = try fins.tessellate(linearDeflection: 0.01, angularDeflection: 0.1)
        let check = MeshCheck.check(mesh)
        #expect(check.passes, "\(check)", sourceLocation: sourceLocation)

        #expect(plan.collisions.isEmpty, sourceLocation: sourceLocation)
        let contact = Double(report.teeth + report.footTeeth) * settings.toothWidth * settings.thickness
        for part in parts {
            let inside = (try? part.common(with: fins).volume) ?? 0
            #expect(inside <= contact * tolerance + 1e-6, "\(inside) mm³ of the fins is inside the part", sourceLocation: sourceLocation)
        }
        // Without its teeth no fin comes nearer than the gap; with a big gap, than the side gap.
        let least = min(settings.gap * cos(slope * .pi / 180), settings.sideGap) - tolerance
        for fin in plan.fins {
            let plain = try SupportBuilder.solid(fin, withTeeth: false)
            for part in parts {
                let near = try #require(part.distance(to: plain))
                #expect(near.distance >= least, "a fin is \(near.distance) mm from the part at \(near.pointA)", sourceLocation: sourceLocation)
            }
            let solid = try SupportBuilder.solid(fin)
            for tooth in fin.teeth + fin.footTeeth {
                // The fin's end at this tooth alone.
                let a = fin.line.point(tooth.s - tooth.width / 2 + 0.001) - fin.line.across, along = fin.line.along * (tooth.width - 0.002)
                let around = try Shape.prism([Vec3(a.x, a.y, tooth.point.z - 0.5), Vec3(a.x + along.x, a.y + along.y, tooth.point.z - 0.5),
                                              Vec3(a.x + along.x, a.y + along.y, tooth.point.z + 0.5), Vec3(a.x, a.y, tooth.point.z + 0.5)],
                                             sweep: Vec3(fin.line.across.x * 2, fin.line.across.y * 2, 0))
                let end = try solid.common(with: around)
                let toPart = try parts.map { try #require($0.distance(to: end)).distance }.min() ?? .infinity
                #expect(toPart <= tolerance, "tooth at \(tooth.point) is \(toPart) from the part", sourceLocation: sourceLocation)
            }
        }
        for (region, overhang) in zip(map.regions, plan.overhangs) {
            guard case .carried = overhang.outcome else { continue }
            for corner in region.corners {
                let tooth = plan.fins.flatMap(\.teeth).map { simd_distance(SIMD2(p: $0.point), SIMD2(p: corner)) }.min() ?? .infinity
                let wall = region.edges.filter(\.border.holds).map { simd_distance($0.point, SIMD2(p: corner)) }.min() ?? .infinity
                #expect(min(tooth, wall) <= 6.5, "corner \(corner) is \(min(tooth, wall)) mm from anything", sourceLocation: sourceLocation)
            }
        }
    }
}

extension SupportPlan {
    /// Pairs of fins whose plates or feet run into each other, as far as their outlines from above and heights tell.
    var collisions: [String] {
        typealias Slab = (fin: Int, corners: [SIMD2<Double>], low: Double, high: Double)
        func slab(_ i: Int, _ l: FinLine, _ from: Double, _ to: Double, _ right: Double, _ left: Double, _ low: Double, _ high: Double) -> Slab {
            return (i, [l.point(from) + l.across * right, l.point(to) + l.across * right, l.point(to) + l.across * left, l.point(from) + l.across * left], low, high)
        }
        let slabs = fins.indices.flatMap { i -> [Slab] in
            let f = fins[i]
            return [slab(i, f.line, f.from, f.to, -f.thickness / 2, f.thickness / 2, f.bottom, f.top)]
                + f.feet.map { slab(i, f.line, $0.from, $0.to, $0.outline.map(\.x).min()!, $0.outline.map(\.x).max()!, $0.bottom, $0.top) }
                + f.ribs.map { r in
                    let s = r.outline.map(\.x), z = r.outline.map(\.y)
                    return slab(i, r.line, s.min()!, s.max()!, -f.thickness / 2, f.thickness / 2, z.min()!, z.max()!)
                }
        }
        func apart(_ a: Slab, _ b: Slab) -> Bool {
            if a.low >= b.high || b.low >= a.high { return true }
            return [a, b].contains { s in
                [s.corners[1] - s.corners[0], s.corners[3] - s.corners[0]].contains { axis in
                    let x = a.corners.map { simd_dot($0, axis) }, y = b.corners.map { simd_dot($0, axis) }
                    return x.max()! <= y.min()! || y.max()! <= x.min()!
                }
            }
        }
        var found: [String] = []
        let piece = Dictionary(uniqueKeysWithValues: pieces.enumerated().flatMap { n, p in p.fins.map { ($0, n) } })
        for (i, a) in slabs.enumerated() { for b in slabs[(i + 1)...] where piece[a.fin] != piece[b.fin] && !apart(a, b) { found.append("\(a) and \(b)") } }
        return found
    }
}

/// A box from one corner to the other.
func block(_ x0: Double, _ y0: Double, _ z0: Double, _ x1: Double, _ y1: Double, _ z1: Double) throws -> Shape {
    try Shape.box(corner: Vec3(x0, y0, z0), size: Vec3(x1 - x0, y1 - y0, z1 - z0))
}

/// A shelf `width` wide sticking `depth` out of a wall, its underside at height `z`.
func shelf(width: Double, depth: Double, z: Double = 30) throws -> Shape {
    try block(-width / 2, 0, 0, width / 2, 6, z + 10).fused(with: block(-width / 2, -depth, z, width / 2, 1, z + 5))
}

@Suite("Solid columns")
struct SolidColumnsTests {
    private func columns(_ shapes: Shape...) throws -> SolidColumns {
        SolidColumns(meshes: try shapes.map { try $0.tessellate(linearDeflection: 0.01, angularDeflection: 0.1) })
    }

    @Test func readsFreeStretchesFromTheBottomUp() throws {
        let c = try columns(shelf(width: 60, depth: 19))
        let under = c.freeStretches(at: SIMD2(0, -10))
        #expect(under.count == 2)
        #expect(under[0].floor == nil && abs(under[0].ceiling!.z - 30) < 1e-5)
        #expect(abs(under[1].floor!.z - 35) < 1e-5 && under[1].ceiling == nil)
        #expect(c.triangles[Int(under[0].ceiling!.triangle)].up == -1)
        #expect(c.freeStretches(at: SIMD2(100, 0)) == [SolidColumns.FreeStretch()])
        #expect(c.isFree(at: SIMD2(0, -10), from: 0, to: 29) && !c.isFree(at: SIMD2(0, -10), from: 0, to: 31))
    }

    /// Bodies that overlap, touch or stand inside each other are one solid.
    @Test func readsOverlappingBodiesAsOne() throws {
        let c = try columns(block(0, 0, 0, 10, 10, 10), block(0, 0, 10, 10, 10, 20), block(2, 2, 5, 8, 8, 25), block(4, 4, 1, 6, 6, 3))
        for p in [SIMD2(5.0, 5.0), SIMD2(1.0, 1.0), SIMD2(5.0, 1.0)] {
            let s = c.freeStretches(at: p)
            #expect(s.count == 2 && abs(s[0].ceiling!.z) < 1e-5, "\(p): \(s)")
        }
        #expect(abs(c.freeStretches(at: SIMD2(5, 5))[1].floor!.z - 25) < 1e-5)
    }

    /// Points right on the edges between triangles are in the solid once, not twice or never.
    @Test func countsEdgesOnce() throws {
        let c = try columns(Shape.sphere(center: Vec3(0, 0, 10), radius: 10), block(-20, -20, 0, 20, 20, 1))
        for i in -40...40 {
            for j in [-7.5, 0, 0.25, 5] {
                let s = c.freeStretches(at: SIMD2(Double(i) / 5, j))
                #expect(s.first?.floor == nil && s.last?.ceiling == nil && s.count <= 3)
            }
        }
    }

    @Test func findsTheTrianglesAlongALine() throws {
        let c = try columns(shelf(width: 60, depth: 19), block(100, 100, 0, 110, 110, 10))
        let near = c.trianglesNear(from: SIMD2(-40, -10), to: SIMD2(40, -10), halfWidth: 0.4)
        #expect(!near.isEmpty && Set(near).count == near.count)
        #expect(near.allSatisfy { c.triangles[Int($0)].body == 0 })
    }
}

@Suite("Support planner")
struct SupportPlannerTests {
    @Test func aLongShelfGetsFinsSquareToTheWall() throws {
        let s = try Supported(shelf(width: 60, depth: 19))
        #expect(s.directions == [90])
        #expect(s.report.fins == 9 && s.report.pieces.count == 9)
        #expect(s.report.regions.count == 1 && abs(s.report.regions[0].area - 60 * 19) < 0.5 && s.report.regions[0].lowest == 30)
        let middle = s.report.regions[0].center
        #expect(middle.distance(to: Vec3(0, -9.5, 30)) < 0.1)
        // Flush under both sides and the front, evenly divided, the side gap from the wall.
        let offsets = s.plan.fins.map { -$0.line.offset }.sorted()
        #expect(abs(offsets[0] + 29.6) < 1e-6 && abs(offsets[8] - 29.6) < 1e-6)
        for (a, b) in zip(offsets, offsets.dropFirst()) { #expect(abs(b - a - 7.4) < 1e-6) }
        for fin in s.plan.fins {
            #expect(abs(fin.from + 19) < 1e-6 && abs(fin.to + 0.4) < 1e-3 && fin.bottom == 0)
            #expect(abs(fin.body.map(\.y).max()! - 29.8) < 2e-4 && fin.outline.map(\.y).max()! == 30)
            #expect(fin.teeth.count >= 4 && zip(fin.teeth, fin.teeth.dropFirst()).allSatisfy { $1.s - $0.s <= 5 + 1e-6 })
            // The first tooth starts 1.5 mm back from the front.
            #expect(abs(fin.teeth[0].s - fin.from - 2) < 1e-6)
        }
        #expect(s.report.footTeeth == 0 && s.warnings.isEmpty)
        try s.verify()
    }

    /// The mesh of a shelf can have a corner a hair before the place where the wall's side gap ends.
    /// Whichever way the shelf points, the fins under it are the same.
    @Test(arguments: [24.5, 24.7, 31])
    func aShelfGetsTheSameFinsOnEitherSideOfAWall(_ width: Double) throws {
        let pieces = try [1.0, -1.0].map { side in
            let shelf = try Shape.box(corner: Vec3(-width / 2, -3, 0), size: Vec3(width, 6, 15))
                .fused(with: .box(corner: Vec3(-width / 2, side > 0 ? 2 : -15, 12), size: Vec3(width, 13, 3)))
            let s = try Supported(shelf)
            try s.verify()
            return s.report.pieces.map { ($0.volume * 100).rounded() }.sorted()
        }
        #expect(pieces[0] == pieces[1])
    }

    @Test func aShortDeepShelfGetsFinsAlongTheWall() throws {
        let s = try Supported(shelf(width: 20, depth: 40))
        #expect(s.directions == [0])
        // One under the front edge, none beside the wall.
        #expect(abs(s.plan.fins.map(\.line.offset).min()! + 39.6) < 1e-6)
        #expect(s.plan.fins.map(\.line.offset).max()! <= -6)
        try s.verify()
    }

    @Test func aBridgeGetsFinsAcrossIt() throws {
        let part = try block(-31, 0, 0, -25, 20, 35).fused(with: block(25, 0, 0, 31, 20, 35)).fused(with: block(-31, 0, 30, 31, 20, 35))
        let s = try Supported(part)
        #expect(s.directions == [90])
        #expect(s.report.fins == 6)
        try s.verify()
    }

    @Test func leavesOutWhatPrintsAnyway() throws {
        let lip = try Supported(shelf(width: 60, depth: 1.5))
        #expect(lip.outcomes == [.leftOut(.lip)] && lip.fins == nil && lip.warnings.isEmpty)
        let bridge = try Supported(block(-10, 0, 0, -3.5, 20, 35).fused(with: block(3.5, 0, 0, 10, 20, 35)).fused(with: block(-10, 0, 30, 10, 20, 35)))
        #expect(bridge.outcomes == [.leftOut(.bridge)] && bridge.fins == nil && bridge.warnings.isEmpty)
        // Wider than the spacing it isn't one.
        let wide = try Supported(block(-10, 0, 0, -5, 20, 35).fused(with: block(5, 0, 0, 10, 20, 35)).fused(with: block(-10, 0, 30, 10, 20, 35)))
        #expect(wide.outcomes == [.carried(fins: 1)])
        // A small hole on its side, and a big one.
        let plate = try block(-30, 0, 0, 30, 10, 60)
        let axis = { (z: Double) in Plane(origin: Vec3(0, -1, z), normal: .unitY, xDir: .unitX) }
        let small = try Supported(plate.cut(by: Shape.cylinder(base: axis(20), radius: 5, height: 12)))
        #expect(small.fins == nil && small.outcomes.allSatisfy { if case .leftOut(let r) = $0 { r.printsWithout } else { false } })
        let big = try Supported(plate.cut(by: Shape.cylinder(base: axis(30), radius: 20, height: 12)))
        #expect(big.report.fins > 0)
    }

    /// Nobody gets fins out of a closed box, a pocket with a mouth smaller than they are, or a jar with a narrow neck.
    @Test func leavesHollowsWithoutAWayOutAlone() throws {
        let box = try block(-22, -22, 0, 22, 22, 40), room = try block(-18, -18, 4, 18, 18, 34)
        #expect(try Supported(box.cut(by: room)).outcomes == [.leftOut(.enclosed)])
        let pocket = try box.cut(by: room).cut(by: block(-3.5, -30, 4, 3.5, 0, 12))
        let s = try Supported(pocket)
        #expect(s.fins == nil && s.outcomes.contains(.leftOut(.enclosed)))
        #expect(s.warnings.contains { $0.contains("hollow") })
        func jar(neck: Double) throws -> Shape {
            try Shape.cylinder(base: .xy, radius: 24, height: 44)
                .cut(by: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 4), normal: .unitZ, xDir: .unitX), radius: 20, height: 30))
                .cut(by: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 30), normal: .unitZ, xDir: .unitX), radius: neck, height: 20))
        }
        #expect(try Supported(jar(neck: 2)).outcomes == [.leftOut(.enclosed)])
    }

    /// Too long for the opening over it, a fin is made in two.
    @Test func cutsFinsThatAreTooLongToComeOut() throws {
        let tray = try block(-40, -40, 0, 40, 40, 24).cut(by: block(-36, -36, 4, 36, 36, 20)).cut(by: block(-26, -26, 15, 26, 26, 30))
        let s = try Supported(tray)
        #expect(s.report.unsupported.isEmpty && s.report.bareSpots.isEmpty, "\(s.warnings)")
        #expect(s.plan.fins.allSatisfy { $0.to - $0.from < 52 })
        try s.verify()
    }

    /// The longest any straight line runs under an overhang between two things that hold its first layer:
    /// fins, their ribs or the part. Whatever the slicer's direction, no line is longer than this in the air.
    private func longestSpan(_ s: Supported) -> Double {
        var longest = 0.0
        for (r, region) in s.map.regions.enumerated() {
            guard case .carried = s.plan.overhangs[r].outcome else { continue }
            let plates = s.plan.fins.filter { $0.overhang == r }.flatMap { fin in
                [(fin.line, fin.from, fin.to)] + fin.ribs.map { ($0.line, $0.outline.map(\.x).min()!, $0.outline.map(\.x).max()!) }
            }
            for degrees in stride(from: 0.0, to: 180, by: 15) {
                let way = SIMD2(cos(degrees * .pi / 180), sin(degrees * .pi / 180))
                for i in region.nodes where i % 7 == 0 {
                    // From here both ways, until it is over something or past the outline, where the walls hold it.
                    let p = s.map.point(s.map.nodes[Int(i)]), z = s.map.nodes[Int(i)].z
                    func free(_ side: Double) -> Double {
                        var t = 0.0
                        while t < 40 {
                            let q = p + way * side * t
                            // Within a line of what holds the edge it lies on that.
                            guard let n = s.map.node(at: q, z: z), Int(s.map.nodes[n].region) == r, s.map.nodes[n].reach > 0.8 else { break }
                            if plates.contains(where: { line, from, to in
                                let u = simd_dot(q, line.along)
                                return u > from - 0.2 && u < to + 0.2 && abs(simd_dot(q, line.across) - line.offset) < 0.6
                            }) { break }
                            t += 0.25
                        }
                        return t
                    }
                    longest = max(longest, free(1) + free(-1))
                }
            }
        }
        return longest
    }

    /// The slicer may bridge a round or a square overhang any way: none of them leaves a line in the air.
    @Test func holdsARoundOrSquareOverhangWhateverTheLines() throws {
        let hub = try Shape.cylinder(base: .xy, radius: 7, height: 20)
        let disc = try Supported(hub.fused(with: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 8), normal: .unitZ, xDir: .unitX), radius: 22, height: 6)))
        #expect(disc.warnings.isEmpty && longestSpan(disc) < 8 * 1.6, "\(longestSpan(disc))")
        try disc.verify(tolerance: 0.02)
        let top = try Supported(Shape.cylinder(base: .xy, radius: 6, height: 22).fused(with: block(-22, -22, 20, 22, 22, 24)))
        #expect(top.warnings.isEmpty && longestSpan(top) < 8 * 1.6, "\(longestSpan(top))")
        // Beside the post a foot gets narrow, but only there.
        #expect(top.plan.fins.allSatisfy { fin in fin.feet.contains { $0.width > 3 } && fin.feet.allSatisfy { $0.width > 1.2 } })
        // Mirrored where the part is, and nowhere outside it.
        #expect(top.plan.fins.allSatisfy { $0.from >= -22 - 1e-3 && $0.to <= 22 + 1e-3 })
        try top.verify(tolerance: 0.02)
    }

    /// A lip all round an opening: each side is held, whichever way the row runs.
    @Test func aLipAllRoundIsHeldOnEverySide() throws {
        let s = try Supported(block(-25, -25, 0, 25, 25, 25).cut(by: block(-23, -23, 2, 23, 23, 22.5)).cut(by: block(-17, -17, 20, 17, 17, 30)))
        #expect(s.warnings.isEmpty && s.report.openArea == 0)
        #expect(longestSpan(s) < 8 * 1.6, "\(longestSpan(s))")
        try s.verify()
    }

    /// A boss that starts in the air stands on a cross under its middle, also with a pilot hole there.
    @Test(arguments: [0.0, 1.5]) func aHangingBossStandsOnACross(hole: Double) throws {
        var part = try block(-20, -10, 15, 20, 10, 18).fused(with: block(-20, -10, 0, -17, 10, 16)).fused(with: block(17, -10, 0, 20, 10, 16))
            .fused(with: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 6), normal: .unitZ, xDir: .unitX), radius: 4, height: 10))
        if hole > 0 { part = try part.cut(by: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 5), normal: .unitZ, xDir: .unitX), radius: hole, height: 9)) }
        let s = try Supported(part)
        #expect(s.warnings.isEmpty && s.report.openArea == 0)
        let r = try #require(s.map.regions.firstIndex { abs($0.lowest - 6) < 1e-6 }), fins = s.plan.fins.filter { $0.overhang == r }
        #expect(fins.count == 2 && s.plan.pieces.contains { $0.fins.count == 2 && $0.ties.isEmpty })
        #expect(fins.allSatisfy { abs($0.line.offset) < 0.1 && $0.to - $0.from > 7.9 })
        try s.verify(tolerance: 0.02)
    }

    /// Fins under a part of an overhang don't make all of it carried: the rest is counted and pointed at.
    @Test func saysWhatStillHangsFree() throws {
        // Under the left half there is room to stand a fin, but not one with these gaps.
        let part = try shelf(width: 100, depth: 19).fused(with: block(-50, -19, 0, 0, 1, 28.7))
        let s = try Supported(part, [.gap: 0.4])
        #expect(s.report.fins > 3 && s.report.unsupported.isEmpty)
        #expect(s.report.openArea > 500 && s.report.openArea < 950, "\(s.report.openArea)")
        #expect(s.warnings.contains { $0.contains("hangs free") })
        #expect(s.report.bareSpots.contains { $0.reason == .tooFar && $0.point.x < 0 && abs($0.point.z - 30) < 1e-3 })
    }

    /// Printing starts in the air at a lowest point: a fin that stands on little beats none there, and the
    /// step says so. One that is as good as loose isn't made.
    @Test(arguments: [26.0, 38, 50, 62, 90]) func aLowestPointGetsAFinThatStandsOnLittle(height: Double) throws {
        // A horn over a roof of 40°, where a toe only has an edge to stand on.
        let roof = try Shape.prism([Vec3(-20, -12, 0), Vec3(20, -12, 0), Vec3(20, -12, 34), Vec3(-20, -12, 1)], sweep: Vec3(0, 24, 0))
        let horn = try Shape.cone(base: Plane(origin: Vec3(0, 0, 17 + height), normal: .unitZ, xDir: .unitX), radius1: 0, radius2: 3, height: 17)
        let part = try roof.fused(with: block(18, -12, 0, 24, 12, height + 40)).fused(with: block(-4, -4, height + 32, 24, 4, height + 40)).fused(with: horn)
        let s = try Supported(part)
        let r = try #require(s.map.regions.firstIndex { $0.islands.contains { abs($0.z - 17 - height) < 0.1 } })
        let hold = s.report.hold ?? 0, warned = s.warnings.contains { $0.contains("stands on little") }
        if case .carried = s.plan.overhangs[r].outcome {
            #expect(hold >= 0.5 && warned == (hold < 1))
        } else {
            #expect(!warned && s.plan.overhangs[r].outcome == .leftOut(.unsteady))
        }
    }

    /// They do come out of an open side, from under a lid over the bed, and through a wide neck.
    @Test func fillsHollowsWithAWayOut() throws {
        let box = try block(-22, -22, 0, 22, 22, 40)
        let open = try Supported(box.cut(by: block(-18, -30, 4, 18, 18, 34)))
        #expect(open.report.unsupported.isEmpty && open.report.fins > 3)
        let lid = try Supported(box.cut(by: block(-18, -18, -1, 18, 18, 34)))
        #expect(lid.report.unsupported.isEmpty && lid.report.fins > 3)
        // Under the rim of a tray that is open beside it: away from the wall, and up.
        let tray = try Supported(block(-40, -40, 0, 40, 40, 24).cut(by: block(-36, -36, 4, 36, 36, 20)).cut(by: block(-36, -36, 15, 26, 36, 30)))
        #expect(tray.report.unsupported.isEmpty && tray.report.fins > 3, "\(tray.outcomes) \(tray.report.fins)")
    }

    @Test func leavesOutWhatIsTooLow() throws {
        let s = try Supported(block(0, 0, 0, 10, 20, 10).fused(with: block(9, 0, 0.7, 40, 20, 10)))
        #expect(s.outcomes == [.leftOut(.tooLow)] && s.fins == nil)
        #expect(s.warnings == ["The overhang at a height of 0.7 mm is too close to what is below it"])
    }

    @Test func finsRunDownASlope() throws {
        // Leans out 70° from vertical.
        let run = tan(70 * Double.pi / 180), rise = 20 / run
        let slab = try Shape.prism([Vec3(-20, 1, 15 - 1 / run), Vec3(-20, -20, 15 + rise), Vec3(-20, -20, 35), Vec3(-20, 1, 35)],
                                   sweep: Vec3(40, 0, 0))
        let s = try Supported(block(-20, 0, 0, 20, 6, 45).fused(with: slab))
        #expect(s.directions == [90])
        #expect(s.report.fins == 6)
        // Teeth would weld to the slope: just one per fin, touching near its lowest end.
        for fin in s.plan.fins { #expect(fin.teeth.count == 1 && fin.teeth[0].s > -3) }
        try s.verify(slope: 20)
    }

    @Test func finsCrossAnArch() throws {
        let part = try block(-25, -15, 0, 25, 15, 35)
            .cut(by: Shape.cylinder(base: Plane(origin: Vec3(0, -16, 5), normal: .unitY, xDir: .unitX), radius: 20, height: 32))
            .cut(by: block(-20, -16, -1, 20, 16, 5))
        let s = try Supported(part)
        #expect(s.directions == [0])
        #expect(abs(s.plan.fins.map(\.line.offset).max()! - 14.6) < 0.01)
        try s.verify(slope: 36, tolerance: 0.015)
    }

    @Test func aBellyHasAFinUnderItsLowestPoint() throws {
        let part = try Shape.sphere(center: Vec3(0, 0, 20), radius: 15).fused(with: block(-3, 10, 0, 3, 16, 20))
        let s = try Supported(part)
        #expect(s.map.regions.contains { !$0.islands.isEmpty })
        let lowest = s.plan.fins.flatMap(\.teeth).map { simd_length(SIMD2(p: $0.point)) }.min()
        #expect(try #require(lowest) < 0.05)
        try s.verify(slope: 36, tolerance: 0.02)
    }

    @Test func aHornGetsAFinUnderItsTip() throws {
        // Hangs from a bracket, 10° half angle: far too steep to be an overhang, but it starts in the air.
        let horn = try Shape.cone(base: Plane(origin: Vec3(0, -15, 12), normal: .unitZ, xDir: .unitX), radius1: 0, radius2: 3, height: 17)
        let part = try block(-10, 0, 0, 10, 5, 40).fused(with: block(-1.5, -19, 29, 1.5, 1, 34)).fused(with: horn)
        let s = try Supported(part)
        let tip = try #require(s.plan.fins.flatMap(\.teeth).min { simd_distance($0.point, SIMD3(0, -15, 12)) < simd_distance($1.point, SIMD3(0, -15, 12)) })
        #expect(simd_distance(tip.point, SIMD3(0, -15, 12)) < 0.05)
        let fin = try #require(s.plan.fins.first { $0.teeth.contains(tip) })
        #expect(fin.to - fin.from >= 4 - 1e-6)
        // It cups the tip but doesn't climb the horn.
        #expect(fin.top < 12.5)
        try s.verify(slope: 80, tolerance: 0.02)
    }

    /// Nearer than 0.8 mm a squashed first layer joins a foot with the wall or the next foot.
    @Test func feetKeepClear() throws {
        let s = try Supported(shelf(width: 60, depth: 19))
        let feet = s.plan.fins.flatMap { fin in fin.feet.map { (fin: fin, foot: $0) } }
        #expect(feet.count == 9 && feet.allSatisfy { max($0.fin.line.point($0.foot.from).y, $0.fin.line.point($0.foot.to).y) <= -0.8 + 1e-6 })
        for (a, b) in zip(feet, feet.dropFirst()) { #expect(abs(a.fin.line.offset - b.fin.line.offset) - (a.foot.width + b.foot.width) / 2 >= 0.8 - 1e-6) }
    }

    /// Crossed fins under a small round thing high up are a stick: it gets a foot to stand on.
    @Test func aStickGetsAWideFoot() throws {
        let part = try block(-20, 20, 0, 20, 26, 76).fused(with: block(-3, 0, 66, 3, 21, 72)).fused(with: Shape.sphere(center: Vec3(0, -4, 66), radius: 6))
        let s = try Supported(part)
        try s.verify(slope: 36, tolerance: 0.02)
        let stick = try #require(s.plan.fins.first { $0.teeth.contains { simd_distance(SIMD2(p: $0.point), SIMD2(0, -4)) < 0.1 } })
        #expect(stick.feet.contains { $0.width > 14 && $0.to - $0.from > 14 })
    }

    @Test func aFinStandsOnThePartBelow() throws {
        let part = try shelf(width: 40, depth: 30, z: 36).fused(with: block(-20, -34, 0, 20, 1, 8))
        let s = try Supported(part)
        // On wide toes, not on a hinge, with arches from one to the next.
        let toes = s.plan.fins.flatMap(\.feet).filter(\.isToe)
        #expect(toes.count == s.report.footTeeth && toes.allSatisfy { $0.width > 1 && abs($0.bottom - 8) < 1e-6 })
        // Narrowest where they touch, so that's where they break.
        #expect(toes.allSatisfy { $0.outline[1].x < $0.outline[3].x && $0.outline[4].y - $0.bottom > 3 })
        #expect(s.report.footTeeth > 0)
        #expect(s.plan.fins.contains { $0.bottom < 8.2 + 1e-6 && $0.footTeeth.contains { abs($0.point.z - 8) < 1e-6 } })
        try s.verify()
    }

    /// Two bodies that overlap read as one: no fin stands inside, and both count.
    @Test func overlappingBodiesAreOneOverhang() throws {
        let s = try Supported([shelf(width: 60, depth: 12), block(-30, -24, 30, 30, -8, 35)])
        #expect(s.map.regions.count == 1 && s.report.regions.count == 2)
        #expect(abs(s.report.regions.reduce(0) { $0 + $1.area } - 60 * 24) < 10)
        #expect(s.directions == [90])
        #expect(s.plan.fins.allSatisfy { abs($0.from + 24) < 1e-3 && abs($0.to + 0.4) < 1e-3 })
        try s.verify()
    }

    /// As wide as it is deep: the triangles' shared edge runs over the middles of the map's cells.
    @Test func aSquareShelfCountsWholeAndIsHeld() throws {
        let s = try Supported(block(-26, -20, 0, -14, 20, 30).fused(with: block(-26, -20, 24, 26, 20, 30)))
        #expect(s.report.regions.count == 1 && abs(s.report.regions[0].area - 1600) < 0.5)
        #expect(s.warnings.isEmpty)
        try s.verify()
    }

    @Test func anLShapedShelfHasFinsUnderBothSides() throws {
        let s = try Supported(shelf(width: 60, depth: 20).fused(with: block(-30, -40, 30, -10, -19, 35)))
        #expect(s.directions == [0])
        #expect(s.plan.fins.contains { abs($0.line.offset + 39.6) < 1e-6 } && s.plan.fins.contains { abs($0.line.offset + 19.6) < 1e-6 })
        try s.verify()
    }

    @Test(arguments: [30.03, 30.1, 30.17])
    func anyHeightWorks(z: Double) throws {
        let s = try Supported(shelf(width: 30, depth: 12, z: z))
        #expect(s.plan.fins.allSatisfy { abs($0.top - z) < 1e-5 && abs($0.body.map(\.y).max()! - z + 0.2) < 2e-4 })
        try s.verify()
    }

    @Test func nothingHasToBeSquareToTheAxes() throws {
        let part = try shelf(width: 60, depth: 19).transformed(.rotation(axis: .unitZ, angle: 33 * .pi / 180, origin: Vec3(5, 3, 0)))
        let s = try Supported(part)
        #expect(s.directions == [123])
        #expect(s.report.fins == 9)
        try s.verify(tolerance: 5e-3)
    }

    @Test func aDiscIsHeldAllRound() throws {
        let part = try Shape.cylinder(base: .xy, radius: 5, height: 31)
            .fused(with: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 30), normal: .unitZ, xDir: .unitX), radius: 25, height: 5))
        let s = try Supported(part)
        #expect(s.warnings.isEmpty)
        try s.verify(tolerance: 0.02)
    }

    /// Fins too high to stand alone are tied, in groups to break off by hand.
    @Test func tallFinsHoldEachOther() throws {
        let part = try block(-20, -18, 0, 20, 18, 4).fused(with: block(-15, -10, 0, -1, 10, 116)).fused(with: block(-15, -10, 110, 65, 10, 116))
        let s = try Supported(part)
        #expect(s.report.fins == 9 && s.report.pieces.count == 4, "\(s.plan.pieces.map { ($0.fins.count, $0.ties.count, $0.stiffness, $0.hold) })")
        for piece in s.plan.pieces {
            #expect(piece.fins.count <= 3 && (piece.fins.count == 1) == piece.ties.isEmpty)
            // The last stretch is free to flex.
            #expect(piece.ties.allSatisfy { $0.outline.map(\.y).max()! <= 110 - 9 })
        }
        try s.verify()
    }

    /// 3·E·I / H³ of a sheet 19 long, 0.8 thick and 29.8 high (the last 0.2 is a tooth).
    @Test func aSheetPushesBackAsItShould() throws {
        let s = try Supported(shelf(width: 60, depth: 19))
        let expected = 3 * 3000 * (18.6 * 0.8 * 0.8 * 0.8 / 12) / (29.8 * 29.8 * 29.8)
        #expect(s.plan.pieces.allSatisfy { abs($0.stiffness - expected) < expected * 0.02 })
        #expect(abs(try #require(s.report.stiffness) - expected) < expected * 0.02)
    }

    /// One tall fin with nothing beside it gets a wall across it.
    @Test func aLoneTallFinIsBraced() throws {
        let part = try block(-10, 0, 0, 10, 8, 90).fused(with: block(-3, -14, 80, 3, 1, 90))
        let s = try Supported(part, [.spacing: 12])
        #expect(s.report.pieces.count == 1)
        try s.verify()
    }

    @Test func keepsTheSideGapToo() throws {
        let s = try Supported(shelf(width: 60, depth: 19), [.gap: 1, .sideGap: 0.5, .toothSpacing: 8, .direction: 0])
        #expect(s.directions == [0])
        try s.verify()
    }

    @Test func followsItsValues() throws {
        let part = try shelf(width: 60, depth: 19)
        let s = try Supported(part, [.spacing: 5, .thickness: 1.2, .toothWidth: 1, .toothSpacing: 4, .foot: 0, .direction: 45])
        #expect(s.directions == [45])
        #expect(s.plan.fins.allSatisfy { $0.feet.isEmpty && $0.thickness == 1.2 })
        try s.verify()
        #expect(try Supported(part, [.angle: 89]).report.fins == 9)
        // Never wider than leaves a side gap to the next.
        let wide = try Supported(part, [.foot: 12])
        #expect(wide.plan.fins.flatMap(\.feet).allSatisfy { $0.width <= 7.4 - 0.8 + 1e-6 })
        try wide.verify()
    }

    /// Under a ball on a stem the fins stand in a star around it: tied, or with feet that run into each other. They
    /// join into sound solids, whatever the stem's size, and nothing of them is in the stem.
    @Test(arguments: [(8.0, 30.0, 50.0), (8, 40, 50), (8, 60, 50), (6, 30, 50), (6, 60, 50), (5, 40, 70), (5, 40, 50)]) func aStarAroundAStemIsSound(size: (stem: Double, height: Double, ball: Double)) throws {
        let part = try Shape.cylinder(base: .xy, radius: size.stem / 2, height: size.height)
            .fused(with: Shape.sphere(center: Vec3(0, 0, size.height + size.ball * 0.4), radius: size.ball / 2))
        let fins = try Braced(part, .off), shape = try #require(fins.shape)
        #expect(shape.isValid && shape.solidCount == fins.plan.pieces.count)
        #expect(try (part.common(with: shape).volume) < 0.1 * Double(fins.report.teeth))
        let check = MeshCheck.check(try shape.tessellate(linearDeflection: 0.01, angularDeflection: 0.1))
        #expect(check.passes, "\(check)")
    }
}
