import FilletKernel
import Foundation
import Testing
import simd

@testable import FilletCore

/// Braces in a timeline: an arch standing on two legs, and Supports steps after it.
@Suite("Braces in a timeline")
struct BracesStepTests {
    let leg = UUID(), step = UUID(), other = UUID()

    private func box(_ x: Double, _ y: Double, _ z: Double, at: SIMD3<Double>, _ operation: FilletCore.Operation = .newBody) -> FeatureKind {
        .primitive(Primitive(kind: .box, plane: .standard(.xy, offset: Expr(at.z)), position: Point2Expr(Expr(at.x), Expr(at.y)),
                             dimensions: [Expr(x), Expr(y), Expr(z)], operation: operation))
    }

    private func document(_ steps: [Feature], before: [Feature] = []) -> Document {
        var doc = Document()
        doc.features = before + [
            Feature(id: leg, name: "Leg", box(10, 10, 70, at: SIMD3(-35, 0, 0))),
            Feature(name: "Other leg", box(10, 10, 70, at: SIMD3(35, 0, 0))),
            Feature(name: "Top", box(80, 10, 10, at: SIMD3(0, 0, 60), .join)),
        ] + steps
        return doc
    }

    private func supports(_ id: UUID, _ braces: Supports.Braces = .automatic, faces: [FaceRef] = [], bodies: [BodyRef] = []) -> Feature {
        var s = Supports(bodies: bodies, faces: faces)
        s.braces = braces
        return Feature(id: id, name: "Supports", .supports(s))
    }

    @Test func bracesAPartThatWouldTip() async throws {
        let doc = document([supports(step)]), model = await ModelEvaluator().evaluate(doc)
        let report = try #require(model.supports[step]), braces = try #require(report.bracing.first?.braces)
        let body = try #require(model.body(BodyRef(step)))
        #expect(body.isSupport && braces.pieces.count == 1 && report.pieces[braces.pieces.lowerBound].isBrace && report.pieces[braces.pieces.lowerBound].braces == braces.count)
        #expect(abs(report.pieces[braces.pieces.lowerBound].volume - braces.volume) < 1e-9 && braces.grams() > 1)
        #expect(report.piece(ofFace: body.shape.faceCount - 1) == braces.pieces.lowerBound)
        #expect(Set(braces.faces.keys) == [BodyRef(leg)])
        // The check says so with the braces, and warns without.
        let held = model.tipVerdict(of: model.bodies)
        #expect(held.open.isEmpty && held.held.first?.braces?.step == step && held.risk == .none)
        let bare = model.tipVerdict(of: model.bodies.filter { !$0.isSupport })
        #expect(bare.held.isEmpty && bare.risk == .likely && bare.open.first?.bodies == [BodyRef(leg)])
        #expect(try model.tipVerdict(of: [EvaluatedBody(ref: BodyRef(other), name: "", shape: block(0, 0, 0, 20, 20, 20), lastFeature: other)]) == TipVerdict())
    }

    private static let printers = [PrinterPreset.bambuA1Mini, .bambuP1S, .custom(x: 180, y: 180, z: 180)]

    private func on(_ printer: PrinterPreset, _ doc: Document) -> Document {
        var doc = doc
        (doc.printer, doc.customBedSize) = (printer.id, printer.bedSize)
        return doc
    }

    /// `automatic` goes by whether the printer's bed moves. Who asks for braces gets the same ones everywhere, and they
    /// hold more where nothing shakes them.
    @Test(arguments: printers) func automaticGoesByThePrintersBed(printer: PrinterPreset) async throws {
        let doc = on(printer, document([supports(step)])), model = await ModelEvaluator().evaluate(doc)
        let part = try #require(model.supports[step]?.bracing.first), bare = model.tipVerdict(of: model.bodies.filter { !$0.isSupport })
        #expect(bare.risk == part.alone.risk && bare.open.map(\.bodies) == [part.bodies])
        if printer.bedMoves {
            #expect(part.braces != nil && part.alone.risk == .likely && model.tipVerdict(of: model.bodies).open.isEmpty)
        } else {
            #expect(part.outcome == .stillBed && part.alone.risk == .possible && model.supports[step]?.pieces.contains(where: \.isBrace) == false)
            #expect(model.tipVerdict(of: model.bodies).open.first?.stance == part.alone && model.warnings(for: doc.features[3]).isEmpty)
        }
        let asked = await ModelEvaluator().evaluate(on(printer, document([supports(step, .on)])))
        var braces = try #require(asked.supports[step]?.bracing.first?.braces)
        let known = try #require(await ModelEvaluator().evaluate(document([supports(step, .on)])).supports[step]?.bracing.first?.braces)
        #expect(printer.bedMoves ? braces.hold == known.hold : braces.hold > known.hold)
        braces.hold = known.hold
        #expect(braces == known && asked.tipVerdict(of: asked.bodies).open.isEmpty)
    }

