import FilletKernel
import Foundation
import Testing
import simd

@testable import FilletCore

/// A part, the braces it gets, and everything about them that can be measured.
struct Braced {
    var parts: [Shape]
    var bodies: [EvaluatedBody]
    var report: SupportsReport
    var warnings: [String]
    var columns: SolidColumns
    var plan: SupportPlan
    var shape: Shape?

    init(_ parts: [Shape], _ braces: Supports.Braces = .on, _ values: [SupportsValue: Expr] = [:], bed: SIMD2<Double>? = nil) throws {
        self.parts = parts
        var step = Supports(values)
        step.braces = braces
        bodies = parts.enumerated().map { i, shape in EvaluatedBody(ref: BodyRef(UUID()), name: "Body \(i + 1)", shape: shape, lastFeature: UUID()) }
        var engine = SupportEngine()
        let made = try engine.fins(under: bodies, step, picked: nil, step.settings(using: .empty), bedSize: bed)
        (report, warnings, shape, plan) = (made.report, made.warnings, made.shape, made.plan)
        columns = engine.overhangs(of: bodies, step, picked: nil, angle: 60).columns
    }

    init(_ part: Shape, _ braces: Supports.Braces = .on, _ values: [SupportsValue: Expr] = [:], bed: SIMD2<Double>? = nil) throws {
        try self.init([part], braces, values, bed: bed)
    }

    var braces: SupportsReport.Braces? { report.bracing.first?.braces }

    /// Checks the solids with the kernel: sound, on the bed, both gaps kept, in the part only with the
    /// teeth, and every side of a frame free to go straight out.
    func verify(tolerance: Double = 0.02, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let all = try #require(shape, sourceLocation: sourceLocation)
        #expect(all.isValid && all.solidCount == plan.pieces.count + plan.frames.flatMap(\.pieces).count, sourceLocation: sourceLocation)
        #expect(MeshCheck.check(try all.tessellate(linearDeflection: 0.01, angularDeflection: 0.1)).passes, sourceLocation: sourceLocation)
        #expect(report.pieces.map(\.isBrace) == plan.pieces.map { _ in false } + plan.frames.flatMap(\.pieces).map { _ in true }, sourceLocation: sourceLocation)
        #expect(abs(report.volume - all.volume) < 1e-3, sourceLocation: sourceLocation)
        try holdsAsItSays(sourceLocation: sourceLocation)
        let bed = columns.low.z
        // Fins and braces never touch, nor does one squashed first layer reach the other's.
        for frame in plan.frames.flatMap(\.pieces) where !plan.fins.isEmpty {
            let braces = try SupportBuilder.solid(frame)
            for fin in plan.fins {
                let near = try #require(braces.distance(to: SupportBuilder.solid(fin)))
                #expect(near.distance >= BraceForm.clearance - tolerance, "a brace is \(near.distance) mm from a fin at \(near.pointA)", sourceLocation: sourceLocation)
            }
        }
        for frame in plan.frames {
            for side in frame.sides {
                let plain = try side.solid(withTeeth: false, bed: bed), solid = try side.solid(withTeeth: true, bed: bed)
                #expect(abs(try #require(plain.bounds).min.z - bed) < 1e-6, sourceLocation: sourceLocation)
                for part in parts {
                    let near = try #require(part.distance(to: plain))
                    #expect(near.distance >= BraceForm.gap - tolerance, "a brace is \(near.distance) mm from the part at \(near.pointA)", sourceLocation: sourceLocation)
                    let low = try #require(part.distance(to: plain.common(with: slab(from: bed, to: bed + 0.5))))
                    #expect(low.distance >= BraceForm.clearance - tolerance, "its foot is \(low.distance) mm from the part at \(low.pointA)", sourceLocation: sourceLocation)
                    // Straight out, a bit at a time. Another part has left the bed by then.
                    for away in [0.25, 0.5, 1, 2, 4, 8, 16, 32, 64] {
                        let moved = try solid.translated(by: Vec3(side.way.x * away, side.way.y * away, 0))
                        let inside = part === parts[0] ? (try? part.common(with: moved).volume) ?? 0 : 0
                        #expect(inside < 1e-3, "\(inside) mm³ in the way after \(away) mm towards \(side.way)", sourceLocation: sourceLocation)
                    }
                }
                let inside = parts.reduce(0) { $0 + ((try? $1.common(with: solid).volume) ?? 0) }
                let contact = side.braces.reduce(0) { sum, b in
                    sum + Double(b.teeth.count) * (b.narrowTeeth.isEmpty ? BraceForm.toothHeight * BraceForm.thickness : BraceForm.slimToothHeight * BraceForm.slimToothWidth)
                }
                #expect(inside > contact * BraceForm.toothDepth * 0.3 && inside < contact * BraceForm.deepestTooth, "\(contact) mm² of teeth, \(inside) mm³ in the part", sourceLocation: sourceLocation)
            }
        }
    }

    /// The hold in the report, against one measured on the solids themselves: part and frame together, followed
    /// from the bed up, every piece that is loose at some height by itself. What the report counts of a single
    /// pair may be less, never more.
    func holdsAsItSays(sourceLocation: SourceLocation = #_sourceLocation) throws {
        for (frame, bracing) in zip(plan.frames, report.bracing.filter { $0.braces != nil }.sorted { $0.braces!.pieces.lowerBound < $1.braces!.pieces.lowerBound }) {
            let pieces = try frame.pieces.map { try SupportBuilder.solid($0) }, own = bracing.bodies.compactMap { ref in bodies.firstIndex { $0.ref == ref } }
            let meshes = try (own.map { parts[$0] } + pieces).map { try $0.tessellate(linearDeflection: 0.015, angularDeflection: 0.15) }
            let together = StandingPart.parts(of: meshes, on: report.pieces.compactMap(\.prop)), hold = together.flatMap(\.stances).map(\.hold).min() ?? 0
            #expect(together.count == 1, "part and frame are \(together.count) loose things", sourceLocation: sourceLocation)
            let said = try #require(bracing.braces).hold
            #expect(said <= hold * 1.12, "it says \(said), and holds \(hold)", sourceLocation: sourceLocation)
            let loose = try heldLoose(own.map { parts[$0] }, by: frame, pieces)
            #expect(said <= loose * 1.12, "it says \(said), and a loose piece holds \(loose)", sourceLocation: sourceLocation)
        }
    }

