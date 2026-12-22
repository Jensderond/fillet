import FilletKernel
import Foundation
import Testing

@testable import FilletCore

@Suite("Supports coding")
struct SupportsCodingTests {
    private func decoded(_ json: String) throws -> Supports {
        try JSONDecoder().decode(Supports.self, from: Data(json.utf8))
    }

    private func fields(_ s: Supports) throws -> [String: Any] {
        let data = try JSONEncoder().encode(FeatureKind.supports(s))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func everyKeyMayBeMissing() throws {
        let json = #"{"id": "\#(UUID().uuidString)", "kind": {"type": "supports"}}"#
        let f = try JSONDecoder().decode(Feature.self, from: Data(json.utf8))
        #expect(f.kind == .supports(Supports()))
        let some = try decoded(#"{"spacing": "w/4", "foot": 0, "somethingNewer": true}"#)
        #expect(some == Supports([.spacing: "w/4", .foot: 0]))
    }

    /// A later version may change a default; a design that printed well must keep its fins.
    @Test func writesDefaultsButNotWhatFilletChooses() throws {
        let plain = try fields(Supports())
        for value in SupportsValue.allCases {
            #expect(plain[value.rawValue] as? String == value.defaultValue.map { Expr($0).source }, "\(value.rawValue)")
        }
        #expect(plain["foot"] == nil && plain["direction"] == nil)
        #expect(plain["spacing"] as? String == "8" && plain["type"] as? String == "supports")
        #expect(try fields(Supports([.foot: 0]))["foot"] as? String == "0")
    }

    @Test func theListReachesEveryValue() {
        var s = Supports()
        for (i, value) in SupportsValue.allCases.enumerated() { s[value] = Expr(Double(100 + i)) }
        #expect(s.angle == 100 && s.spacing == 101 && s.thickness == 102 && s.gap == 103 && s.sideGap == 104)
        #expect(s.toothWidth == 105 && s.toothSpacing == 106 && s.foot == 107 && s.direction == 108)
        for value in SupportsValue.allCases { s[value] = nil }
        #expect(s == Supports())
    }

    @Test func declaresUsableValues() {
        for value in SupportsValue.allCases {
            if let standard = value.defaultValue { #expect(value.range.contains(standard), "\(value.rawValue)") }
            #expect(!value.name.isEmpty && !value.help.isEmpty && !value.help.hasSuffix("."))
        }
        #expect(SupportsValue.spacing.limits == "between 2 and 40 mm")
        #expect(SupportsValue.angle.limits == "between 10 and 89°")
    }

    @Test func dependsOnItsBodiesAndTheBodiesOfItsFaces() {
        let a = BodyRef(UUID()), b = BodyRef(UUID())
        let face = FaceRef(body: b, signature: FaceSignature(
            surface: .plane, centroid: .zero, normal: .unitZ, area: 1, extent: Vec3(1, 1, 0)))
        #expect(Supports(bodies: [a], faces: [face]).referencedFeatures == [a.feature, b.feature])
        #expect(Supports().referencedFeatures.isEmpty)
    }

    @Test func renamingAParameterReachesItsValues() {
        var doc = Document()
        doc.parameters = [Parameter(name: "pitch", expression: 6)]
        doc.features = [Feature(name: "Supports", .supports(Supports([.spacing: "pitch", .direction: "pitch * 2"])))]
        doc.renameParameterReferences(from: "pitch", to: "finPitch")
        #expect(doc.features[0].kind == .supports(Supports([.spacing: "finPitch", .direction: "finPitch * 2"])))
    }
}

@Suite("Supports recompute")
struct SupportsRecomputeTests {
    let box = UUID(), step = UUID()

    private func document(_ supports: Supports) -> Document {
        var doc = Document()
        doc.features = [
            Feature(id: box, name: "Box", .primitive(Primitive(kind: .box, dimensions: [20, 20, 10]))),
            Feature(id: step, name: "Supports", .supports(supports)),
        ]
        return doc
    }

    @Test func reportsWithoutTouchingThePart() async throws {
        var doc = document(Supports())
        let ev = ModelEvaluator()
        let model = await ev.evaluate(doc)
        #expect(model.status[step] == .ok)
        #expect(model.supports[step] == SupportsReport())
        doc.features.removeLast()
        let before = await ev.evaluate(doc)
        let shape = try #require(before.bodies.first?.shape)
        #expect(model.bodies.count == 1 && model.bodies.first?.shape === shape)
    }

    @Test(arguments: [
        (SupportsValue.spacing, Expr("99"), "Spacing must be between 2 and 40 mm"),
        (.angle, "5", "Overhang angle must be between 10 and 89°"),
        (.foot, "-1", "Foot must be between 0 and 20 mm"),
        (.thickness, "4 * 2.5", "Thickness must be between 0.2 and 5 mm"),
        (.toothSpacing, "tooth", "Unknown"),
    ])
    func reportsAValueItCannotUse(value: SupportsValue, expr: Expr, message: String) async throws {
        let model = await ModelEvaluator().evaluate(document(Supports([value: expr])))
        let error = try #require(model.error(for: step))
        #expect(error.contains(message))
        #expect(model.supports[step] == nil)
    }

    @Test func finsAndTeethMayNotMerge() throws {
        #expect(throws: FeatureError.self) { try Supports([.spacing: 3, .thickness: 4]).settings(using: .empty) }
        #expect(throws: FeatureError.self) { try Supports([.toothSpacing: 1, .toothWidth: 2]).settings(using: .empty) }
        let s = try Supports([.direction: "0.5 rad"]).settings(using: .empty)
        let direction = try #require(s.direction)
        #expect(s.spacing == 8 && s.foot == nil && abs(direction - 28.6479) < 1e-3)
    }

    @Test func findsPickedFacesAgain() async throws {
        let ev = ModelEvaluator()
        var doc = document(Supports())
        let model = await ev.evaluate(doc)
        let body = try #require(model.bodies.first)
        let bottom = try #require(body.shape.faceInfos.firstIndex { $0.normal.z < -0.99 })
        let face = try #require(model.faceRef(body: body.ref, face: bottom))
        doc.features[1].kind = .supports(Supports(faces: [face]))
        let picked = await ev.evaluate(doc)
        #expect(picked.references[step]?.map { $0?.index } == [bottom])

        // The body the face was on is gone.
        doc.features[0].suppressed = true
        doc.features.insert(Feature(name: "Other", .primitive(Primitive(kind: .sphere, dimensions: [10]))), at: 1)
        #expect(await ev.evaluate(doc).error(for: step)?.contains("no longer exists") == true)
    }

    @Test func needsABody() async {
        var doc = document(Supports())
        doc.features.removeFirst()
        #expect(await ModelEvaluator().evaluate(doc).error(for: step)?.contains("need a body") == true)
    }

    /// A step that cuts or joins "every body it touches" must not reach the fins.
    @Test func automaticTargetsPassFinsBy() throws {
        let shape = try Shape.box(corner: .zero, size: Vec3(10, 10, 10))
        let part = EvaluatedBody(ref: BodyRef(box), name: "Body 1", shape: shape, lastFeature: box)
        let fins = EvaluatedBody(ref: BodyRef(step), name: "Supports", shape: shape, lastFeature: step, isSupport: true)
        #expect(ModelEvaluator.automaticTargets(of: shape, among: [fins, part]) == [part.ref])
        #expect(ModelEvaluator.automaticTargets(of: shape, among: [fins]).isEmpty)
        #expect([part, fins].toExport(includingSupports: true).map(\.ref) == [part.ref, fins.ref])
        #expect([part, fins].toExport(includingSupports: false).map(\.ref) == [part.ref])
    }

    @Test func aStepsOwnWarningsFollowTheOnesAboutItsReferences() {
        var model = EvaluatedModel(parameters: ParameterTable([]))
        let feature = Feature(name: "Supports", .supports(Supports()))
        let vague = ReferenceMatch(index: 1, score: 0.4, isAmbiguous: true)
        model.status[feature.id] = .ok
        #expect(model.warning(for: feature) == nil)
        model.stepWarnings[feature.id] = ["No overhangs found"]
        #expect(model.warning(for: feature) == "No overhangs found")
        model.references[feature.id] = [ResolvedReference(vague, offset: 3)]
        let reference = "Its face matched ambiguously after a change — check it"
        #expect(model.warnings(for: feature) == [reference, "No overhangs found"])
        #expect(model.warning(for: feature) == reference + "\nNo overhangs found")
        // A failed step shows its error instead.
        model.status[feature.id] = .failed("Spacing must be between 2 and 40 mm")
        #expect(model.warning(for: feature) == nil)
    }
}