    /// `on` is about what may tip, on every printer. Something that stands firmly only gets braces when nothing else in the
    /// step needs them.
    @Test(arguments: printers) func onLeavesFirmPartsAlone(printer: PrinterPreset) async throws {
        let cube = Feature(id: other, name: "Cube", box(20, 20, 20, at: SIMD3(0, 60, 0)))
        // A wall that only may tip, beside one that is likely to.
        let wall = Feature(name: "Wall", box(70, 5, 70, at: SIMD3(0, -60, 0)))
        let model = await ModelEvaluator().evaluate(on(printer, document([cube, wall, supports(step, .on)])))
        let bracing = try #require(model.supports[step]?.bracing)
        #expect(bracing.count == 3 && bracing.filter { $0.braces != nil }.flatMap(\.bodies).count == 2, "\(bracing)")
        #expect(bracing.first { $0.bodies == [BodyRef(other)] }?.outcome == .firm)
        let alone = await ModelEvaluator().evaluate(on(printer, document([cube, supports(step, .on, bodies: [BodyRef(other)])])))
        #expect(alone.supports[step]?.bracing.map(\.bodies) == [[BodyRef(other)]] && alone.supports[step]?.bracing[0].braces != nil)
    }

    /// A step that only had braces isn't wrong once the bed stays still. One for a part that stands firmly has nothing to do.
    @Test func havingNoneOnAStillBedIsNoWarning() async throws {
        for (height, warnings) in [(70.0, []), (20, ["Nothing leans out more than 60°, so there are no fins"])] {
            var doc = Document(printer: PrinterPreset.bambuP1S.id)
            doc.features = [Feature(name: "Block", box(20, height / 10, height, at: .zero)), supports(step)]
            #expect(await ModelEvaluator().evaluate(doc).warnings(for: doc.features[1]) == warnings)
        }
    }

    /// Another printer does the step again, and gives what a design gets that always had that one. One without
    /// braces, like every one from before there were any, has nothing to do with the bed.
    @Test func switchingThePrinterDoesTheStepAgain() async throws {
        let ev = ModelEvaluator(recordsTimings: true), design = document([supports(step)])
        var model = await ev.evaluate(design)
        let first = model.supports[step]
        for printer in [.bambuP1S, Self.printers[2], .bambuP1S, .bambuA1Mini] {
            let doc = on(printer, design), fresh = await ModelEvaluator().evaluate(doc)
            model = await ev.evaluate(doc)
            #expect(await ev.lastStepTimings.map(\.feature) == [step], "\(printer.name)")
            #expect(model.supports == fresh.supports && model.tipVerdict(of: model.bodies) == fresh.tipVerdict(of: fresh.bodies), "\(printer.name)")
            #expect((model.supports[step] == first) == printer.bedMoves, "\(printer.name)")
        }
        let plain = document([supports(step, .off)]), old = await ev.evaluate(plain)
        for printer in Self.printers {
            #expect(await ev.evaluate(on(printer, plain)).supports == old.supports)
            #expect(await ev.lastStepTimings.isEmpty)
        }
    }

    /// A design from before there were braces stays as it is.
    @Test func anOldStepGetsNone() async throws {
        let json = #"{"id": "\#(step.uuidString)", "name": "Fins", "kind": {"type": "supports"}}"#
        let old = try JSONDecoder().decode(Feature.self, from: Data(json.utf8))
        let model = await ModelEvaluator().evaluate(document([old]))
        #expect(model.supports[step]?.bracing == [] && model.supports[step]?.pieces.contains(where: \.isBrace) == false)
    }

    @Test func aSecondStepLeavesItToTheFirst() async throws {
        let model = await ModelEvaluator().evaluate(document([supports(step), supports(other, .on)]))
        #expect(model.supports[other]?.bracing.map(\.outcome) == [.bracedBefore(step: step)])
    }

    @Test func warnsWhenThePartChangesAfterIt() async throws {
        let cut = Feature(name: "Notch", box(4, 20, 5, at: SIMD3(-35, 0, 40), .cut))
        let doc = document([supports(step), cut]), model = await ModelEvaluator().evaluate(doc)
        #expect(try model.warning(for: #require(doc.feature(step)))?.contains("“Notch” changed the part") == true)
        #expect(model.tipVerdict(of: model.bodies).risk == .likely)
        #expect(model.changeAfterFins(of: step, in: doc)?.id == cut.id)
    }