    /// The least that a piece holds while it is still loose, or that one of several letters does, measured on the
    /// solids: with the plates that touch it, and what the frame has within 8 mm of those. They hold the bed as one with
    /// it when it falls the way a plate stands. When it falls square to all of them they push back by bending.
    private func heldLoose(_ own: [Shape], by frame: BraceFrame, _ pieces: [Shape]) throws -> Double {
        func mesh(_ shape: Shape) throws -> Mesh { try shape.tessellate(linearDeflection: 0.015, angularDeflection: 0.15) }
        func parts(_ shapes: [Shape]) throws -> [StandingPart] { StandingPart.parts(of: try shapes.map(mesh), on: report.pieces.compactMap(\.prop)) }
        /// Of the first shape and all that hangs together with it.
        func standing(_ shapes: [Shape]) throws -> Standing {
            let found = try parts(shapes).first { $0.bodies.contains(0) }, whole = found?.stages.first(where: \.isWhole)
            return try #require(whole).standing
        }
        /// What the frame has beside a plate.
        func strip(_ b: BraceFrame.Brace, _ room: Double) throws -> [Shape] {
            let half = b.line.across * (BraceForm.thickness / 2 + room), a = b.line.point(b.from - 1.5), c = b.line.point(b.foot + 1)
            let box = try Shape.prism([a - half, c - half, c + half, a + half].map { Vec3($0.x, $0.y, frame.bed - 1) }, sweep: Vec3(0, 0, b.height + 2))
            return pieces.compactMap { try? $0.common(with: box) }.filter { $0.volume > 1e-3 }
        }
        let plates = try frame.braces.map { (brace: $0, plate: try strip($0, 0), near: try strip($0, 8)) }
        let found = try parts(own)
        var least = Double.infinity
        for part in found where found.count == 1 || part.worst.isUnsafe {
            for stage in part.stages where !stage.isWhole || found.count > 1 {
                let box = try block(stage.low.x - 0.01, stage.low.y - 0.01, frame.bed - 1, stage.high.x + 0.01, stage.high.y + 0.01, frame.bed + stage.standing.height - 0.01)
                // A stage's box can have another loose piece in it, where both are under the same ceiling.
                let middle = stage.standing.footprint.middle
                let piece = part.bodies.sorted().compactMap { try? own[$0].common(with: box) }.flatMap { $0.solids() }.filter { solid in
                    guard let bounds = solid.bounds, solid.volume > 1e-3 else { return false }
                    return found.count > 1 || (bounds.min.x...bounds.max.x).contains(middle.x) && (bounds.min.y...bounds.max.y).contains(middle.y)
                }
                guard !piece.isEmpty else { continue }
                let touching = plates.filter { p in p.plate.contains { plate in piece.contains { ((try? $0.common(with: plate).volume) ?? 0) > 1e-3 } } }
                guard !touching.isEmpty else { continue }
                let alone = try standing(piece), one = try standing(piece + touching.flatMap(\.near))
                for way in touching.flatMap({ [$0.brace.line.along, $0.brace.line.across] }).flatMap({ [$0, -$0] }) {
                    let row = touching.map { simd_dot($0.brace.line.point(0), way) }
                    let bends = row.max()! - row.min()! < 15 && touching.allSatisfy { abs(simd_dot($0.brace.line.along, way)) < 0.5 }
                    let push = !bends ? 0 : touching.reduce(0) { sum, p in
                        let height = p.plate.compactMap(\.bounds).reduce(0) { max($0, $1.max.z - frame.bed) }, depth = p.plate.reduce(0) { $0 + $1.volume } / 1.6 / height
                        return sum + 3 * 2400 * depth * pow(1.6, 3) / 12 / (height * height) * min(height / alone.height, 1)
                    }
                    let foot = bends ? alone : one
                    least = min(least, (foot.takes(foot.footprint.modulus(towards: way)) + push) / foot.tips(towards: way))
                }
            }
        }
        return least
    }

    /// Every piece of the frame has a free way out, straight away from the part, a millimetre at a time from
    /// the bed up: past the part, past the other pieces and past the fins, which still stand.
    func everyPieceComesOff(sourceLocation: SourceLocation = #_sourceLocation) throws {
        let bed = columns.low.z, frame = try #require(plan.frames.first, sourceLocation: sourceLocation)
        let fins = try plan.fins.map { try SupportBuilder.solid($0) }, sides = try frame.sides.map { try $0.solid(withTeeth: true, bed: bed) }
        let size = try sides.compactMap(\.bounds).reduce(0) { max($0, ($1.max - $1.min).length) } + #require(parts[0].bounds.map { ($0.max - $0.min).length })
        // First someone pushes each plate sideways near its top until its teeth let go: there is room for that.
        let plates = try frame.braces.map { b in
            let top = b.body.map(\.y).max()!
            return (b, try Shape.prism(b.body.map { let p = b.line.point($0.x) - b.line.across * (BraceForm.thickness / 2); return Vec3(p.x, p.y, $0.y) },
                                       sweep: Vec3(b.line.across.x * BraceForm.thickness, b.line.across.y * BraceForm.thickness, 0))
                .common(with: slab(from: (bed + top) / 2 + 1, to: top + 1)))
        }
        for (i, (brace, upper)) in plates.enumerated() {
            func pushed(_ push: Double) throws -> Shape { try upper.translated(by: Vec3(brace.line.across.x * push, brace.line.across.y * push, 0)) }
            // The part may be right beside it on one side: then it goes the other way.
            let free = try [-1.0, 1].contains { side in try [1.0, 2].allSatisfy { ((try? parts[0].common(with: pushed(side * $0)).volume) ?? 0) < 1e-3 } }
            #expect(free, "the part is on both sides of a brace at \(brace.line.point(brace.from))", sourceLocation: sourceLocation)
            for push in [-2.0, -1, 1, 2] {
                let moved = try pushed(push)
                for (what, thing) in parts.dropFirst().map({ ("another part", $0) }) + fins.map({ ("a fin", $0) }) + plates.indices.filter({ $0 != i }).map({ ("another brace", plates[$0].1) })
                where ModelEvaluator.boundsOverlap(moved, thing) {
                    #expect((try? moved.common(with: thing).volume) ?? 0 < 1e-3, "\(what) is beside a brace at \(brace.line.point(brace.from))", sourceLocation: sourceLocation)
                }
            }
        }
        for (i, side) in frame.sides.enumerated() {
            let others = sides.indices.filter { $0 != i }.map { sides[$0] }
            for away in stride(from: 0.25, to: size, by: 1) {
                let moved = try sides[i].translated(by: Vec3(side.way.x * away, side.way.y * away, 0))
                for (what, thing) in [("the part", parts[0])] + others.map({ ("another piece", $0) }) + fins.map({ ("a fin", $0) }) where ModelEvaluator.boundsOverlap(moved, thing) {
                    let inside = (try? moved.common(with: thing).volume) ?? 0
                    #expect(inside < 1e-3, "\(what) is in the way after \(away) mm towards \(side.way): \(inside) mm³", sourceLocation: sourceLocation)
                }
            }
        }
    }

    private func slab(from low: Double, to high: Double) throws -> Shape { try block(-500, -500, low, 500, 500, high) }
}

extension BraceFrame.Side {
    func solid(withTeeth: Bool, bed: Double) throws -> Shape {
        try SupportBuilder.solid(BraceFrame(sides: [self], necks: [], bed: bed), withTeeth: withTeeth)
    }
}

@Suite("Braces")
struct BracesTests {
    /// An arch standing upright on two legs, like a gate.
    static func arch(depth: Double = 10) throws -> Shape {
        try block(-40, 0, 0, -30, depth, 70).fused(with: block(30, 0, 0, 40, depth, 70)).fused(with: block(-40, 0, 60, 40, depth, 70))
    }

    private func cylinder(_ x: Double, _ y: Double, _ z: Double, radius: Double, height: Double) throws -> Shape {
        try Shape.cylinder(base: Plane(origin: Vec3(x, y, z), normal: .unitZ, xDir: .unitX), radius: radius, height: height)
    }

