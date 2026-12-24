import FilletKernel
import Foundation
import Testing
import simd

@testable import FilletCore

@Suite("What stands firmly while it prints")
struct StanceTests {
    private func parts(_ shapes: Shape...) throws -> [StandingPart] {
        StandingPart.parts(of: try shapes.map { try $0.tessellate(linearDeflection: 0.015, angularDeflection: 0.15) })
    }

    private func cylinder(_ diameter: Double, _ height: Double) throws -> Shape { try Shape.cylinder(base: .xy, radius: diameter / 2, height: height) }

    /// Common shapes, against a separate calculation of the same model in Python (0.1 mm rows, 0.5 mm levels).
    @Test func agreesWithTheModel() throws {
        let known: [(name: String, shape: Shape, hold: Double)] = try [
            ("cube", block(0, 0, 0, 20, 20, 20), 8.69),
            ("low box", block(0, 0, 0, 60, 40, 25), 67.4),
            ("plate on its long edge", block(0, 0, 0, 100, 3, 60), 0.37),
            ("the same the other way round", block(0, 0, 0, 3, 100, 60), 0.37),
            ("plate on its short edge", block(0, 0, 0, 60, 3, 100), 0.13),
            ("rod", cylinder(10, 100), 0.18), ("thick rod", cylinder(20, 100), 1.19),
            ("tower", block(0, 0, 0, 20, 20, 100), 1.33), ("big tower", block(0, 0, 0, 40, 40, 150), 3.33),
            ("wall 6 thick", block(0, 0, 0, 100, 6, 70), 1.07), ("wall 5 thick", block(0, 0, 0, 100, 5, 70), 0.77),
            ("wall 10 thick", block(0, 0, 0, 100, 10, 70), 2.61),
            ("letter I", block(0, 0, 0, 15, 6, 80), 0.19),
            ("letter H", block(-30, 0, 0, -18, 6, 80).fused(with: block(18, 0, 0, 30, 6, 80)).fused(with: block(-24, 0, 34, 24, 6, 46)), 0.30),
            ("letter L", block(-25, 0, 0, -13, 6, 80).fused(with: block(-25, 0, 0, 25, 6, 12)), 0.69),
            ("vase", cylinder(60, 150).cut(by: Shape.cylinder(base: Plane(origin: Vec3(0, 0, 1.2), normal: .unitZ, xDir: .unitX), radius: 28.8, height: 150)), 12.8),
        ]
        for (name, shape, hold) in known {
            let found = try parts(shape)
            #expect(found.count == 1 && found[0].bodies == [0], "\(name)")
            #expect(abs(found[0].worst.hold / hold - 1) < 0.05, "\(name): \(found[0].worst.hold), not \(hold)")
        }
    }

    /// Two legs that only meet at the top are two loose posts until then, however firm the finished arch is.
    @Test func judgesALegUntilItMeetsTheOther() throws {
        let arch = try block(-40, 0, 0, -30, 10, 70).fused(with: block(30, 0, 0, 40, 10, 70)).fused(with: block(-40, 0, 60, 40, 10, 70))
        let part = try #require(try parts(arch).first)
        #expect(part.stances.count == 3 && part.worst.risk == .likely)
        #expect(part.stances.map(\.isLeg) == [true, true, false])
        #expect(part.worst.looseUntil == 60 && part.worst.contact < 101 && abs(abs(part.worst.middle.x) - 35) < 0.1)
        let whole = try #require(part.stances.first { $0.looseUntil == nil })
        #expect(whole.hold > part.worst.hold * 1.5 && whole.contact > 199 && whole.height == 70)
        // Turned any way it is the same.
        for degrees in [17.0, 45, 90] {
            let turned = try arch.transformed(.rotation(axis: .unitZ, angle: degrees * .pi / 180, origin: Vec3(3, 1, 0)))
            let same = try #require(try parts(turned).first)
            #expect(abs(same.worst.hold / part.worst.hold - 1) < 0.05, "\(degrees)°: \(same.worst.hold), not \(part.worst.hold)")
        }
    }

    /// What stands on a point or a sharp edge holds nothing from the start, and that counts as soon as it is high
    /// enough to matter.
    @Test func aPointIsNoFoot() throws {
        let cone = try Shape.cone(base: .xy, radius1: 0, radius2: 20, height: 60)
        let wedge = try Shape.prism([Vec3(-30, 0, 0), Vec3(-30, 5, 60), Vec3(-30, -5, 60)], sweep: Vec3(60, 0, 0))
        for shape in [cone, wedge] {
            let part = try #require(try parts(shape).first)
            #expect(part.worst.hold < 0.05 && part.worst.risk == .likely && part.worst.looseUntil == nil, "\(part.worst)")
        }
    }