    /// Of two bodies in one part that both changed it names the first one's step, and the same one every time.
    @Test func namesTheSameStepWhenTwoBodiesChange() async throws {
        var doc = Document()
        doc.features = [
            Feature(id: leg, name: "Left half", box(30, 4, 70, at: SIMD3(-15, 0, 0))), Feature(id: other, name: "Right half", box(30, 4, 70, at: SIMD3(15, 0, 0))), supports(step),
            Feature(name: "Left notch", box(4, 10, 5, at: SIMD3(-15, 0, 60), .cut)), Feature(name: "Right notch", box(4, 10, 5, at: SIMD3(15, 0, 60), .cut)),
        ]
        for _ in 0..<4 {
            let model = await ModelEvaluator().evaluate(doc)
            #expect(model.supports[step]?.bracing.first?.braces?.faces.count == 2)
            #expect(model.warnings(for: doc.features[2]).contains { $0.hasPrefix("“Left notch” changed the part") }, "\(model.warnings(for: doc.features[2]))")
        }
    }

    /// A texture makes a part heavier without changing its shape: the check looks again.
    @Test func aTextureCountsInTheCheck() async throws {
        var doc = document([])
        let ev = ModelEvaluator(), bare = await ev.evaluate(doc)
        doc.features.append(Feature(name: "Dots", .texture(Texture(body: BodyRef(leg), pattern: .dots, values: ["height": 0.5, "diameter": 6, "spacing": 8, "rowSpacing": 7]))))
        let dotted = await ev.evaluate(doc), before = try #require(bare.tipVerdict(of: bare.bodies).open.first), after = try #require(dotted.tipVerdict(of: dotted.bodies).open.first)
        #expect(after.stance.hold != before.stance.hold, "\(after.stance.hold), \(before.stance.hold)")
    }

    /// Fins count in the check too, as long as they are printed along and fit, and for a later step.
    @Test func finsHoldAPartInTheCheck() async throws {
        let plate = UUID(), ev = ModelEvaluator()
        var doc = Document()
        doc.features = [
            Feature(id: plate, name: "Plate", box(84, 4, 80, at: SIMD3(0, 2, 0))), Feature(name: "Arm", box(84, 31, 6, at: SIMD3(0, -14.5, 15), .join)),
            supports(step), supports(other),
        ]
        let model = await ev.evaluate(doc)
        #expect(model.supports[step]?.bracing.map(\.outcome) == [.heldByFins] && model.supports[other]?.bracing.map(\.outcome) == [.heldByFins])
        let held = model.tipVerdict(of: model.bodies)
        #expect(held.open.isEmpty && held.held.map(\.fins) == [[step]] && held.held.first?.braces == nil && held.held.first?.stance.risk == .likely)
        #expect(model.tipVerdict(of: model.bodies.filter { !$0.isSupport }).risk == .likely)
        // The same where the bed stays still: without them it may tip.
        doc.printer = PrinterPreset.bambuP1S.id
        let calm = await ev.evaluate(doc), still = calm.tipVerdict(of: calm.bodies)
        #expect(calm.supports[step]?.bracing.map(\.outcome) == [.heldByFins] && calm.supports[step]?.bracing.first?.withoutFins?.risk == .possible)
        #expect(still.open.isEmpty && still.held.map(\.fins) == [[step]] && still.held.first?.stance.risk == .possible)
        doc.printer = PrinterPreset.default.id
        // Changed after them, they hold nothing any more.
        doc.features.append(Feature(name: "Hole", box(8, 20, 8, at: SIMD3(0, 0, 60), .cut)))
        let changed = await ev.evaluate(doc)
        #expect(changed.tipVerdict(of: changed.bodies).risk == .likely)
    }

    /// Someone who picks faces says what to hold up: no frame comes with it, but the step tells.
    @Test func pickedFacesAloneBringNoBraces() async throws {
        let ev = ModelEvaluator()
        var doc = document([])
        let model = await ev.evaluate(doc), body = try #require(model.bodies.first)
        let under = try #require(body.shape.faceInfos.firstIndex { $0.normal.z < -0.99 && $0.centroid.z > 50 })
        let face = try #require(model.faceRef(body: body.ref, face: under))
        doc.features.append(supports(step, faces: [face]))
        let picked = await ev.evaluate(doc)
        #expect(picked.supports[step]?.bracing.map(\.outcome) == [.unasked] && picked.supports[step]?.fins ?? 0 > 0)
        #expect(picked.warnings(for: doc.features[3]) == ["The part is likely to tip over while it prints: turn braces on to hold it"])
        doc.printer = PrinterPreset.bambuP1S.id
        let calm = await ev.evaluate(doc)
        #expect(calm.supports[step]?.bracing.map(\.outcome) == [.stillBed] && calm.warnings(for: doc.features[3]).isEmpty)
        doc.features[3] = supports(step, .on, faces: [face])
        #expect(await ev.evaluate(doc).supports[step]?.bracing.first?.braces != nil)
    }