    /// Each leg stands loose until they meet, so each gets a pair.
    @Test func anArchGetsAPairAtEveryLeg() throws {
        let s = try Braced(Self.arch(), .automatic)
        let braces = try #require(s.braces), part = s.report.bracing[0]
        #expect(part.alone.risk == .likely && part.alone.looseUntil == 60)
        #expect(s.plan.frames[0].braces.allSatisfy { b in b.teeth.contains { $0.point.z < 8 } })
        #expect(braces.count == 4 && braces.directions == [90, 270])
        #expect(s.plan.frames[0].braces.allSatisfy { b in b.teeth.allSatisfy { abs(abs($0.point.x) - 35) < 4 } })
        // The sizes of the frame that held: 57 % high, a foot as deep as 57 % of that, a tooth every 8 mm.
        #expect(abs(braces.height - 70 * 0.57) < 1 && braces.foot > braces.height * 0.55 && braces.teeth == 4 * 5)
        #expect(braces.hold >= BraceForm.aim && s.warnings.isEmpty, "\(braces) \(s.warnings)")
        try s.verify()
    }

    /// A leg that is still loose only has its own plates, however far the frame goes on: rails bend along. The step says
    /// so when that is little, like for a high leg with fins on its other sides.
    @Test func aLooseLegOnlyHasItsOwnPlates() throws {
        let arch = try Braced(Self.arch(), .on).braces!, solid = try Braced(block(-40, 0, 0, 40, 10, 70), .on).braces!
        #expect(arch.hold > 4.5 && arch.hold < 5.3 && solid.hold > 3 * arch.hold, "\(arch.hold), \(solid.hold)")
        let table = try block(-15, -20, 0, 15, 20, 108).fused(with: block(57, -4, 0, 63, 4, 100)).fused(with: block(14, -20, 100, 63, 20, 108))
        let s = try Braced(table, .automatic), hold = try #require(s.braces).hold
        #expect(s.report.bracing[0].alone.isLeg && hold > Stance.possible && hold < BraceForm.aim)
        #expect(s.warnings.contains { $0.contains("less firmly than Fillet aims for") }, "\(hold) \(s.warnings)")
        try s.holdsAsItSays()
    }

