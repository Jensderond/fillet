import Foundation
import Testing

@testable import FilletCore

/// One verdict on overhangs for the print check, the shading and the Supports step.
@Suite("Overhang verdict")
struct OverhangVerdictTests {
    let step = UUID()

    /// A cone standing on its tip end: its underside leans out `lean` degrees from upright.
    private func funnel(leaning lean: Double, _ supports: Supports? = nil) -> Document {
        let height = 12.0, top = 10 + 2 * height * tan(lean * .pi / 180)
        var doc = Document()
        doc.features = [Feature(name: "Funnel", .primitive(Primitive(kind: .cone, dimensions: [10, Expr(top), Expr(height)])))]
        if let supports { doc.features.append(Feature(id: step, name: "Fins", .supports(supports))) }
        return doc
    }

    private func verdict(_ doc: Document) async -> OverhangVerdict {
        let model = await ModelEvaluator().evaluate(doc)
        return model.overhangVerdict(of: model.bodies, preset: .bambuA1Mini, needing: 60).verdict
    }

    @Test func gentleSlopesAreNoAlarm() async {
        let v = await verdict(funnel(leaning: 50))
        #expect(!v.needsSupports && v.open == 0 && v.gentle > 1000 && v.carried == 0)
        #expect(v.faces.values.map(\.count) == [1] && v.worst != nil)
        let steep = await verdict(funnel(leaning: 70))
        #expect(steep.needsSupports && steep.open > 1000 && steep.gentle == 0 && steep.unseen == steep.open)
    }

    /// The angle of a step that made nothing says nothing about what needs supports.
    @Test func anEmptyStepChangesNothing() async {
        for (lean, angle) in [(50.0, 60.0), (50, 80), (70, 80)] {
            let without = await verdict(funnel(leaning: lean)), with = await verdict(funnel(leaning: lean, Supports([.angle: Expr(angle)])))
            #expect(abs(with.open - without.open) < 1e-6 && abs(with.gentle - without.gentle) < 1e-6, "\(lean)° with a step at \(angle)°")
        }
    }

    @Test func finsSettleIt() async {
        let v = await verdict(funnel(leaning: 70, Supports()))
        #expect(!v.needsSupports && v.carried > 1000 && v.bare.isEmpty)
    }

    /// A part over a low step: too close to it for a fin, so the same overhang is open in the check
    /// and named by the step.
    @Test func namesTheOverhangsWithoutFins() async throws {
        func box(_ x: Expr, _ z: Expr, atX: Expr = 0, height: Expr, _ operation: FilletCore.Operation = .newBody) -> FeatureKind {
            .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: height), position: Point2Expr(atX, 0), dimensions: [x, 30, z], operation: operation))
        }
        var doc = Document()
        doc.features = [
            Feature(name: "Stem", box(10, 30, height: 0)),
            Feature(name: "Arm", box(30, 5, atX: 20, height: 20, .join)),
            Feature(name: "Under", box(30, "19.4", atX: 20, height: 0, .join)),
        ]
        let before = await verdict(doc)
        #expect(before.open > 700 && before.bare.isEmpty)
        doc.features.append(Feature(id: step, name: "Fins", .supports(Supports())))
        let v = await verdict(doc)
        #expect(v.bare.count == 1 && v.unseen == 0 && abs(v.open - before.open) < 1e-6)
        #expect(try abs(#require(v.bare.first).lowest - 20) < 0.01)
    }

    /// A tray with an arm over a rail so thin that no fin can stand on it: the fins under the tray don't
    /// hold the arm. The area that hangs is the step's own, wherever it is asked for.
    @Test func countsWhatHangsOfAHeldOverhangOnce() async throws {
        func box(_ size: [Expr], x: Expr, z: Expr, _ operation: FilletCore.Operation = .join) -> FeatureKind {
            .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: z), position: Point2Expr(x, 0), dimensions: size, operation: operation))
        }
        var doc = Document()
        doc.features = [
            Feature(name: "Stand", box([12, 60, 66], x: -30, z: 0, .newBody)), Feature(name: "Tray", box([36, 60, 6], x: -10, z: 60)),
            Feature(name: "Arm", box([50, "3.5", 6], x: 30, z: 60)), Feature(name: "Rail", box([60, "1.2", 40], x: 30, z: 0)),
            Feature(id: step, name: "Fins", .supports(Supports())),
        ]
        let model = await ModelEvaluator().evaluate(doc)
        let report = try #require(model.supports[step]), region = try #require(report.regions.first { $0.bareArea > 0 })
        #expect(region.bareArea > 100 && region.bareArea < region.area / 4 && report.openArea == region.bareArea)
        let (check, v) = model.overhangVerdict(of: model.bodies, preset: .bambuA1Mini)
        #expect(abs(check.overhangArea - region.bareArea) < 1e-6 && abs(v.open - region.bareArea) < 1e-6)
        #expect(abs(v.open + v.carried - region.area) < 1)
        #expect(v.partly == [region] && v.bare.isEmpty && v.unseen == 0 && v.gentle == 0)
        // It points at the arm, and a face's own share adds up to the same.
        #expect(try #require(v.worst).center.x > 8)
        #expect(abs(v.openParts.values.flatMap(\.values).reduce(0) { $0 + $1.area } - region.bareArea) < 1e-6)
    }

    @Test func findsWhatChangedAfterTheFins() async {
        var doc = funnel(leaning: 70, Supports())
        let model = await ModelEvaluator().evaluate(doc)
        #expect(model.changeAfterFins(of: step, in: doc) == nil)
        let cut = Feature(name: "Slot", .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: 6), dimensions: [10, 200, 20], operation: .cut)))
        doc.features.append(cut)
        let changed = await ModelEvaluator().evaluate(doc)
        #expect(changed.changeAfterFins(of: step, in: doc)?.id == cut.id)
        doc.features.swapAt(1, 2)
        #expect(await ModelEvaluator().evaluate(doc).changeAfterFins(of: step, in: doc) == nil)
    }

    @Test func meshesKnowTheirVolume() async throws {
        let model = await ModelEvaluator().evaluate(funnel(leaning: 50))
        let body = try #require(model.bodies.first), mesh = try #require(model.meshes[body.ref])
        #expect(abs(mesh.enclosedVolume / body.shape.volume - 1) < 0.01)
    }
}