    /// Bodies that touch or overlap are one part; bodies apart are judged alone.
    @Test func bodiesThatTouchAreOne() throws {
        let post = try block(0, 0, 4, 6, 6, 80), foot = try block(-20, -20, 0, 26, 26, 4)
        #expect(try parts(post, foot).map(\.bodies) == [[0, 1]])
        #expect(try parts(block(0, 0, 0, 10, 10, 40), block(10, 0, 0, 20, 10, 40), block(0, 10, 0, 20, 20, 40)).map(\.bodies) == [[0, 1, 2]])
        #expect(try parts(block(0, 0, 0, 10, 10, 40), block(5, 5, 20, 8, 30, 40)).map(\.bodies) == [[0, 1]])
        let apart = try parts(block(0, 0, 0, 40, 40, 40), block(41, 0, 0, 45, 40, 60))
        #expect(apart.map(\.bodies) == [[1], [0]] && apart[0].worst.risk == .likely && apart[1].worst.risk == .none)
        // Overlapping bodies hold the bed once, not twice.
        let one = try parts(block(0, 0, 0, 100, 5, 70)), twice = try parts(block(0, 0, 0, 60, 5, 70), block(30, 0, 0, 100, 5, 70))
        #expect(abs(one[0].worst.contact - twice[0].worst.contact) < 1)
    }

    /// The same hold says less about something low: those hardly sway, and people print them every day.
    @Test func howLikelyGoesByHeightToo() throws {
        func risk(_ hold: Double, at height: Double) -> Stance.Risk { Stance(hold: hold, height: height, direction: 0, contact: 1, middle: .zero).risk }
        #expect(risk(0.1, at: 29) == .none && risk(0.6, at: 30) == .possible && risk(0.8, at: 35) == .none && risk(0.1, at: 39) == .possible)
        #expect(risk(0.69, at: 40) == .likely && risk(0.7, at: 40) == .possible && risk(1, at: 200) == .none)
        // Short loose legs don't hide that all of it is likely to fall later on.
        let table = try block(-20, 0, 0, -16, 4, 27).fused(with: block(16, 0, 0, 20, 4, 27)).fused(with: block(-20, 0, 25, 20, 4, 90))
        let part = try #require(try parts(table).first)
        #expect(part.worst.looseUntil == nil && part.worst.risk == .likely && part.stances.contains { $0.looseUntil != nil && $0.risk == .none })
    }

    /// Nothing shakes a part on a bed that stays still, so it holds more. And what would fall on a bed that moves only
    /// may do so there, however little it holds.
    @Test func aBedThatStaysStillShakesNothing() throws {
        // With what they hold there by the same formula: 0.02 N/mm² and their weight, against the nozzle alone.
        let known: [(shape: Shape, hold: Double, moving: Stance.Risk, still: Stance.Risk)] = try [
            (block(0, 0, 0, 100, 3, 60), 0.52, .likely, .possible), (block(0, 0, 0, 100, 5, 70), 1.24, .possible, .none),
            (block(0, 0, 0, 4, 4, 35), 0.045, .possible, .possible), (block(0, 0, 0, 20, 20, 20), 9.65, .none, .none),
        ]
        for (shape, hold, moving, still) in known {
            let part = try #require(try parts(shape).first), calm = part.onBed(thatMoves: false)
            #expect(part.onBed(thatMoves: true) == part && part.worst.risk == moving && calm.worst.risk == still, "\(part.worst) \(calm.worst)")
            #expect(calm.worst.hold > part.worst.hold && abs(calm.worst.hold / hold - 1) < 0.05, "\(calm.worst.hold), not \(hold)")
            #expect(calm.worst.isUnsafe == (moving == .likely))
        }
        // The finished table shakes harder than one leg of it; standing still that leg is the worst.
        let leg = try cylinder(14.3, 62)
        let table = try leg.translated(by: Vec3(-50, 0, 0)).fused(with: leg.translated(by: Vec3(50, 0, 0))).fused(with: block(-57, -7, 62, 57, 7, 82))
        let part = try #require(try parts(table).first), calm = part.onBed(thatMoves: false)
        #expect(part.worst.looseUntil == nil && part.worst.risk == .possible, "\(part.stances)")
        #expect(calm.worst.looseUntil == 62 && calm.worst.risk == .possible && calm.stances.last?.risk == Stance.Risk.none, "\(calm.stances)")
        #expect(zip(calm.stances, calm.stages).allSatisfy { ($0.looseUntil == nil) == $1.isWhole })
    }

    @Test func lowThingsAndNothingAtAllAreFine() throws {
        #expect(StandingPart.parts(of: []).isEmpty && StandingPart.parts(of: [.empty]).isEmpty)
        #expect(try parts(block(0, 0, 0, 2, 2, 8))[0].stances.count == 1)
    }
}