    /// The rail through a row of plates stands a third of the way to the outer one, or half-way when a foot of the part
    /// is there.
    @Test(arguments: [(0.0, 1.0 / 3), (8.0, 1.0 / 2)]) func theInnerRailStandsCloseToThePart(foot: Double, place: Double) throws {
        let part = foot > 0 ? try Self.arch().fused(with: block(-31, -foot, 0, 31, 10 + foot, 4)) : try Self.arch()
        let s = try Braced(part, .on), frame = try #require(s.plan.frames.first)
        for side in frame.sides {
            let inner = try #require(side.rails.first { $0.height == BraceForm.innerRailHeight }), root = side.braces.map(\.from).max()!, end = side.braces.map(\.to).max()!
            #expect(abs(abs(simd_dot(inner.line.point(0), side.way) - simd_dot(side.braces[0].line.point(root), side.way)) - (end - root) * place) < 0.01, "\(inner) \(root) \(end)")
        }
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Its walls are thin the other way than an arch's legs: braces stand against their broad sides, not at
    /// some angle between those and the narrow ones, where the fins are in the way.
    @Test func aBridgeIsBracedAgainstItsWalls() throws {
        let part = try block(-33, -13, 0, -28, 13, 45).fused(with: block(28, -13, 0, 33, 13, 45)).fused(with: block(-33, -13, 41, 33, 13, 45))
        let s = try Braced(part, .automatic)
        #expect(s.report.fins > 0 && s.braces?.directions == [0, 180], "\(s.report.bracing)")
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Legs that lean in: a brace stands where it touches its leg from the first tooth to the last, not in the
    /// middle of all the leg comes past.
    @Test func aLeaningLegIsHeldFromTheBedUp() throws {
        func leg(_ side: Double) throws -> Shape {
            try Shape.prism([Vec3(side * 52, 0, 0), Vec3(side * 38, 0, 0), Vec3(side * 17, 0, 88), Vec3(side * 31, 0, 88)], sweep: Vec3(0, 7, 0))
        }
        let s = try Braced(leg(-1).fused(with: leg(1)).fused(with: block(-31, 0, 74, 31, 7, 88)), .automatic)
        #expect(s.report.bracing[0].alone.looseUntil != nil)
        // One at each leg at least, with teeth from down low.
        let braces = s.plan.frames[0].braces, legs = braces.filter { b in (b.teeth.map(\.point.z).min() ?? .infinity) < 12 }
        #expect(legs.contains { $0.line.point(0).x > 20 } && legs.contains { $0.line.point(0).x < -20 }, "\(braces.map { ($0.line.point(0).x, $0.teeth.map(\.point.z)) })")
        #expect(try #require(s.braces).hold >= BraceForm.aim)
        try s.verify()
        try s.everyPieceComesOff()
    }

    @Test func aStandingLetterIsHeld() throws {
        let s = try Braced(block(-25, 0, 0, -13, 6, 80).fused(with: block(-25, 0, 0, 25, 6, 12)), .automatic)
        // One pair at its stem, since two would stand in each other's way, and a low one at the end of its foot.
        let places = Set(s.plan.frames[0].braces.map { $0.line.point(0).x.rounded() }).sorted(), braces = try #require(s.braces)
        #expect(braces.hold >= BraceForm.aim && braces.count == 4 && places.count == 2 && places[0] < -15 && places[1] > 15, "\(places)")
        try s.verify()
    }

    /// Pairs near both ends, and no farther apart than asked in between.
    @Test(arguments: [nil, 20.0]) func aThinPlateGetsRowsOfPairs(spacing: Double?) throws {
        let s = try Braced(block(-60, 0, 0, 60, 3, 60), .automatic, spacing.map { [.braceSpacing: Expr($0)] } ?? [:])
        let places = Set(s.plan.frames[0].braces.map { ($0.line.point(0).x * 10).rounded() / 10 }).sorted()
        #expect(places[0] < -50 && places[places.count - 1] > 50)
        for (a, b) in zip(places, places.dropFirst()) { #expect(b - a <= (spacing ?? BraceForm.spacing) + 1) }
        #expect(places.count == (spacing == nil ? 5 : 7), "\(places)")
        try s.verify()
    }

    /// Around a hub, past a window, at a ring that stands on its edge and with fins on the same side: every
    /// piece of the frame goes straight out, and nothing of it goes through a hole.
    @Test(arguments: ["hub", "window", "ring", "fins", "slim"]) func everyPieceHasAWayOut(part: String) throws {
        let y = { (d: Double) in Plane(origin: Vec3(0, d, 34), normal: .unitY, xDir: .unitX) }
        let shape = switch part {
        case "hub": try block(-35, 0, 0, 35, 5, 75).fused(with: cylinder(0, 2.5, 0, radius: 11, height: 9))
        case "window": try block(-40, 0, 0, 40, 5, 80).cut(by: block(-20, -1, 12, 20, 6, 52))
        case "ring": try Shape.cylinder(base: y(0), radius: 35, height: 6).cut(by: Shape.cylinder(base: y(-1), radius: 24, height: 8)).cut(by: block(-50, -10, -5, 50, 20, 0))
        case "fins": try block(-30, 0, 0, 30, 5, 80).fused(with: block(-12, -14, 60, 12, 1, 64))
        default: try cylinder(0, 0, 0, radius: 5, height: 90)
        }
        let s = try Braced(shape, .on), braces = try #require(s.braces)
        #expect((part != "fins" || s.report.fins > 0) && (part == "slim") == (braces.directions.count == 4), "\(s.report.bracing)")
        #expect(part != "fins" || braces.directions.count == 2)
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// A tooth as wide as the plate could break a thin rod before it lets go: that gets small ones.
    @Test(arguments: [5.0, 6.5, 8]) func aThinRodGetsSmallTeeth(across: Double) throws {
        for shape in [try cylinder(0, 0, 0, radius: across / 2, height: 60), try block(0, 0, 0, across, across, 60)] {
            let s = try Braced(shape, .automatic)
            #expect(s.braces?.directions.count == 4)
            #expect(s.plan.frames[0].braces.allSatisfy { ($0.narrowTeeth.count == $0.teeth.count) == (across < BraceForm.slim) })
            try s.verify()
            try s.everyPieceComesOff()
        }
        // Thin one way only it is pushed along its strong way.
        #expect(try Braced(block(0, 0, 0, 60, 3, 60)).plan.frames[0].braces.allSatisfy { $0.narrowTeeth.isEmpty })
    }

    /// Someone pushes each brace sideways to loosen it, so none stands in a groove when there is another place.
    @Test func leavesRoomToPushSideways() throws {
        let ribs = try [-32.0, -26, -3, 3, 26, 32].reduce(block(-40, 0, 0, 40, 5, 80)) { try $0.fused(with: block($1 - 0.75, -6, 0, $1 + 0.75, 1, 80)) }
        let s = try Braced(ribs, .automatic)
        #expect(s.braces != nil)
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Profiles with inside corners, where plates of two sides would stand in the same corner and cross. Whatever
    /// comes of the braces, the fins stay.
    @Test(arguments: ["L", "T", "+"], [(20.0, 2.0), (25, 3)]) func anInsideCornerTakesOnePlate(profile: String, size: (across: Double, thick: Double)) throws {
        let (w, t) = size, h = 90.0
        let part = switch profile {
        case "L": try block(0, 0, 0, w, t, h).fused(with: block(0, 0, 0, t, w, h))
        case "T": try block(-w / 2, 0, 0, w / 2, t, h).fused(with: block(-t / 2, 0, 0, t / 2, w, h))
        default: try block(-w / 2, -t / 2, 0, w / 2, t / 2, h).fused(with: block(-t / 2, -w / 2, 0, t / 2, w / 2, h))
        }
        let ledge = try part.fused(with: block(0, -14, h - 4, w / 2, t, h))
        for (shape, hasLedge) in [(part, false), (ledge, true)] {
            let s = try Braced(shape, .automatic)
            #expect(s.braces != nil && (s.report.fins > 0) == hasLedge, "\(s.report.bracing)")
            try s.verify()
            try s.everyPieceComesOff()
        }
    }

    /// A heavy ball on a stem as thin as this: no brace gets to it low enough. So there are none, and the reason is
    /// the part itself.
    @Test func aBallOnAThinStemCantBeHelped() throws {
        let ball = try Shape.cylinder(base: .xy, radius: 4, height: 30).fused(with: Shape.sphere(center: Vec3(0, 0, 50), radius: 25))
        let s = try Braced(ball, .on)
        #expect(s.report.bracing.map(\.outcome) == [.impossible(.tooSmall)] && s.plan.frames.isEmpty && s.report.fins > 0, "\(s.report.bracing)")
        #expect(s.warnings.contains { $0.contains("too small a foot") }, "\(s.warnings)")
    }

    /// On a point braces keep a part upright, but its first layers are too thin to print: the step says so.
    @Test func saysThatAPointHardlyPrints() throws {
        let cone = try Shape.cone(base: .xy, radius1: 0, radius2: 20, height: 60), cut = try cone.cut(by: block(-30, -30, -1, 30, 30, 5))
        let s = try Braced(cone, .automatic), flat = try Braced(cut, .automatic)
        #expect(s.report.bracing[0].alone.risk == .likely && s.braces != nil && s.warnings.contains { $0.contains("stands on a point") }, "\(s.report.bracing) \(s.warnings)")
        #expect(flat.braces != nil && !flat.warnings.contains { $0.contains("point") }, "\(flat.report.bracing) \(flat.warnings)")
    }

    /// A round boss through a plate makes its outline lean, seen from above. The braces still stand square to the plate,
    /// so every tooth touches it over its full width.
    @Test(arguments: [(60.0, 5.0, 80.0, 18.0), (120, 5, 90, 30), (50, 8, 90, 24)])
    func aBossDoesntTurnTheBraces(width: Double, thick: Double, height: Double, boss: Double) throws {
        let round = try Shape.cylinder(base: Plane(origin: Vec3(width / 2, thick / 2 - boss / 2, 22), normal: .unitY, xDir: .unitX), radius: boss / 2, height: boss)
        for degrees in [0.0, 30] {
            let part = try block(0, 0, 0, width, thick, height).fused(with: round).transformed(.rotation(axis: .unitZ, angle: degrees * .pi / 180, origin: Vec3(0, 0, 0)))
            let s = try Braced(part, .on), braces = try #require(s.braces)
            #expect(Set(braces.directions.map { ($0 + 360 - degrees).truncatingRemainder(dividingBy: 180).rounded() }) == [90], "\(braces.directions)")
            let inside = try #require(s.shape).common(with: part).volume, wide = s.plan.frames[0].braces.allSatisfy { $0.narrowTeeth.isEmpty } ? BraceForm.thickness * BraceForm.toothHeight : BraceForm.slimToothWidth * BraceForm.slimToothHeight
            #expect(inside > 0.97 * Double(braces.teeth) * wide * BraceForm.toothDepth, "\(inside) mm³ of \(braces.teeth) teeth")
            try s.verify()
        }
    }

    private func fins(_ engine: inout SupportEngine, _ shapes: [Shape], spacing: Double = 8) throws -> SupportsReport {
        let step = Supports([.spacing: Expr(spacing)]), bodies = shapes.map { EvaluatedBody(ref: BodyRef(UUID()), name: "", shape: $0, lastFeature: UUID()) }
        return try engine.fins(under: bodies, step, picked: nil, step.settings(using: .empty)).report
    }

    /// Fins that the kernel can't build don't take the braces along, and the overhang says why it has none. Alone they are
    /// an error, as they were before there were braces.
    @Test func bracesStayWhenTheFinsCantBeMade() throws {
        let wall = try block(40, 0, 0, 80, 4, 80), x = -17.05753803253174, y = 38.93449306488037
        let hanging = try block(x - 1.5156365633010864, y - 14.991252905130386, 32.04390048980713, x + 1.5156365633010864, y + 14.991252905130386, 73.19299125671387)
        let values: [SupportsValue: Expr] = [.direction: 37.631290555000305]
        let s = try Braced([wall, hanging], .automatic, values)
        #expect(s.report.fins == 0 && s.report.regions.contains { $0.outcome == .leftOut(.failed) }, "\(s.report.regions)")
        #expect(s.braces != nil && s.warnings.contains { $0.contains("Fillet couldn't make fins for") }, "\(s.report.bracing) \(s.warnings)")
        #expect(throws: (any Error).self) { try Braced([wall, hanging], .off, values) }
    }

    /// Every step of a drag is another shape, and what is known of one holds its whole mesh: only the last few stay.
    @Test func manyEditsInARowKeepLittle() throws {
        var engine = SupportEngine()
        for k in 0..<12 {
            #expect(try fins(&engine, [block(0, 0, 0, 40, 4, 60 + Double(k) / 2)]).bracing.first?.braces != nil)
            #expect(engine.braces.known.count <= 4)
        }
        let kept = try block(0, 0, 0, 40, 4, 60)
        _ = try fins(&engine, [kept])
        let known = Set(engine.braces.known)
        _ = try fins(&engine, [kept], spacing: 7)
        #expect(Set(engine.braces.known).isSubset(of: known))
    }

    /// A plate with more parts than most: changing the fins doesn't look at any of them again.
    @Test func aPlateFullOfPartsIsLookedAtOnce() throws {
        var engine = SupportEngine()
        let parts = try (0..<54).map { k in let x = Double(k % 9) * 40, y = Double(k / 9) * 60; return try block(x, y, 0, x + 8, y + 3, 42) }
        let first = try fins(&engine, parts), known = Set(engine.braces.known)
        #expect(first.bracing.count == 54 && first.bracing.allSatisfy { $0.braces != nil } && known.count >= 54)
        let clock = ContinuousClock(), start = clock.now
        #expect(try fins(&engine, parts, spacing: 7).bracing.map(\.braces?.hold) == first.bracing.map(\.braces?.hold))
        #expect(Set(engine.braces.known) == known && clock.now - start < .seconds(5))
    }

    /// Typed higher than the part can take, the report has both heights.
    @Test func saysHowHighTheyReachWhenMoreWasTyped() throws {
        let s = try Braced(block(-30, 0, 0, 30, 4, 80), .on, [.braceHeight: 500]), braces = try #require(s.braces)
        #expect(braces.typedHeight == 500 && braces.height > 70 && braces.height <= 80, "\(braces)")
        #expect(try Braced(block(-30, 0, 0, 30, 4, 80), .on).braces?.typedHeight == nil)
    }

    /// Another part's fins and frame are in the way when they are near, and that is all: the frame of a part goes
    /// around that part and its own fins.
    @Test(arguments: [20.0, 45, 60, 90]) func anotherPartIsNotItsOwn(away: Double) throws {
        let plate = try block(-20, 0, 0, 20, 4, 80), shelf = try block(-20, away, 0, 20, away + 6, 60).fused(with: block(-20, away - 14, 52, 20, away + 1, 56))
        let alone = try Braced(plate, .automatic), s = try Braced([plate, shelf], .automatic)
        #expect(s.report.fins > 0)
        try s.verify()
        let frame = try #require(s.plan.frames.first), size = try #require(SupportBuilder.solid(frame).bounds), least = try #require(alone.shape?.bounds)
        // Unless they share one, for want of room behind the plate.
        if s.report.bracing[0].bodies.count == 1 { #expect(size.max.x - size.min.x <= least.max.x - least.min.x + 1e-6) } else { #expect(away < 30) }
        // Far enough away it is as if the other wasn't there.
        if away > 50 { #expect(s.braces?.directions.count == 2 && abs(size.max.y - least.max.y) < 1e-6) }
        // Two alike far apart, each with a frame of its own.
        let twins = try Braced([plate, block(-20 + away + 45, 0, 0, 20 + away + 45, 4, 80)], .automatic)
        #expect(twins.report.bracing.allSatisfy { $0.braces?.directions.count == 2 }, "\(twins.report.bracing)")
        try twins.verify()
    }

    /// Two thin plates behind each other keep the braces against their flat sides. In one frame that only holds
    /// their ends they would bend with its plates.
    @Test func platesApartKeepTheirOwnFrames() throws {
        let alone = try Braced(block(-30, 0, 0, 30, 5, 80), .automatic), two = try Braced([block(-30, 0, 0, 30, 5, 80), block(-30, 50, 0, 30, 55, 80)], .automatic)
        #expect(two.plan.frames.count == 2 && two.report.bracing.allSatisfy { $0.braces?.directions == [90, 270] }, "\(two.report.bracing)")
        #expect(two.report.bracing.compactMap(\.braces?.hold).min()! > 0.6 * alone.braces!.hold, "\(two.report.bracing)")
        try two.holdsAsItSays()
    }

    /// Letters in a row, so near each other that their feet would meet: one frame holds them all, with a pair at
    /// each, and comes off in two sides.
    @Test(arguments: [4.0, 8, 16]) func lettersInARowShareAFrame(gap: Double) throws {
        let row = try (0..<4).map { k in let x = Double(k) * (10 + gap); return try block(x, 0, 0, x + 10, 5, 60) }
        let s = try Braced(row, .automatic), braces = try #require(s.braces)
        #expect(s.report.bracing.count == 1 && s.report.bracing[0].bodies.count == 4 && s.plan.frames.count == 1, "\(s.report.bracing)")
        #expect(braces.directions == [90, 270] && braces.count == 8 && braces.hold >= BraceForm.aim, "\(braces)")
        for (k, _) in row.enumerated() {
            let x = Double(k) * (10 + gap)
            #expect(s.plan.frames[0].braces.count { $0.line.point(0).x > x && $0.line.point(0).x < x + 10 } == 2)
        }
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Two plates close behind each other: braces on the outsides, none in the slit between them.
    @Test func platesBehindEachOtherAreHeldFromOutside() throws {
        let s = try Braced([block(-30, 0, 0, 30, 4, 80), block(-30, 13, 0, 30, 17, 80)], .automatic)
        #expect(s.plan.frames.count == 1 && s.braces?.directions.count == 2, "\(s.report.bracing)")
        #expect(s.plan.frames[0].braces.allSatisfy { let y = $0.line.point($0.from).y; return y < 0 || y > 17 })
        try s.verify()
    }

    /// A hook: a thin plate with an arm along all of it.
    private static func hook(at height: Double) throws -> Shape { try block(-42, 0, 0, 42, 4, 80).fused(with: block(-42, -30, height, 42, 1, height + 6)) }

    /// From where its fins reach it and hold on with their teeth, a part stands on their feet too. When that holds
    /// it twice over at every moment it needs no braces.
    @Test func finsHoldWhatTheyReachInTime() throws {
        let low = try Braced(Self.hook(at: 15), .automatic), part = low.report.bracing[0]
        #expect(part.outcome == .heldByFins && part.withoutFins?.risk == .likely && part.alone.risk == .none && low.plan.frames.isEmpty, "\(part)")
        #expect(part.alone.hold >= Stance.enoughOnFins && part.alone.looseUntil == 15)
        // What they stand on is what was built: every piece by itself, against its solid.
        let feet = StandingPart.parts(of: [try #require(low.shape).tessellate(linearDeflection: 0.015, angularDeflection: 0.15)]).map(\.stages[0].standing.footprint)
        for (made, said) in zip(feet.sorted { $0.middle.x < $1.middle.x }, low.report.pieces.compactMap(\.prop?.standing.footprint).sorted { $0.middle.x < $1.middle.x }) {
            let a = made.weakest.map(\.modulus).min() ?? 0, b = said.weakest.map(\.modulus).min() ?? 0
            #expect(abs(said.area / made.area - 1) < 0.05 && abs(b / a - 1) < 0.05 && simd_distance(made.middle, said.middle) < 0.2, "\(said.area) and \(b), not \(made.area) and \(a)")
        }
        #expect(feet.count == low.report.pieces.count)
        // Asked for, it gets braces all the same.
        let asked = try Braced(Self.hook(at: 15), .on)
        #expect(asked.braces != nil)
        try asked.verify()
        // A bit higher they hold it as well, but not twice over: how thin fins bend isn't counted. Where there are
        // no braces the check says that it may tip.
        let half = try Braced(Self.hook(at: 30), .automatic)
        #expect(half.report.bracing[0].alone.hold > Stance.possible && half.report.bracing[0].alone.risk == .possible && half.braces?.hold ?? 0 >= BraceForm.aim, "\(half.report.bracing)")
        // It stands loose until those reach it, but it is all of the part and not a leg.
        #expect(half.report.bracing[0].alone.looseUntil == 30 && !half.report.bracing[0].alone.isLeg && half.braces?.oneSidedBy == .fins && half.warnings.isEmpty, "\(half.report.bracing) \(half.warnings)")
        try half.verify()
        // Up there the plate would have fallen long before.
        let high = try Braced(Self.hook(at: 72), .automatic)
        #expect(high.report.bracing[0].alone.risk == .likely && high.report.bracing[0].alone.looseUntil != nil && high.braces != nil, "\(high.report.bracing)")
        // All of it is the loose piece then: that gets pairs near both ends, not one in its middle.
        let places = high.plan.frames[0].braces.map { $0.line.point(0).x }
        #expect(places.min()! < -30 && places.max()! > 30, "\(places)")
        try high.verify()
    }

    /// Only teeth hold: not what passes close by, nor what stands around it.
    @Test func finsThatDontTouchHoldNothing() throws {
        // Over the lip along its foot they don't touch it.
        let lip = try Braced(block(-30, 0, 0, 30, 3, 80).fused(with: block(-30, -2, 0, 30, 0, 3)).fused(with: block(-30, -20, 60, 30, 0, 66)), .automatic)
        #expect(lip.report.bracing[0].alone.looseUntil == 60 && lip.report.bracing[0].alone.risk == .likely && lip.braces != nil, "\(lip.report.bracing)")
        // A loose leg beside a wide column gets a brace against its free side.
        func column(_ depth: Double, ceilingTo end: Double) throws -> Shape {
            try block(-15, -20, 0, 15, 20, 78).fused(with: block(57, -4, 0, 63, 4, 71)).fused(with: block(14, -depth, 70, end, depth, 78))
        }
        let narrow = try Braced(column(4, ceilingTo: 63), .automatic)
        #expect(narrow.report.bracing[0].alone.looseUntil == 70 && narrow.braces?.hold ?? 0 >= BraceForm.aim, "\(narrow.report.bracing)")
        try narrow.verify()
        // Under a wide ceiling that goes on past it, it still falls, and no frame gets to it between all those fins.
        let leg = try Braced(column(20, ceilingTo: 65), .automatic)
        #expect(leg.report.bracing.map(\.outcome) == [.impossible(.fins)] && leg.report.bracing[0].alone.looseUntil == 70 && leg.plan.frames.isEmpty, "\(leg.report.bracing)")
        #expect(leg.warnings.contains { $0.contains("likely to tip") }, "\(leg.warnings)")
        // What hangs down and stands on fins alone until it meets the rest is theirs to hold.
        let peg = try Braced(block(-15, -15, 0, 15, 15, 80).fused(with: block(15, -4, 72, 50, 4, 80)).fused(with: block(42, -4, 12, 50, 4, 74)), .automatic)
        #expect(peg.report.fins > 0 && peg.report.bracing.map(\.outcome) == [.firm] && peg.report.bracing[0].alone.risk == .none, "\(peg.report.bracing)")
    }

    /// The arms of a figure have their fins on both sides of it, so its braces go to its front and back, whichever
    /// way it stands on the bed.
    @Test(arguments: [0.0, 90, 30]) func aFigureWithArmsGetsBracesAcrossThem(turned: Double) throws {
        let figure = try Shape.cylinder(base: .xy, radius: 5, height: 95).fused(with: block(-30, -3, 62, 30, 3, 68))
        let s = try Braced(figure.transformed(.rotation(axis: .unitZ, angle: turned * .pi / 180, origin: Vec3(0, 0, 0))), .automatic), braces = try #require(s.braces, "\(s.report.bracing)")
        #expect(s.report.fins > 0 && braces.directions.count == 2 && braces.hold >= BraceForm.aim, "\(braces)")
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// A slim letter between two firm ones, close to it: the frame goes around all three, and holds the slim one.
    @Test(arguments: [3.0, 6]) func aSlimPartSharesAFrameWithFirmOnes(gap: Double) throws {
        let slim = try block(-2.5, -4, 0, 2.5, 4, 60), firm = try [-1.0, 1].map { side in
            let near = side * (2.5 + gap), far = near + side * 30
            return try block(min(near, far), -4, 0, max(near, far), 4, 12).fused(with: block(min(near, near + side * 8), -4, 0, max(near, near + side * 8), 4, 60))
        }
        let s = try Braced([slim] + firm, .automatic), part = s.report.bracing[0]
        #expect(part.bodies.contains(s.bodies[0].ref) && s.braces?.hold ?? 0 >= BraceForm.aim && s.braces?.directions == [90, 270], "\(s.report.bracing)")
        // Every part is told about once.
        #expect(s.report.bracing.flatMap(\.bodies).count == 3)
        try s.verify()
        // Asked for on all of them, each gets its own plates.
        let on = try Braced([slim] + firm, .on), xs = on.plan.frames.flatMap(\.braces).map { $0.line.point(0).x }
        #expect(on.report.bracing.count == 1 && xs.contains { $0 < -2.5 - gap } && xs.contains { abs($0) < 2.5 } && xs.contains { $0 > 2.5 + gap }, "\(xs)")
        try on.verify()
    }

    /// Frames of their own would stand around each other here. One for all holds better, and comes off in two sides.
    @Test func partsShareWhatHoldsThemBest() throws {
        let h = try block(-30, -3, 0, -24, 3, 60).fused(with: block(-14, -3, 0, -8, 3, 60)).fused(with: block(-30, -3, 28, -8, 3, 34))
        let s = try Braced([h, block(0, -3, 0, 6, 3, 60), block(24, -3, 0, 30, 3, 60).fused(with: block(14, -3, 54, 40, 3, 60))], .automatic)
        #expect(s.report.bracing.count == 1 && s.plan.frames.count == 1 && s.braces?.hold ?? 0 >= BraceForm.aim, "\(s.report.bracing)")
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Every part by its own height, whatever stands beside it.
    @Test func aLowPartBesideATallOne() throws {
        let low = try block(0, 0, 0, 40, 2, 42), alone = try Braced(low, .automatic)
        let beside = try Braced([block(120, 0, 0, 160, 40, 170), low], .automatic)
        #expect(beside.report.bracing.count == 2 && beside.report.bracing[0].height == 42 && beside.braces?.height == alone.braces?.height, "\(beside.report.bracing)")
        #expect(abs(try #require(beside.braces).hold - #require(alone.braces).hold) < 0.5)
        try beside.verify()
    }

    /// Why a part has none, when it can't.
    @Test func saysTheTrueReason() throws {
        // A stem under a wide cap: fins stand all around it.
        let mushroom = try cylinder(0, 0, 0, radius: 5, height: 45).fused(with: cylinder(0, 0, 45, radius: 20, height: 10))
        #expect(try Braced(mushroom, .on).report.bracing[0].outcome == .impossible(.fins))
        // A plate in a tray whose rim keeps braces away from it.
        let tray = try block(-60, -60, 0, 60, 60, 6).cut(by: block(-56, -56, 3, 56, 56, 10)).fused(with: block(-30, -2, 0, 30, 2, 80))
        #expect(try Braced(tray, .on).report.bracing[0].outcome == .impossible(.foot))
    }

    /// Small things that people print every day get no frame, however little they stand on; asked for, they do.
    @Test func smallThingsGetNone() throws {
        let stool = try [(-13.0, -13.0), (8, -13), (-13, 8), (8, 8)].reduce(block(-13, -13, 26, 13, 13, 30)) { try $0.fused(with: block($1.0, $1.1, 0, $1.0 + 5, $1.1 + 5, 27)) }
        let small: [(name: String, shape: Shape)] = try [
            ("standoff", cylinder(0, 0, 0, radius: 3.5, height: 25).cut(by: cylinder(0, 0, -1, radius: 1.6, height: 30))),
            ("pin", cylinder(0, 0, 0, radius: 3, height: 16)), ("tab", block(0, 0, 0, 60, 3, 25)), ("stool", stool),
            ("bracket", block(-20, 0, 0, -15, 20, 35).fused(with: block(15, 0, 0, 20, 20, 35)).fused(with: block(-20, 0, 31, 20, 20, 35))),
        ]
        for (name, shape) in small {
            let s = try Braced(shape, .automatic)
            #expect(s.report.bracing.map(\.outcome) == [.firm] && s.plan.frames.isEmpty, "\(name): \(s.report.bracing)")
            let asked = try Braced(shape, .on)
            #expect(asked.braces != nil, "\(name): \(asked.report.bracing)")
            try asked.verify()
        }
    }

    /// Big teeth would cut a thin wall in two: it gets small ones, and never two opposite each other.
    @Test(arguments: [0.8, 1.6, 2.5, 3, 4]) func aThinWallIsNotCutThrough(thickness: Double) throws {
        let s = try Braced(block(-40, 0, 0, 40, thickness, 80), .on)
        let braces = s.plan.frames[0].braces, front = braces.filter { $0.line.along.y < 0 }, back = braces.filter { $0.line.along.y > 0 }
        #expect(braces.allSatisfy { $0.narrowTeeth.isEmpty == (thickness >= BraceForm.thin) } && front.count == back.count)
        for (a, b) in zip(front, back) {
            let nearest = a.teeth.flatMap { t in b.teeth.map { abs($0.point.z - t.point.z) } }.min()!
            #expect(thickness >= BraceForm.thin ? nearest < 1e-6 : nearest > 2, "\(nearest) mm")
        }
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// Around a triangular post no side has another opposite to it: a brace against each of the three.
    @Test func aTriangularPostGetsThree() throws {
        let corners = (0..<3).map { k in Vec3(9 * cos(Double(k) * 2 * .pi / 3), 9 * sin(Double(k) * 2 * .pi / 3), 0) }
        let s = try Braced(Shape.prism(corners, sweep: Vec3(0, 0, 100)), .automatic), braces = try #require(s.braces)
        #expect(braces.count == 3 && braces.directions.sorted() == [60, 180, 300] && braces.pieces.count == 3 && braces.hold >= BraceForm.aim, "\(braces)")
        try s.verify()
        try s.everyPieceComesOff()
    }

    /// A single pair is a hinge along the part. Where there is a place further on, even a low one, it gets a
    /// second; and what it holds that way is what the report says.
    @Test func aSinglePairIsNoStrongFrame() throws {
        // A stem with a low heel at one end.
        let stem = try block(-5, 0, 0, 5, 8, 90), heel = try stem.fused(with: block(4, 0, 0, 45, 8, 16))
        let s = try Braced(heel, .on), places = s.plan.frames[0].braces.map { $0.line.point(0).x }
        #expect(places.max()! - places.min()! > BracePlanner.shortRow, "\(places)")
        try s.verify()
        // Fins under its arms leave no room for braces along it.
        let tee = try stem.fused(with: block(-30, 0, 78, 30, 8, 90)), hinge = try Braced(tee, .automatic), braces = try #require(hinge.braces)
        #expect(braces.count == 2 && braces.hold < 6, "\(braces)")
        try hinge.verify()
    }

    /// Whichever way its flutes face, a panel is braced square to the panel.
    @Test(arguments: [0.0, 25]) func aFlutedPanelIsBracedSquareToIt(turn: Double) throws {
        var outline: [Vec3] = []
        for k in 0...16 { outline.append(Vec3(-40 + Double(k) * 5, k % 2 == 0 ? 0 : -3, 0)) }
        outline += [Vec3(40, 3, 0), Vec3(-40, 3, 0)]
        let s = try Braced(Shape.prism(outline, sweep: Vec3(0, 0, 110)).transformed(.rotation(axis: .unitZ, angle: turn * .pi / 180, origin: .zero)), .on)
        let braces = try #require(s.braces)
        #expect(braces.directions.map { $0.rounded() }.sorted() == [90 + turn, 270 + turn], "\(braces.directions)")
        try s.verify()
    }

    /// As wide as the bed: the rails around its ends are left out, and each side holds together by itself.
    @Test func leavesOutTheEndsOnAFullBed() throws {
        let s = try Braced(block(-88, 0, 0, 88, 4, 80), .automatic, bed: SIMD2(180, 180)), braces = try #require(s.braces)
        #expect(braces.directions.count == 2 && braces.pieces.count == 2 && s.plan.frames[0].necks.isEmpty, "\(braces)")
        let size = try #require(s.shape?.bounds)
        #expect(size.max.x - size.min.x <= 180)
        try s.verify()
        try s.everyPieceComesOff()
    }

    @Test func reachesAsHighAsAsked() throws {
        let s = try Braced(Self.arch(), .on, [.braceHeight: 25])
        #expect(abs(try #require(s.braces).height - 25) < 0.3)
        try s.verify()
    }

    /// A slim round figure would fall any way: braces on four sides.
    @Test func aSlimRoundThingIsHeldAllRound() throws {
        let part = try cylinder(0, 0, 0, radius: 6, height: 50).fused(with: Shape.sphere(center: Vec3(0, 0, 58), radius: 11)).fused(with: cylinder(0, 0, 66, radius: 5, height: 24))
        let s = try Braced(part, .automatic)
        let braces = try #require(s.braces)
        #expect(braces.directions == [0, 180, 90, 270] && braces.hold >= BraceForm.aim, "\(braces)")
        try s.verify()
    }

    @Test func followsACurvedSide() throws {
        let ring = try cylinder(0, 0, 0, radius: 60, height: 60).cut(by: cylinder(0, 0, -1, radius: 56, height: 70)).cut(by: block(-100, -100, -1, 100, 40, 70))
        let s = try Braced(ring, .on)
        #expect(try #require(s.braces).count >= 4 && s.braces?.directions == [90, 270])
        try s.verify()
    }

    /// Leaning over to one side: the braces follow it on both.
    @Test func followsALeaningSide() throws {
        let part = try Shape.prism([Vec3(-30, -4, 0), Vec3(-30, 4, 0), Vec3(-30, 22, 80), Vec3(-30, 16, 80)], sweep: Vec3(60, 0, 0))
        let s = try Braced(part, .on)
        #expect(try #require(s.braces).directions.count == 2)
        try s.verify()
    }

    /// Past a hub the edge comes back to the part at 45°, so it prints without anything below it.
    @Test func stepsPastAHub() throws {
        let s = try Braced(block(-6, 0, 0, 6, 8, 75).fused(with: cylinder(0, 4, 0, radius: 11, height: 9)), .on)
        for brace in s.plan.frames[0].braces {
            // The inner edge from the bed up: never further in than it has come up.
            let top = brace.body.map(\.y).max()!, inner = brace.body.reversed().drop { $0.y > 0.01 }.prefix { $0.y < top }
            for (a, b) in zip(inner, inner.dropFirst()) where b.y > a.y { #expect(a.x - b.x <= b.y - a.y + 0.02, "\(a) \(b)") }
        }
        #expect(s.plan.frames[0].braces.contains { b in b.teeth.contains { $0.point.z > 12 } && b.teeth.count > 3 })
        try s.verify()
    }

    /// A ball stands on next to nothing, and has no upright side low down.
    @Test func holdsABallOnATinyFoot() throws {
        let s = try Braced(Shape.sphere(center: Vec3(0, 0, 21.7), radius: 22).cut(by: block(-30, -30, -10, 30, 30, 0)), .automatic)
        #expect(s.report.bracing[0].alone.risk == .likely)
        if s.braces != nil { try s.verify() } else { #expect(s.warnings.contains { $0.contains("no upright side") }) }
    }

    /// Beside another part the feet get no deeper than there is room.
    @Test func keepsOffAnotherPart() throws {
        let part = try block(-40, 0, 0, 40, 4, 70), other = try block(-40, 24, 0, 40, 44, 90)
        let s = try Braced([part, other], .automatic)
        #expect(s.report.bracing.map(\.outcome.isFirm) == [false, true])
        let braces = try #require(s.shape)
        #expect(try #require(braces.distance(to: other)).distance >= BraceForm.clearance - 0.02)
        try s.verify()
        // Walled in all round nothing gets to it. With its ends free a frame around the walls as well does.
        let boxed = try Braced([part, block(-60, -20, 0, 60, 24, 90).cut(by: block(-44, -4, -1, 44, 8, 91))], .automatic)
        #expect(boxed.report.bracing.first?.outcome == .impossible(.noRoom) && boxed.shape == nil)
        #expect(boxed.warnings.contains { $0.contains("likely to tip") }, "\(boxed.warnings)")
        let between = try Braced([part, block(-40, 7, 0, 40, 20, 90), block(-40, -20, 0, 40, -2, 90)], .automatic)
        #expect(between.report.bracing[0].bodies.count == 3 && between.braces?.hold ?? 0 >= BraceForm.aim, "\(between.report.bracing)")
        try between.verify()
        let beside = try Braced([part, block(-40, 7, 0, 40, 20, 90)], .automatic)
        // As firm as it should be, so that is no reason for a warning.
        #expect(beside.braces?.isOneSided == true && beside.braces?.oneSidedBy == .noRoom && beside.braces?.hold ?? 0 >= BraceForm.aim && beside.warnings.isEmpty, "\(beside.report.bracing) \(beside.warnings)")
        try beside.verify()
    }

    @Test func staysOnTheBed() throws {
        let wide = try Braced(Self.arch(), .automatic, bed: SIMD2(100, 60)), tight = try Braced(Self.arch(), .automatic, bed: SIMD2(100, 46))
        for (s, bed) in [(wide, 60.0), (tight, 46)] {
            let size = try #require(s.shape?.bounds)
            #expect(size.max.y - size.min.y <= bed + 1e-6 && s.braces?.directions.count == 2)
            try s.verify()
        }
        #expect(try #require(wide.braces).foot > #require(tight.braces).foot)
        let none = try Braced(Self.arch(), .automatic, bed: SIMD2(82, 13))
        #expect(none.report.bracing[0].outcome == .impossible(.offBed) && none.warnings.contains { $0.contains("the printer's bed") })
    }

    @Test func whatStandsFirmlyGetsNone() throws {
        let cube = try block(0, 0, 0, 20, 20, 20), s = try Braced(cube, .automatic)
        #expect(s.shape == nil && s.report.bracing.map(\.outcome) == [.firm])
        #expect(s.warnings == ["Nothing leans out more than 60°, so there are no fins"])
        // Unless someone asks for them.
        for (x, y) in [(0.0, 0.0), (-10, -10), (37.3, -4.1)] {
            let asked = try Braced(block(x, y, 0, x + 20, y + 20, 20), .on)
            #expect(asked.braces?.directions.count == 2 && asked.warnings.isEmpty, "\(asked.report.bracing)")
            try asked.verify()
        }
        #expect(try Braced(Self.arch(), .off).report.bracing.isEmpty)
    }

    /// Nothing it can lean on halfway up.
    @Test func saysWhenThereIsNoSide() throws {
        let s = try Braced(block(-2, -2, 0, 2, 2, 5).fused(with: Shape.cone(base: Plane(origin: Vec3(0, 0, 5), normal: .unitZ, xDir: .unitX), radius1: 2, radius2: 40, height: 40)), .automatic)
        #expect(s.report.bracing[0].outcome == .impossible(.noSide) && s.plan.frames.isEmpty)
        #expect(s.warnings.contains { $0.contains("no upright side") })
    }

    /// Fins and braces of one step keep off each other.
    @Test func standsClearOfItsFins() throws {
        let ledge = try block(-30, 0, 0, 30, 4, 80).fused(with: block(-30, -14, 60, 30, 1, 64))
        // Between the legs of an arch, under the arms of a slim post, and all along one side.
        let tee = try block(-5, 0, 0, 5, 8, 80).fused(with: block(-30, 0, 70, 30, 8, 80))
        for part in [try Self.arch(), tee, ledge] {
            let s = try Braced(part, .automatic)
            #expect(s.report.fins > 0 && s.braces != nil)
            try s.verify()
            try s.everyPieceComesOff()
        }
    }
}

extension SupportsReport.Bracing.Outcome {
    var isFirm: Bool { self == .firm }
}
