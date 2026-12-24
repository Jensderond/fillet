import FilletKernel
import Foundation
import Testing
import simd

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
        // From before there were braces: a design that printed well gets none.
        var old = Supports()
        old.braces = .off
        #expect(f.kind == .supports(old))
        let some = try decoded(#"{"spacing": "w/4", "foot": 0, "braces": "automatic", "somethingNewer": true}"#)
        #expect(some == Supports([.spacing: "w/4", .foot: 0]))
        #expect(try decoded(#"{"braces": "somethingNewer"}"#).braces == .off)
    }

    @Test func writesWhetherItBraces() throws {
        #expect(Supports().braces == .automatic)
        for braces in Supports.Braces.allCases {
            var s = Supports([.braceHeight: 30, .braceSpacing: "w / 2"])
            s.braces = braces
            #expect(try fields(s)["braces"] as? String == braces.rawValue)
            #expect(try JSONDecoder().decode(FeatureKind.self, from: JSONEncoder().encode(FeatureKind.supports(s))) == .supports(s))
        }
    }

    /// A later version may change a default; a design that printed well must keep its fins.
    @Test func writesDefaultsButNotWhatFilletChooses() throws {
        let plain = try fields(Supports())
        for value in SupportsValue.allCases {
            #expect(plain[value.rawValue] as? String == value.defaultValue.map { Expr($0).source }, "\(value.rawValue)")
        }
        #expect(plain["foot"] == nil && plain["direction"] == nil && plain["braceHeight"] == nil)
        #expect(plain["spacing"] as? String == "8" && plain["type"] as? String == "supports")
        #expect(try fields(Supports([.foot: 0]))["foot"] as? String == "0")
    }

    @Test func theListReachesEveryValue() {
        var s = Supports()
        for (i, value) in SupportsValue.allCases.enumerated() { s[value] = Expr(Double(100 + i)) }
        #expect(s.angle == 100 && s.spacing == 101 && s.thickness == 102 && s.gap == 103 && s.sideGap == 104)
        #expect(s.toothWidth == 105 && s.toothSpacing == 106 && s.foot == 107 && s.direction == 108)
        #expect(s.braceHeight == 109 && s.braceSpacing == 110)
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
        #expect(model.supports[step]?.fins == 0 && model.supports[step]?.regions == [])
        #expect(model.warning(for: doc.features[1]) == "Nothing leans out more than 60°, so there are no fins")
        doc.features.removeLast()
        let before = await ev.evaluate(doc)
        let shape = try #require(before.bodies.first?.shape)
        #expect(model.bodies.count == 1 && model.bodies.first?.shape === shape)
    }

    @Test(arguments: [
        (SupportsValue.spacing, Expr("99"), "“Spacing” must be between 2 and 40 mm"),
        (.angle, "5", "“Hold up from” must be between 10 and 89°"),
        (.foot, "-1", "“Foot” must be between 0 and 20 mm"),
        (.thickness, "4 * 2.5", "“Thickness” must be between 0.2 and 5 mm"),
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

/// The step in a timeline: a wall 60 wide with a shelf `depth` deep at a height of 30, then fins, then `after`.
@Suite("Supports in a timeline")
struct SupportsTimelineTests {
    let wall = UUID(), shelf = UUID(), step = UUID()

    private func document(_ supports: Supports = Supports(), depth: Expr = 19, after: [Feature] = []) -> Document {
        var doc = Document()
        doc.parameters = [Parameter(name: "depth", expression: depth)]
        doc.features = [
            Feature(id: wall, name: "Wall", box(60, 6, 40, y: 3, z: 0)),
            Feature(id: shelf, name: "Shelf", box(60, "depth + 1", 5, y: "(1 - depth) / 2", z: 30, .join)),
            Feature(id: step, name: "Fins", .supports(supports)),
        ] + after
        return doc
    }

    private func box(_ x: Expr, _ y: Expr, _ z: Expr, atX: Expr = 0, y at: Expr, z height: Expr, _ operation: FilletCore.Operation = .newBody) -> FeatureKind {
        .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: height), position: Point2Expr(atX, at), dimensions: [x, y, z], operation: operation))
    }

    private func fins(_ model: EvaluatedModel) throws -> EvaluatedBody { try #require(model.body(BodyRef(step))) }

    @Test func makesABodyOfItsOwn() async throws {
        let ev = ModelEvaluator()
        let model = await ev.evaluate(document())
        #expect(model.status[step] == .ok && model.bodies.count == 2)
        let body = try fins(model)
        #expect(body.isSupport && body.name == "Supports" && body.lastFeature == step)
        #expect(body.shape.isValid && body.shape.solidCount == 9 && model.supports[step]?.fins == 9)
        // Its mesh, put together from the pieces', is the one the kernel makes of the whole.
        let mesh = try #require(model.meshes[body.ref]), whole = try body.shape.tessellate()
        #expect(mesh.triangleFaces == whole.triangleFaces && mesh.indices.count == whole.indices.count)
        #expect(mesh.edges.count == whole.edges.count && mesh.brepVertices.count == whole.brepVertices.count)
        for (a, b) in zip(mesh.edges, whole.edges) { #expect(simd_distance(a[0], b[0]) < 1e-3 && a.count == b.count) }
        #expect(zip(mesh.positions, whole.positions).allSatisfy { simd_distance($0, $1) < 1e-3 })
        #expect(zip(mesh.normals, whole.normals).allSatisfy { simd_distance($0, $1) < 1e-3 })
        #expect(model.supports[step]?.directions == [90])
        #expect(try #require(model.supports[step]?.footWidths).upperBound <= 7.4 - 0.8 + 1e-6)
        #expect(try model.warning(for: #require(document().feature(step))) == nil)
        // The part is the very same object it was without the step.
        var plain = document()
        plain.features.removeLast()
        let before = await ev.evaluate(plain)
        #expect(model.bodies[0].shape === before.bodies[0].shape)
        // And exports with and without its fins.
        #expect(try model.bodies.toExport(includingSupports: true).printMeshes().count == 2)
        #expect(model.bodies.toExport(includingSupports: false).map(\.ref) == [BodyRef(wall)])
    }

    @Test func saysWhichFinsHoldWhat() async throws {
        // A second overhang, on the other side.
        var doc = document()
        doc.features.insert(Feature(name: "Other shelf", box(60, 20, 5, y: 15, z: 20, .join)), at: 2)
        let model = await ModelEvaluator().evaluate(doc)
        let report = try #require(model.supports[step]), body = try fins(model)
        #expect(report.pieces.count == body.shape.solidCount && report.pieces.reduce(0) { $0 + $1.fins } == report.fins)
        // Every face belongs to one piece, and each piece stands under the overhang that names it.
        #expect(report.pieces.flatMap { Array($0.faces) } == Array(0..<body.shape.faceCount))
        #expect(abs(report.volume - body.shape.volume) < 1e-6)
        #expect(Set(report.regions.flatMap(\.pieces)) == Set(report.pieces.indices))
        for (r, region) in report.regions.enumerated() {
            for piece in region.pieces {
                #expect(report.regions(heldBy: piece) == [r])
                let face = report.pieces[piece].faces.lowerBound, info = body.shape.faceInfo(face)
                #expect(report.piece(ofFace: face) == piece)
                #expect((info.centroid.y < 0) == (region.center.y < 0))
            }
        }
    }

    @Test func followsThePart() async throws {
        let ev = ModelEvaluator()
        let first = try fins(await ev.evaluate(document())).shape.volume
        let deeper = try fins(await ev.evaluate(document(depth: 25)))
        #expect(deeper.shape.volume > first * 1.2)
        #expect(abs(try #require(deeper.shape.bounds).min.y + 25) < 1e-3)
        // A parameter takes the overhang away, and brings it back.
        let none = await ev.evaluate(document(depth: 1))
        #expect(none.status[step] == .ok && none.body(BodyRef(step)) == nil)
        #expect(none.supports[step]?.regions.map(\.outcome) == [.leftOut(.lip)])
        #expect(abs(try fins(await ev.evaluate(document())).shape.volume - first) < 1e-9)
    }

    /// Only what a change touches is done again: how the fins look doesn't analyse the part.
    @Test func keepsWhatItKnowsAboutThePart() async throws {
        let ev = ModelEvaluator(recordsTimings: true)
        _ = await ev.evaluate(document())
        #expect(await ev.lastSupportStages.map(\.name) == ["mesh", "columns", "overhangs", "plan", "build", "braces"])
        _ = await ev.evaluate(document(Supports([.spacing: 5, .toothWidth: 1.2])))
        #expect(await ev.lastSupportStages.map(\.name) == ["plan", "build", "braces"])
        _ = await ev.evaluate(document(Supports([.angle: 65])))
        #expect(await ev.lastSupportStages.map(\.name) == ["overhangs", "plan", "build", "braces"])
        _ = await ev.evaluate(document(depth: 22))
        #expect(await ev.lastSupportStages.map(\.name) == ["mesh", "columns", "overhangs", "plan", "build", "braces"])
    }

    @Test func warnsWhenThePartChangesAfterIt() async throws {
        let ev = ModelEvaluator()
        let hole = Feature(name: "Slot", box(10, 40, 60, y: 0, z: -1, .cut))
        let doc = document(after: [hole])
        let model = await ev.evaluate(doc)
        let warning = try #require(model.warning(for: doc.features[2]))
        #expect(warning.contains("“Slot” changed the part after these fins"))
        // The cut passed the fins by.
        #expect(model.body(BodyRef(step))?.lastFeature == step)

        // Moving both keeps them together, moving one doesn't.
        let both = document(after: [Feature(name: "Move", .move(Move(bodies: [BodyRef(wall), BodyRef(step)], translation: Vec3Expr(10, 0, 0))))])
        #expect(try await ev.evaluate(both).warning(for: #require(both.feature(step))) == nil)
        let one = document(after: [Feature(name: "Move", .move(Move(bodies: [BodyRef(wall)], translation: Vec3Expr(10, 0, 0))))])
        #expect(try await ev.evaluate(one).warning(for: #require(one.feature(step))) != nil)
    }

    @Test func finsStayFinsUnlessJoinedWithAPart() async throws {
        let ev = ModelEvaluator()
        let mirror = document(after: [Feature(name: "Mirror", .mirror(Mirror(bodies: [BodyRef(wall), BodyRef(step)], plane: .standard(.xz, offset: 40), merge: false)))])
        let mirrored = await ev.evaluate(mirror)
        #expect(mirrored.bodies.map(\.isSupport) == [false, true, false, true])
        #expect(mirrored.bodies.map(\.name) == ["Body 1", "Supports", "Body 2", "Supports"])
        for (target, tool) in [(wall, step), (step, wall)] {
            let doc = document(after: [Feature(name: "Join", .combine(Combine(target: BodyRef(target), tools: [BodyRef(tool)], operation: .join)))])
            let joined = await ev.evaluate(doc)
            #expect(joined.bodies.map(\.isSupport) == [false])
        }
    }

    @Test func aPatternedCutPassesTheFinsBy() async throws {
        let cut = UUID()
        let doc = document(after: [
            Feature(id: cut, name: "Slot", box(2, 40, 60, atX: -20, y: 0, z: -1, .cut)),
            Feature(name: "Slots", .pattern(Pattern(features: [cut], layout: .linear(direction: .x, count: 3, spacing: 15)))),
        ])
        let model = await ModelEvaluator().evaluate(doc)
        #expect(model.status.values.allSatisfy { $0 == .ok })
        #expect(model.body(BodyRef(step))?.lastFeature == step)
    }

    @Test func onlyThePickedFacesCount() async throws {
        let ev = ModelEvaluator()
        // A second overhang, on the other side.
        var doc = document()
        doc.features.insert(Feature(name: "Other shelf", box(60, 20, 5, y: 15, z: 20, .join)), at: 2)
        let all = await ev.evaluate(doc)
        #expect(all.supports[step]?.regions.count == 2)
        let part = try #require(all.body(BodyRef(wall)))
        let under = try #require(part.shape.faceInfos.firstIndex { $0.normal.z < -0.99 && abs($0.centroid.z - 20) < 1e-6 })
        let face = try #require(all.faceRef(body: part.ref, face: under))
        doc.features[3].kind = .supports(Supports(faces: [face]))
        let picked = await ev.evaluate(doc)
        #expect(picked.supports[step]?.regions.map(\.faces) == [[under]])
        #expect(try #require(picked.body(BodyRef(step))?.shape.bounds).min.y > 0)
        // A face that doesn't hang over says so.
        let top = try #require(part.shape.faceInfos.firstIndex { $0.normal.z > 0.99 })
        let topRef = try #require(all.faceRef(body: part.ref, face: top))
        doc.features[3].kind = .supports(Supports(faces: [topRef]))
        let none = await ev.evaluate(doc)
        #expect(none.warning(for: doc.features[3]) == "The picked faces don't lean out more than 60°, so there are no fins")
    }

    @Test func warnsAboutWhatWontPrint() async throws {
        let doc = document(Supports([.thickness: 0.4, .toothWidth: 0.4]))
        let warnings = try await ModelEvaluator().evaluate(doc).warnings(for: #require(doc.feature(step)))
        #expect(warnings == ["Fins this thin don't print with a 0.4 mm nozzle", "Teeth this narrow don't print with a 0.4 mm nozzle"])
    }

    @Test func warnsAboutATextureItHolds() async throws {
        var doc = document()
        doc.features.insert(Feature(name: "Knit", .texture(Texture(body: BodyRef(wall), pattern: .knit))), at: 2)
        let ev = ModelEvaluator(displayMeshes: false)
        #expect(await ev.evaluate(doc).warning(for: doc.features[3])?.contains("has a texture") == true)
        // Also when it comes after the fins.
        doc.features.swapAt(2, 3)
        #expect(await ev.evaluate(doc).warning(for: doc.features[2])?.contains("has a texture") == true)
        // Not on a face they don't touch.
        let part = try #require(await ev.evaluate(doc).body(BodyRef(wall)))
        let top = try #require(part.shape.faceInfos.first { $0.normal.z > 0.99 })
        doc.features[3].kind = .texture(Texture(body: BodyRef(wall), faces: [FaceRef(body: BodyRef(wall), signature: FaceSignature(top))], pattern: .knit))
        #expect(await ev.evaluate(doc).warning(for: doc.features[2]) == nil)
    }

    /// A face inside another body has no overhang of its own: it isn't open, whatever its angle.
    @Test func aBuriedFaceIsntAnOverhang() async throws {
        let foot = UUID(), post = UUID(), sign = UUID(), step = UUID()
        var doc = Document()
        doc.features = [
            Feature(id: foot, name: "Foot", box(36, 36, 5, y: 0, z: 0)),
            Feature(id: post, name: "Post", box(12, 12, 52, y: 0, z: 3)),
            Feature(id: sign, name: "Sign", box(58, 16, 6, atX: 14, y: 0, z: 42)),
            Feature(id: step, name: "Fins", .supports(Supports())),
        ]
        let model = await ModelEvaluator().evaluate(doc)
        let bare = PrintAnalysis.analyze(meshes: model.bodies.filter { !$0.isSupport }.map { model.meshes[$0.ref]! }, preset: .bambuA1Mini)
        #expect(abs(bare.overhangArea - (12 * 12 + 58 * 16)) < 1)
        let check = model.printAnalysis(of: model.bodies, preset: .bambuA1Mini)
        #expect(check.overhangArea == 0 && abs(check.carriedArea - 58 * 16) < 1)
    }

    /// What fins don't reach stays an overhang in the print check, though its face has fins elsewhere.
    @Test func thePrintCheckCountsWhatStillHangsFree() async throws {
        let wall = UUID(), step = UUID()
        var doc = Document()
        doc.features = [
            Feature(id: wall, name: "Wall", box(100, 6, 40, y: 3, z: 0)),
            Feature(name: "Shelf", box(100, 20, 5, y: -9, z: 30, .join)),
            Feature(name: "Step", box(50, 20, 28.7, atX: -25, y: -9, z: 0, .join)),
            Feature(id: step, name: "Fins", .supports(Supports([.gap: 0.4]))),
        ]
        let model = await ModelEvaluator().evaluate(doc)
        let open = try #require(model.supports[step]).openArea
        #expect(open > 500)
        let check = model.printAnalysis(of: model.bodies, preset: .bambuA1Mini)
        #expect(abs(check.overhangArea - open) < 1 && !check.overhangTriangles.isEmpty)
        #expect(check.carriedArea > 500 && abs(check.carriedArea + check.overhangArea - 1900) < 5)
    }

    /// Fins of one step are in the way of the next, and need none themselves.
    @Test func aSecondStepKeepsOffTheFirst() async throws {
        let more = UUID()
        let doc = document(after: [Feature(id: more, name: "More", .supports(Supports([.direction: 0])))])
        let model = await ModelEvaluator().evaluate(doc)
        #expect(model.status[more] == .ok)
        #expect(model.supports[more]?.regions.allSatisfy { $0.body == BodyRef(wall) } == true)
        if let second = model.body(BodyRef(more)) {
            let first = try fins(model)
            let near = try #require(second.shape.distance(to: first.shape))
            #expect(near.distance > 0.19)
        }
    }

    @Test func thePrintCheckTellsCarriedFromOpen() async throws {
        let ev = ModelEvaluator()
        var doc = document()
        let model = await ev.evaluate(doc)
        let all = model.printAnalysis(of: model.bodies, preset: .bambuA1Mini)
        #expect(all.overhangArea == 0 && abs(all.carriedArea - 60 * 19) < 0.1)
        #expect(all.carriedFaces(of: model.bodies.map { model.meshes[$0.ref]! }).count == 1)
        // With the fins hidden the overhang is in the air again.
        let bare = model.printAnalysis(of: [model.bodies[0]], preset: .bambuA1Mini)
        #expect(abs(bare.overhangArea - 60 * 19) < 0.1 && bare.carriedArea == 0)
        // So is one the fins no longer fit.
        doc.features.append(Feature(name: "Shorter", box(70, 5, 20, y: -18, z: 25, .cut)))
        let changed = await ev.evaluate(doc)
        #expect(changed.printAnalysis(of: changed.bodies, preset: .bambuA1Mini).overhangArea > 500)
        // What the step left out because it prints anyway counts as neither.
        let lip = await ev.evaluate(document(depth: 1.5))
        let check = lip.printAnalysis(of: lip.bodies, preset: .bambuA1Mini)
        #expect(check.overhangArea == 0 && check.carriedArea == 0)
    }
}
