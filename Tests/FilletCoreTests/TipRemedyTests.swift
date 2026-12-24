import FilletKernel
import Foundation
import Testing

@testable import FilletCore

/// What the print check offers for a part that may tip over: the button never leads to a step that can't help.
@Suite("What helps a part that may tip over")
struct TipRemedyTests {
    let plate = UUID(), cube = UUID(), fins = UUID(), more = UUID()

    private func box(_ size: [Expr], x: Double = 0, z: Double = 0, _ operation: FilletCore.Operation = .newBody) -> FeatureKind {
        .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: Expr(z)), position: Point2Expr(Expr(x), 0), dimensions: size, operation: operation))
    }

    private func supports(_ id: UUID, _ braces: Supports.Braces, bodies: [BodyRef] = [], faces: [FaceRef] = []) -> Feature {
        var s = Supports(bodies: bodies, faces: faces)
        s.braces = braces
        return Feature(id: id, name: "Supports", .supports(s))
    }

    /// A thin plate standing up, and a cube beside it.
    private func document(_ steps: [Feature]) -> Document {
        var doc = Document()
        doc.features = [Feature(id: plate, name: "Plate", box([60, 3, 80])), Feature(id: cube, name: "Cube", box([20, 20, 20], x: 60))] + steps
        return doc
    }

    private func remedy(_ doc: Document, printing isPrinted: (EvaluatedBody) -> Bool = { _ in true }) async throws -> TipRemedy {
        let model = await ModelEvaluator().evaluate(doc), bodies = model.bodies.filter(isPrinted)
        let part = try #require(model.tipVerdict(of: bodies).open.first)
        #expect(part.bodies == [BodyRef(plate)])
        return model.remedy(for: part, among: bodies, in: doc)
    }

    @Test func addsAStepWhenNoneIsAboutThePart() async throws {
        #expect(try await remedy(document([])) == .add)
        #expect(try await remedy(document([supports(fins, .automatic, bodies: [BodyRef(cube)])])) == .add)
    }

    @Test func switchesThemOnInTheStepThatIsThere() async throws {
        #expect(try await remedy(document([supports(fins, .off)])) == .switchOn(step: fins))
        // Rather in one about whole parts than in one for a picked face.
        let doc = document([]), model = await ModelEvaluator().evaluate(doc)
        let face = try #require(model.faceRef(body: BodyRef(plate), face: 0))
        #expect(try await remedy(document([supports(fins, .off), supports(more, .off, faces: [face])])) == .switchOn(step: fins))
        #expect(try await remedy(document([supports(more, .off, faces: [face])])) == .switchOn(step: more))
    }

    /// Braces fit the part as it is at their place in the timeline.
    @Test func leavesAStepFromBeforeAChange() async throws {
        let notch = Feature(name: "Notch", box([10, 10, 10], z: 60, .cut))
        #expect(try await remedy(document([supports(fins, .off), notch])) == .add)
    }

    @Test func showsBracesThatAreHidden() async throws {
        #expect(try await remedy(document([supports(fins, .automatic)]), printing: { !$0.isSupport }) == .show(step: fins))
    }

    /// Fins that hold a part help it as much as braces do, once they are printed along.
    @Test func showsFinsThatHoldIt() async throws {
        // A plate with a wide arm low down.
        func block(_ y: Double, _ z: Double, _ size: [Expr], _ operation: FilletCore.Operation) -> FeatureKind {
            .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: Expr(z)), position: Point2Expr(0, Expr(y)), dimensions: size, operation: operation))
        }
        var doc = Document()
        doc.features = [
            Feature(id: plate, name: "Plate", block(2, 0, [84, 4, 80], .newBody)), Feature(name: "Arm", block(-14.5, 15, [84, 31, 6], .join)), supports(fins, .automatic),
        ]
        let model = await ModelEvaluator().evaluate(doc)
        try #require(model.supports[fins]?.bracing.contains { $0.outcome == .heldByFins } == true)
        #expect(model.tipVerdict(of: model.bodies).open.isEmpty)
        #expect(try await remedy(doc, printing: { !$0.isSupport }) == .show(step: fins))
        // Not after a change: they are for the part as it was.
        doc.features.append(Feature(name: "Notch", block(0, 60, [8, 20, 8], .cut)))
        #expect(try await remedy(doc) == .add)
    }

    @Test func saysWhenAStepCant() async throws {
        // Walls close by all round leave no room.
        let outside = Feature(name: "Walls", box([78, 26, 60]))
        let inside = Primitive(kind: .box, plane: .standard(.xy, offset: -1), position: Point2Expr(0, 0), dimensions: [66, 9, 62], operation: .cut, targets: [BodyRef(outside.id)])
        let walls = [outside, Feature(name: "Between", .primitive(inside))]
        #expect(try await remedy(document(walls + [supports(fins, .automatic)])) == .stuck(step: fins, .noRoom))
        #expect(TipRemedy.wayOut(for: .noRoom) == .moveApart)

        // Doing what it says isn't the end of it: the step comes before the move and has to look again.
        let away = Feature(name: "Move", .move(Move(bodies: [BodyRef(plate)], translation: Vec3Expr(0, 45, 0))))
        #expect(try await remedy(document(walls + [supports(fins, .automatic), away])) == .refit(step: fins, after: away.id))
        let again = await ModelEvaluator().evaluate(document(walls + [away, supports(fins, .automatic)]))
        #expect(again.tipVerdict(of: again.bodies).open.isEmpty)
        // Also when what stood beside it went.
        let cleared = Feature(name: "Move", .move(Move(bodies: [BodyRef(walls[0].id)], translation: Vec3Expr(0, 55, 0))))
        #expect(try await remedy(document(walls + [supports(fins, .automatic), cleared])) == .refit(step: fins, after: cleared.id))
    }

    /// Low because someone typed that: higher ones are the way out, and no other shape.
    @Test func leavesTheHeightToFillet() async throws {
        func braced(_ height: Expr) -> Feature {
            var s = Supports([.braceHeight: height])
            s.braces = .on
            return Feature(id: fins, name: "Supports", .supports(s))
        }
        func remedy(_ step: Feature, height: Expr = 175) async throws -> TipRemedy? {
            var doc = Document()
            doc.features = [Feature(id: plate, name: "Post", box([4, 4, height])), step]
            let model = await ModelEvaluator().evaluate(doc)
            return model.tipVerdict(of: model.bodies).open.first.map { model.remedy(for: $0, among: model.bodies, in: doc) }
        }
        #expect(try await remedy(braced(10)) == .raise(step: fins))
        // So low that they aren't made: that isn't the part's foot.
        #expect(try await remedy(braced(10), height: 220) == .raise(step: fins))
    }

    /// A deep texture on both wide sides leaves only the ends to lean on: then it is the texture that has to go.
    @Test func blamesTheTextureWhenItIsThat() async throws {
        var doc = Document()
        doc.features = [Feature(id: plate, name: "Plate", box([60, 3, 80]))]
        let bare = await ModelEvaluator().evaluate(doc)
        #expect(bare.wayOut(ofWeakBracesOn: [BodyRef(plate)]) == .layDown)
        doc.features.append(Feature(name: "Knit", .texture(Texture(body: BodyRef(plate), pattern: .knit, values: ["depth": 1.2]))))
        let deep = await ModelEvaluator().evaluate(doc)
        #expect(deep.wayOut(ofWeakBracesOn: [BodyRef(plate)]) == .smoothen)
    }

    /// Every reason has something to do about it that Fillet can do. The brim isn't among them: that is the slicer's.
    @Test(arguments: SupportsReport.Bracing.Reason.allCases) func everyReasonHasAWayOut(_ reason: SupportsReport.Bracing.Reason) {
        let text = TipRemedy.wayOut(for: reason).text
        #expect(!text.isEmpty && !text.contains("brim") && text.first?.isLowercase == true)
    }
}