    /// Braces say nothing about overhangs.
    @Test func bracesHoldNoOverhang() async throws {
        let ledge = Feature(name: "Ledge", box(40, 20, 3, at: SIMD3(0, 14, 62), .join))
        let bare = await ModelEvaluator().evaluate(document([ledge])), open = bare.overhangVerdict(of: bare.bodies, preset: .bambuA1Mini).verdict
        #expect(open.needsSupports)
        // A step for a post beside it, which only needs braces.
        let post = Feature(id: other, name: "Post", box(5, 5, 60, at: SIMD3(80, 0, 0)))
        let model = await ModelEvaluator().evaluate(document([ledge, post, supports(step, bodies: [BodyRef(other)])]))
        let report = try #require(model.supports[step])
        #expect(report.fins == 0 && report.bracing.first?.braces != nil)
        let after = model.overhangVerdict(of: model.bodies, preset: .bambuA1Mini).verdict
        #expect(after.needsSupports && abs(after.open - open.open) < 1)
        // One with both does what fins alone do.
        let both = await ModelEvaluator().evaluate(document([ledge, supports(step)])), fins = await ModelEvaluator().evaluate(document([ledge, supports(step, .off)]))
        #expect(both.supports[step]?.bracing.first?.braces != nil)
        #expect(both.overhangVerdict(of: both.bodies, preset: .bambuA1Mini).verdict.open == fins.overhangVerdict(of: fins.bodies, preset: .bambuA1Mini).verdict.open)
    }

    /// A texture is added to the mesh at the very end, wherever it is in the timeline. Plates keep clear of the
    /// highest of it, and where it is too deep for a tooth to reach through there are none.
    @Test(arguments: [false, true]) func keepsClearOfATexture(comesAfter: Bool) async throws {
        func model(depth: Double) async throws -> (EvaluatedModel, SupportsReport) {
            let knit = Feature(name: "Knit", .texture(Texture(body: BodyRef(leg), pattern: .knit, values: ["depth": Expr(depth)])))
            let doc = document(comesAfter ? [supports(step), knit] : [knit, supports(step)])
            let model = await ModelEvaluator().evaluate(doc)
            return (model, try #require(model.supports[step]))
        }
        let (deep, none) = try await model(depth: 1.2)
        #expect(none.bracing.first?.outcome == .impossible(.relief), "\(none.bracing)")
        #expect(deep.stepWarnings[step]?.contains { $0.contains("texture") } == true)
        let (fine, report) = try await model(depth: 0.3)
        let braces = try #require(report.bracing.first?.braces, "\(report.bracing)")
        #expect(braces.teeth > 0)
        // Between the teeth nothing of the printed part is nearer than most of the gap.
        let part = try #require(fine.body(BodyRef(leg))).printMesh(), frame = try #require(fine.body(BodyRef(step)))
        let columns = SolidColumns(meshes: [try frame.shape.tessellate()])
        var touching: Set<Int> = []
        for p in part.positions {
            let q = SIMD3<Double>(p)
            for (dx, dy) in [(0.0, 0.0), (0, 0.2), (0, -0.2)] where !columns.isFree(at: SIMD2(q.x + dx, q.y + dy), from: q.z - 0.01, to: q.z + 0.01) { touching.insert(Int(q.z.rounded())) }
        }
        // Only at the heights of teeth: a millimetre each, every 8 mm.
        #expect(touching.count <= 5 * 3, "\(touching.sorted())")
    }

    /// A texture that goes into the part stands in nobody's way, and every tooth goes on until it touches, also
    /// where it meets a hollow.
    @Test(arguments: [0.5, 1]) func reachesIntoTheHollowsOfATexture(depth: Double) async throws {
        let dimples = Feature(name: "Dimples", .texture(Texture(body: BodyRef(leg), pattern: .dots, values: [
            "height": Expr(depth), "diameter": Expr(6), "spacing": Expr(10), "rowSpacing": Expr(9), "raised": Expr(0)])))
        let model = await ModelEvaluator().evaluate(document([dimples, supports(step)])), report = try #require(model.supports[step])
        let braces = try #require(report.bracing.first?.braces, "\(report.bracing)")
        let part = SolidColumns(meshes: [try #require(model.body(BodyRef(leg))).printMesh()]), frame = try #require(model.body(BodyRef(step))).shape.tessellate()
        // Of the frame only the four corners at the end of each tooth are in the part, and all of those are. The fins
        // reach the arch further up.
        let inside = frame.positions.map { SIMD3<Double>($0) }.filter { $0.z < 50 && !part.isFree(at: SIMD2($0.x, $0.y), from: $0.z - 0.01, to: $0.z + 0.01) }
            .reduce(into: [SIMD3<Double>]()) { corners, p in if !corners.contains(where: { simd_distance($0, p) < 0.1 }) { corners.append(p) } }
        #expect(inside.count == 4 * braces.teeth, "\(inside.count) corners of \(braces.teeth) teeth")
    }

    /// A hidden body isn't printed, so nothing keeps clear of it, unless the step names it. Hiding one
    /// recomputes a step only when it stands before it.
    @Test func hiddenBodiesArentInTheWay() async throws {
        let flat = UUID()
        var doc = document([supports(step)], before: [Feature(id: flat, name: "Flat", box(200, 60, 8, at: SIMD3(0, 0, 0)))])
        let ev = ModelEvaluator(recordsTimings: true)
        let shown = await ev.evaluate(doc)
        #expect(shown.supports[step]?.bracing.first?.bodies.contains(BodyRef(flat)) == true)
        doc.hiddenBodies = [BodyRef(flat)]
        let hidden = await ev.evaluate(doc)
        #expect(await ev.lastStepTimings.map(\.feature) == [step])
        #expect(hidden.supports[step]?.bracing.first?.bodies == [BodyRef(leg)] && hidden.supports[step]?.bracing.first?.braces != nil)
        // Its own fins, or a body that comes later, change nothing.
        doc.hiddenBodies.insert(BodyRef(step))
        _ = await ev.evaluate(doc)
        #expect(await ev.lastStepTimings.isEmpty)
        doc.features[4] = supports(step, bodies: [BodyRef(flat), BodyRef(leg)])
        let named = await ev.evaluate(doc)
        #expect(named.supports[step]?.bracing.first?.bodies.contains(BodyRef(flat)) == true)
    }

    /// Where a picked side meets a face that isn't picked, its edge is no lowest point in the air.
    @Test func aPickedSteepSideIsNoOverhang() async throws {
        let ev = ModelEvaluator()
        // A post that widens a little upwards, on a foot.
        var doc = Document()
        let post = UUID()
        doc.features = [
            Feature(id: post, name: "Foot", box(12, 10, 8, at: SIMD3(0, 0, 0))),
            Feature(name: "Post", .primitive(Primitive(kind: .cone, plane: .standard(.xy, offset: 6), dimensions: [8, 14, 74], operation: .join))),
        ]
        let model = await ev.evaluate(doc)
        let body = try #require(model.bodies.first)
        let side = try #require(body.shape.faceInfos.firstIndex { $0.surface == .cone })
        doc.features.append(supports(step, .off, faces: [try #require(model.faceRef(body: body.ref, face: side))]))
        let picked = await ev.evaluate(doc), report = try #require(picked.supports[step])
        #expect(report.regions.isEmpty && report.steep == [body.ref: [side]])
        #expect(picked.warnings(for: doc.features[2]) == ["The picked faces don't lean out more than 60°, so there are no fins",
                                                          "The part is likely to tip over while it prints: turn braces on to hold it"])
        doc.printer = PrinterPreset.bambuP1S.id
        #expect(await ev.evaluate(doc).warnings(for: doc.features[2]).last == "The part may tip over while it prints: turn braces on to hold it")
    }

    @Test func aFaceHeldByAnotherStepSaysSo() async throws {
        let wall = UUID(), ev = ModelEvaluator()
        var doc = Document()
        doc.features = [
            Feature(id: wall, name: "Wall", box(12, 40, 12, at: SIMD3(0, 0, 0))), Feature(name: "Roof", box(12, 20, 5, at: SIMD3(0, 28, 7), .join)),
            supports(step, .off),
        ]
        let first = await ev.evaluate(doc)
        let region = try #require(first.supports[step]?.regions.first), face = try #require(first.faceRef(body: BodyRef(wall), face: region.faces[0]))
        #expect(region.pieces.isEmpty == false)
        doc.features.append(supports(other, .off, faces: [face]))
        let second = try #require(await ev.evaluate(doc).supports[other])
        #expect(second.fins == 0 && !second.regions.isEmpty)
        #expect(second.regions.allSatisfy { $0.area < 4 || $0.outcome == .leftOut(.held) && $0.heldBy == step }, "\(second.regions.map(\.outcome))")
    }
}
