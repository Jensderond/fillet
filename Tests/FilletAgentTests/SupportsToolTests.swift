import FilletCore
import FilletKernel
import FilletViewport
import Foundation
import Testing

@testable import FilletAgent

/// A shelf with fins made by hand, so these tests don't depend on where Fillet would put them: a
/// 50 mm wide block with a 22 mm deep opening under its top, and two walls standing in it.
@MainActor
struct FinnedShelf {
    let client = Client()
    let shelf: BodyRef
    let step: UUID
    var model: EvaluatedModel
    /// The ceiling of the opening: a face of 50 × 22 mm at z = 25.
    let ceiling: Int

    init() async throws {
        try await client.ok("primitive", ["kind": "box", "dimensions": [50, 30, 35], "name": "Shelf"])
        try await client.ok("primitive", ["kind": "box", "dimensions": [50, 22, 25], "at": [0, -4, 0], "operation": "cut", "targets": "Shelf", "name": "Opening"])
        try await client.ok("supports", ["name": "Fins"])
        let doc = client.workspace.document
        model = await client.workspace.evaluated()
        shelf = BodyRef(try #require(doc.features.first).id)
        step = try #require(doc.features.last).id
        let part = try #require(model.body(shelf))
        ceiling = try #require(part.shape.faceInfos.firstIndex { $0.normal.z < -0.99 && abs($0.centroid.z - 25) < 1e-6 })
        // The real fins, if any, make way for these.
        model.bodies.removeAll(where: \.isSupport)
        let fins = try Shape.box(corner: Vec3(-15, -15, 0), size: Vec3(0.8, 21, 24.8))
            .fused(with: .box(corner: Vec3(15, -15, 0), size: Vec3(0.8, 21, 24.8)))
        var body = part
        (body.ref, body.shape, body.lastFeature, body.isSupport) = (BodyRef(step), fins, step, true)
        model.bodies.append(body)
        model.meshes[body.ref] = try fins.tessellate(linearDeflection: 0.1, angularDeflection: 0.3)
        report([region(.carried(fins: 2))])
    }

    func region(_ outcome: SupportsReport.Outcome, faces: [Int]? = nil, area: Double = 1100) -> SupportsReport.Region {
        SupportsReport.Region(body: shelf, faces: faces ?? [ceiling], area: area, center: Vec3(0, -4, 25), lowest: 25, outcome: outcome)
    }

    mutating func report(_ regions: [SupportsReport.Region]) {
        model.supports[step] = SupportsReport(fins: 2, teeth: 10, tallest: 24.8, regions: regions)
    }

    var resolver: Resolver { Resolver(document: client.workspace.document, model: model) }

    func check(_ bodies: [EvaluatedBody]? = nil, angle: Double = 45) -> JSONValue {
        Report.printCheck(bodies ?? model.bodies, resolver, angle: angle)
    }
}

@Suite("Supports tool")
@MainActor
struct SupportsToolTests {
    private func shelf() async throws -> Client {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [50, 30, 35], "name": "Shelf"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [50, 22, 25], "at": [0, -4, 0], "operation": "cut", "targets": "Shelf", "name": "Opening"])
        return c
    }

    private func step(_ c: Client, _ name: String = "Fins") throws -> Supports {
        guard case .supports(let s) = try #require(c.workspace.document.features.first { $0.name == name }).kind else {
            throw ToolError("“\(name)” isn't a supports step")
        }
        return s
    }

    /// A value added to the list is an argument of the tool, with its default, limits and help.
    @Test func takesEveryValueOfTheList() async throws {
        let c = Client()
        let tools = try await c.request("tools/list")["result"]?["tools"]?.array ?? []
        let schema = try #require(tools.first { $0["name"] == "supports" }?["inputSchema"])
        #expect(schema["required"] == [])
        for value in SupportsValue.allCases {
            let text = try #require(schema["properties"]?[value.argument]?["description"]?.string, "\(value.argument)")
            #expect(text.contains(value.limits) && text.contains(value.help))
            if let standard = value.defaultValue { #expect(text.contains("default \(Expr(standard))")) }
        }
        #expect(SupportsValue.sideGap.argument == "side_gap" && SupportsValue.toothSpacing.argument == "tooth_spacing")
    }

    @Test func plainCallWorksOnEverythingWithTheDefaults() async throws {
        let c = try await shelf()
        let r = try await c.ok("supports")
        #expect(r["step"]?["type"] == "supports" && r["step"]?["name"] == "Supports 1" && r["step"]?["status"] == "ok")
        #expect(r["supports"]?["fins"]?.int != nil && r["supports"]?["overhangs"]?.array != nil)
        #expect(try step(c, "Supports 1") == Supports())
        // The shelf itself stays as it was.
        #expect(await c.workspace.evaluated().bodies.first?.lastFeature == c.workspace.document.features[1].id)
    }

    /// Where the bed stays still a part gets no braces by itself, and the answers say why.
    @Test func saysWhatThePrintersBedHasToDoWithBraces() async throws {
        for printer in [PrinterPreset.bambuA1Mini, .bambuP1S] {
            let c = Client()
            try await c.ok("new_design", ["printer": .string(printer.id), "replace_current": true])
            try await c.ok("primitive", ["kind": "box", "dimensions": [60, 3, 70], "name": "Plate"])
            let part = try #require(try await c.ok("supports")["supports"]?["bracing"]?.array?.first)
            #expect((part["braces"]?.int ?? 0 > 0) == printer.bedMoves)
            #expect(part["no_braces"]?.string == (printer.bedMoves ? nil : "this printer's bed stays still, so braces are often not needed: set `braces` to on to have them"))
            let on = try await c.ok("supports", ["name": "Supports 1", "replace": true, "braces": "on"])
            #expect(on["supports"]?["bracing"]?.array?.first?["braces"]?.int ?? 0 > 0)
        }
    }

    /// A file takes a word for `braces` that it doesn't know for off. An agent that writes one hears about it.
    @Test func refusesAWordForBracesItDoesntKnow() async throws {
        let c = try await shelf()
        try await c.ok("supports", ["name": "Fins", "braces": "on"])
        for wrong: JSONValue in ["auto", "On", "sometimes", true, 1] {
            let answer = try await c.call("edit_feature", ["feature": "Fins", "changes": ["kind": ["braces": wrong]]])
            #expect(answer.isError && answer.text.contains("automatic, on or off"), "\(wrong): \(answer.text)")
            #expect(try step(c).braces == .on)
        }
        #expect(try await c.call("supports", ["name": "More", "braces": "auto"]).isError)
        for (word, braces): (JSONValue, Supports.Braces) in [("off", .off), (nil, .automatic), ("on", .on)] {
            try await c.ok("edit_feature", ["feature": "Fins", "changes": ["kind": ["braces": word]]])
            #expect(try step(c).braces == braces)
        }
    }

    @Test func passesValuesOnAsNumbersOrExpressions() async throws {
        let c = try await shelf()
        try await c.ok("set_parameter", ["name": "layer", "expression": 0.2])
        try await c.ok("supports", ["name": "Fins", "bodies": "Shelf", "gap": "2 * layer", "side_gap": 0.5, "tooth_width": 1,
                                    "tooth_spacing": 6, "foot": 0, "direction": 90])
        let s = try step(c)
        #expect(s == Supports(bodies: s.bodies, [.gap: "2 * layer", .sideGap: 0.5, .toothWidth: 1, .toothSpacing: 6, .foot: 0, .direction: 90]))
        #expect(s.bodies == [BodyRef(c.workspace.document.features[0].id)])
        let summary = try await c.ok("get_feature", ["feature": "Fins"])["summary"]?.string
        #expect(summary == "fins every 8 under the overhangs of Shelf, gap=2 * layer side_gap=0.5 tooth_spacing=6 foot=0 direction=90")
        // In place, with the defaults again.
        let again = try await c.ok("supports", ["name": "Fins", "replace": true, "spacing": 6])
        #expect(again["step"]?["replaced"] == true)
        #expect(try step(c) == Supports([.spacing: 6]))
    }

    @Test func picksFacesByIndexOrFilter() async throws {
        let c = try await shelf()
        try await c.ok("primitive", ["kind": "box", "dimensions": [10, 10, 10], "at": [60, 0, 0], "name": "Block"])
        let down: JSONValue = ["normal": [0, 0, -1], "within": ["min": [-30, -20, 20], "max": [30, 20, 30]]]
        let faces = try await c.ok("list_faces", ["body": "Shelf", "filter": down])["faces"]?.array
        let ceiling = try #require(faces?.first?["index"])
        // A filter looks on every body, an index needs to know which.
        try await c.ok("supports", ["name": "Fins", "faces": down])
        let byFilter = try step(c)
        #expect(byFilter.faces.count == 1 && byFilter.faces[0].signature.centroid.z == 25 && byFilter.bodies == [byFilter.faces[0].body])
        let which = try await c.call("supports", ["faces": [ceiling]])
        #expect(which.isError && which.text.contains("`bodies`"))
        try await c.ok("supports", ["name": "By index", "bodies": "Shelf", "faces": [ceiling]])
        #expect(try step(c, "By index").faces == byFilter.faces)
        let none = try await c.call("supports", ["bodies": "Block", "faces": down])
        #expect(none.isError && none.text.contains("No face of “Block”"))
        let nowhere = try await c.call("supports", ["faces": ["radius": 3, "type": "sphere"]])
        #expect(nowhere.isError && nowhere.text.contains("matches"))
        try await c.ok("supports", ["name": "All", "bodies": "Shelf", "faces": "all"])
        #expect(try step(c, "All").faces.isEmpty)
    }

    /// The phone a stand holds is hidden, not printed: it gets no fins.
    @Test func leavesHiddenBodiesOut() async throws {
        let c = try await shelf()
        try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 60], "at": [0, 0, 40], "name": "Phone"])
        try await c.ok("supports", ["name": "Both"])
        #expect(try step(c, "Both").bodies.isEmpty)
        try await c.ok("set_body_visibility", ["bodies": "Phone", "visible": false])
        try await c.ok("supports", ["name": "Fins"])
        #expect(try step(c).bodies == [BodyRef(c.workspace.document.features[0].id)])
    }

    @Test func refusesWhatTheStepCannotUse() async throws {
        let c = try await shelf()
        let far = try await c.call("supports", ["spacing": 99])
        #expect(far.isError && far.text.contains("“Spacing” must be between 2 and 40 mm"))
        let nobody = try await c.call("supports", ["bodies": "Nope"])
        #expect(nobody.isError && nobody.text.contains("No body named"))
        #expect(c.workspace.document.features.count == 2)
        let empty = try await Client().call("supports")
        #expect(empty.isError && empty.text.contains("need a body"))
    }

    @Test func editsValuesByEitherName() async throws {
        let c = try await shelf()
        try await c.ok("supports", ["name": "Fins", "foot": 4])
        let r = try await c.ok("edit_feature", ["feature": "Fins", "changes": ["kind": ["tooth_width": 1, "sideGap": 0.6, "gap": "0.2 * 2", "foot": nil]]])
        #expect(r["supports"]?["fins"]?.int != nil)
        #expect(try step(c) == Supports([.toothWidth: 1, .sideGap: 0.6, .gap: "0.2 * 2"]))
        let doc = c.workspace.document
        let unknown = try await c.call("edit_feature", ["feature": "Fins", "changes": ["kind": ["tooth_size": 1]]])
        #expect(unknown.isError && unknown.text.contains("`tooth_size`") && unknown.text.contains("tooth_width"))
        let tooFar = try await c.call("edit_feature", ["feature": "Fins", "changes": ["kind": ["spacing": 99]]])
        #expect(tooFar.isError && tooFar.text.contains("“Spacing” must be"))
        #expect(c.workspace.document == doc)
        try await c.ok("edit_feature", ["feature": "Fins", "changes": ["name": "Legs", "suppressed": true]])
        #expect(c.workspace.document.features.last?.suppressed == true)
    }

    @Test func pointsTheStepAtOtherFaces() async throws {
        let c = try await shelf()
        try await c.ok("supports", ["name": "Fins"])
        // The step names no body, but there is only one.
        let r = try await c.ok("edit_feature", ["feature": "Fins", "faces": ["normal": [0, 0, -1]]])
        #expect(r["picked"] == "2 faces of “Shelf”")
        #expect(try step(c).faces.map(\.signature.centroid.z).sorted() == [0, 25])
        let back = try await c.ok("edit_feature", ["feature": "Fins", "faces": "all"])
        #expect(back["picked"] == "the overhangs of “Shelf”")
        let shelf = BodyRef(c.workspace.document.features[0].id)
        #expect(try step(c) == Supports(bodies: [shelf]))

        try await c.ok("primitive", ["kind": "box", "dimensions": [10, 10, 10], "at": [60, 0, 0], "name": "Block"])
        try await c.ok("supports", ["name": "More"])
        let which = try await c.call("edit_feature", ["feature": "More", "faces": ["extreme": "-z"]])
        #expect(which.isError && which.text.contains("give `body`"))
        try await c.ok("edit_feature", ["feature": "More", "body": "Block", "faces": ["extreme": "-z"]])
        #expect(try step(c, "More").faces.map(\.body) == [BodyRef(c.workspace.document.features[3].id)])
        let edges = try await c.call("edit_feature", ["feature": "More", "edges": "all"])
        #expect(edges.isError && edges.text.contains("give `faces`"))
    }

    @Test func aFaceFoundElsewhereIsCalledAFace() async throws {
        let c = Client()
        try await c.ok("set_parameter", ["name": "shift", "expression": 0])
        try await c.ok("primitive", ["kind": "box", "dimensions": [40, 40, 10], "position": ["shift", 0], "name": "Block"])
        try await c.ok("supports", ["name": "Fins", "faces": ["extreme": "-z"]])
        let moved = try await c.ok("set_parameter", ["name": "shift", "expression": 8])
        let warning = try #require(moved["design"]?["warnings"]?.array?.compactMap(\.string).first { $0.contains("may now work on") })
        #expect(warning.contains("“Fins” may now work on different faces") && warning.contains("`faces`"))
    }

    @Test func finsAreNoPlaceForFins() async throws {
        let sample = try await FinnedShelf()
        let r = sample.resolver
        #expect(throws: ToolError.self) { try FilletTools.overhangs(bodies: "Fins", faces: nil, hidden: [], r) }
        let (bodies, faces) = try FilletTools.overhangs(bodies: nil, faces: ["normal": [0, 0, -1]], hidden: [], r)
        #expect(bodies == [sample.shelf] && faces.allSatisfy { $0.body == sample.shelf })
        var again = Feature(name: "More", .supports(Supports()))
        #expect(throws: ToolError.self) { try FilletTools.repoint(&again, edges: nil, faces: "all", body: "Fins", r) }
    }

    /// The whole way with the fins Fillet makes: they are reported, carry the ceiling in the print
    /// check, and go along or stay out of an export.
    @Test func realFinsCarryTheCeiling() async throws {
        let c = try await shelf()
        let r = try await c.ok("supports", ["name": "Fins"])
        let check = try await c.ok("check_print"), design = try await c.ok("get_design")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("supports-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        func export(_ args: [String: JSONValue]) async throws -> JSONValue {
            try await c.ok("export", .object(args.merging(["format": "stl", "path": .string(url.path)]) { a, _ in a }))
        }
        let all = try await export([:]), part = try await export(["bodies": "Shelf"]), bare = try await export(["supports": false])
        #expect(r["supports"]?["fins"]?.int ?? 0 > 1)
        #expect(r["supports"]?["unsupported_area_mm2"] == 0 && r["design"]?["warnings"] == nil)
        #expect(r["changed_bodies"]?.array?.map { $0["name"] } == ["Fins"])
        #expect(design["bodies"]?.array?.map { $0["snap_off_fins"] } == [nil, true])
        #expect(check["open_overhang_area_mm2"] == 0 && check["overhang_area_mm2"] == 1100)
        #expect(check["overhangs"]?.array?.map { $0["carried_by"] } == ["Fins"])
        #expect(check["needs_supports"] == false && check["carried_overhang_area_mm2"] == 1100 && check["next"] == nil && check["overhang_angle"] == 60)
        #expect(r["supports"]?["pla_grams"]?.number ?? 0 > 1 && r["supports"]?["hold"] == nil && r["supports"]?["stiffness"] == nil)
        #expect(all["body_names"] == ["Shelf", "Fins"] && all["fins_left_out"] == nil)
        #expect(part["fins_left_out"] == ["Fins"] && bare["fins_left_out"] == ["Fins"])
    }

    /// The bare part for a slicer's own supports, in each format.
    @Test func exportsWithOrWithoutFins() async throws {
        let c = try await shelf()
        try await c.ok("supports", ["name": "Fins"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("supports-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        for format in ["3mf", "stl", "step"] {
            let bare = try await c.ok("export", ["format": .string(format), "path": .string(url.path), "supports": false])
            #expect(bare["body_names"] == ["Shelf"], "\(format)")
        }
        try await c.ok("export", ["format": "fillet", "path": .string(url.path), "supports": false])
        #expect(try Document(data: Data(contentsOf: url)).features.map(\.suppressed) == [false, false, true])
        try await c.ok("export", ["format": "fillet", "path": .string(url.path)])
        #expect(try Document(data: Data(contentsOf: url)) == c.workspace.document)
        #expect(c.workspace.document.features.allSatisfy { !$0.suppressed })
    }
}

@Suite("Supports in reports")
@MainActor
struct SupportsReportingTests {
    @Test func listsWhatNeedsAttentionFirst() async throws {
        var sample = try await FinnedShelf()
        sample.report([
            sample.region(.leftOut(.lip), faces: [1], area: 900), sample.region(.carried(fins: 2)),
            sample.region(.leftOut(.noRoom), faces: [2], area: 40), sample.region(.leftOut(.tooLow), faces: [3], area: 55.55),
        ])
        var report = try #require(sample.model.supports[sample.step])
        (report.directions, report.footWidths) = ([90], 3...3)
        let r = Report.supports(report, sample.resolver)
        #expect(r["fins"] == 2 && r["teeth"] == 10 && r["tallest_mm"] == 24.8 && r["foot_teeth"] == nil)
        #expect(r["directions"] == [90] && r["foot_mm"] == 3 && r["overhangs_note"] == nil)
        #expect(["pieces", "tied_groups", "hold", "stiffness", "bare_spots"].allSatisfy { r[$0] == nil })
        (report.directions, report.footWidths, report.footTeeth) = ([0, 30, 60, 90, 120], 3...4.62, 4)
        let star = Report.supports(report, sample.resolver)
        #expect(star["directions"] == "5 directions, a star" && star["foot_mm"] == [3, 4.6] && star["foot_teeth"] == 4)
        #expect(r["carried_area_mm2"] == 1100 && r["unsupported_area_mm2"] == 95.6)
        let overhangs = try #require(r["overhangs"]?.array)
        #expect(overhangs.map { $0["area_mm2"]?.number } == [55.6, 40, 1100, 900])
        #expect(overhangs[0]["left_out"] == "is too close to what is below it" && overhangs[0]["prints_without_fins"] == false)
        #expect(overhangs[1]["fins"] == 0 && overhangs[1]["try"]?.string?.contains("side_gap") == true)
        #expect(overhangs[2] == ["body": "Shelf", "faces": [.number(Double(sample.ceiling))], "area_mm2": 1100, "center": [0, -4, 25], "height": 25, "fins": 2])
        #expect(overhangs[3]["prints_without_fins"] == true && overhangs[3]["try"] == nil)
    }

    /// What an agent can act on: what comes off, what it weighs, where a fin is missing, what may fall over.
    @Test func saysWhatToBreakOffAndWhatIsWeak() async throws {
        let sample = try await FinnedShelf()
        var report = try #require(sample.model.supports[sample.step])
        report.pieces = [(1, 500.0), (2, 1000), (3, 1500)].map { SupportsReport.Piece(faces: 0..<1, fins: $0.0, volume: $0.1, height: 30) }
        (report.hold, report.stiffness) = (1, 0.15)
        report.bareSpots = [.init(point: Vec3(1, 2, 25), reason: .stuck)]
        let r = Report.supports(report, sample.resolver)
        #expect(r["pieces"] == 3 && r["tied_groups"] == [3, 2] && r["pla_grams"] == 3.7)
        #expect(r["bare_spots"] == [["at": [1, 2, 25], "why": "a fin couldn't come out from here"]])
        #expect(r["hold"] == nil && r["stiffness"] == nil)
        (report.hold, report.stiffness) = (0.4, 0.05)
        report.bareSpots = Array(repeating: .init(point: .zero, reason: .noRoom), count: 12)
        let weak = Report.supports(report, sample.resolver)
        #expect(weak["hold"] == 0.4 && weak["stiffness"] == 0.05 && weak["hold_note"]?.string?.contains("`foot`") == true)
        #expect(weak["bare_spots"]?.array?.count == 8 && weak["bare_spots_note"] == "8 of 12")
    }

    @Test func keepsLongListsShort() async throws {
        var sample = try await FinnedShelf()
        sample.report((0..<30).map { sample.region(.leftOut(.lip), faces: Array(0..<(20 + $0)), area: Double($0)) } + [sample.region(.leftOut(.noRoom), area: 5)])
        let r = Report.supports(try #require(sample.model.supports[sample.step]), sample.resolver)
        let overhangs = try #require(r["overhangs"]?.array)
        #expect(overhangs.count == 20 && r["overhangs_note"]
            == "20 of 26, the ones without support first; not listed: 5 of at most 4 mm², 10 mm² together")
        #expect(overhangs[0]["prints_without_fins"] == false)
        #expect(overhangs[1]["faces"]?.array?.count == 12 && overhangs[1]["face_count"] == 49)
    }

    @Test func theDesignShowsTheStepItsFinsAndItsWarnings() async throws {
        var sample = try await FinnedShelf()
        let warning = "The fins are for the shape before “Round”"
        sample.model.stepWarnings[sample.step] = [warning]
        let ws = sample.client.workspace
        let design = Report.design(ws, sample.model, detail: true)
        let step = try #require(design["steps"]?.array?.last)
        #expect(step["type"] == "supports" && step["summary"] == "fins every 8 under the overhangs")
        #expect(step["supports"]?["fins"] == 2 && step["supports"]?["overhangs"] == nil)
        #expect(step["warnings"] == [.string(warning)])
        #expect(design["steps"]?.array?.first?["warnings"] == nil)
        #expect(design["bodies"]?.array?.map { $0["snap_off_fins"] } == [nil, true])
        #expect(design["bodies"]?.array?.last?["solids"] == 2)

        let feature = try #require(ws.document.features.last)
        let full = try Report.feature(feature, sample.resolver)
        #expect(full["supports"]?["overhangs"]?.array?.count == 1 && full["warnings"] == [.string(warning)])
        #expect(full["feature"]?["kind"]?["toothWidth"] == "1")
    }

    @Test func aStepWithoutFinsSaysWhyUnlessItsOwnWarningDoes() async throws {
        var sample = try await FinnedShelf()
        let feature = try #require(sample.client.workspace.document.features.last)
        #expect(Report.withoutFins(feature, sample.model) == nil)
        sample.model.supports[sample.step] = SupportsReport(regions: [sample.region(.leftOut(.bridge))])
        #expect(Report.withoutFins(feature, sample.model)?.contains("print without them") == true)
        sample.model.stepWarnings[sample.step] = ["No overhangs found"]
        #expect(Report.withoutFins(feature, sample.model) == nil)
    }

    /// `check_print` tells overhangs that fins hold up from the ones that are still a problem.
    @Test func thePrintCheckKnowsWhatFinsCarry() async throws {
        var sample = try await FinnedShelf()
        let part = try #require(sample.model.body(sample.shelf))
        let r = sample.check()
        #expect(r["overhang_area_mm2"] == 1100 && r["open_overhang_area_mm2"] == 0)
        #expect(r["overhangs"]?.array?.map { $0["carried_by"] } == ["Fins"])
        #expect(r["bodies"] == ["Shelf", "Fins"] && r["watertight"] == true)
        // Without its fins, hidden or not asked for, the ceiling is open again.
        let bare = sample.check([part])
        #expect(bare["open_overhang_area_mm2"] == 1100 && bare["overhangs"]?.array?.first?["carried_by"] == nil)
        #expect(bare["needs_supports"] == true && bare["fins_left_out"] == ["Fins"] && bare["next"]?.string?.contains("show it") == true)
        let volume = try #require(r["volume_mm3"]?.number), bareVolume = try #require(bare["volume_mm3"]?.number)
        #expect(volume > bareVolume)

        // What the step left out because it prints anyway isn't counted.
        sample.report([sample.region(.leftOut(.bridge))])
        let bridge = sample.check()
        #expect(bridge["overhang_area_mm2"] == 0 && bridge["overhangs"] == nil)
        sample.report([sample.region(.leftOut(.noRoom))])
        let short = sample.check()
        #expect(short["open_overhang_area_mm2"] == 1100 && short["overhangs"]?.array?.first?["left_out"] == "leaves no room for a fin")
        #expect(short["next"]?.string?.contains("get_feature") == true)
        // The part has changed since: its faces are numbered anew and may have moved off the fins.
        sample.report([sample.region(.carried(fins: 2))])
        let i = try #require(sample.model.bodies.firstIndex { $0.ref == sample.shelf })
        sample.model.bodies[i].shape = try part.shape.copy()
        sample.model.bodies[i].lastFeature = UUID()
        let changed = sample.check()
        #expect(changed["open_overhang_area_mm2"] == 1100 && changed["overhang_angle"] == 45)
    }

    /// Of an overhang that fins hold for a part, `supports` and `check_print` call the same area open. The
    /// face is listed twice, with the part that hangs and the part that is carried.
    @Test func thePrintCheckAgreesOnWhatStillHangs() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [12, 60, 66], "at": [-30, 0, 0], "name": "Stand"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [36, 60, 6], "at": [-10, 0, 60], "operation": "join", "targets": "Stand", "name": "Tray"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [50, 3.5, 6], "at": [30, 0, 60], "operation": "join", "targets": "Stand", "name": "Arm"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [60, 1.2, 40], "at": [30, 0, 0], "operation": "join", "targets": "Stand", "name": "Rail"])
        let made = try await c.ok("supports", ["name": "Fins"]), check = try await c.ok("check_print")
        let hangs = try #require(made["supports"]?["unsupported_area_mm2"]?.number)
        #expect(hangs > 100 && check["open_overhang_area_mm2"]?.number == hangs)
        let faces = try #require(check["overhangs"]?.array)
        #expect(faces.count == 2 && faces.first?["area_mm2"]?.number == hangs && faces.last?["carried_by"] == "Fins")
        #expect(faces.last?["area_mm2"] == check["carried_overhang_area_mm2"])
        #expect(check["needs_supports"] == true && check["next"]?.string?.contains("bare_spots") == true)
    }

    @Test func thePrintCheckSaysWhenFinsNoLongerFit() async throws {
        let c = try await FinnedShelf().client
        try await c.ok("fillet", ["name": "Round", "body": "Shelf", "radius": 2, "edges": ["type": "line", "parallel_to": [0, 0, 1], "extreme": "-y"]])
        let stale = try await c.ok("check_print")
        #expect(stale["fins_no_longer_fit"] == [["fins": "Fins", "changed_by": "Round"]] && stale["needs_supports"] == true)
        #expect(stale["next"]?.string?.contains("delete “Fins” and add it again") == true)
        try await c.ok("delete_feature", ["feature": "Fins"])
        try await c.ok("supports", ["name": "Fins"])
        let fresh = try await c.ok("check_print")
        #expect(fresh["fins_no_longer_fit"] == nil && fresh["needs_supports"] == false && fresh["next"] == nil)
    }

    /// What leans out between 45° and 60° is no alarm, with or without a step that found nothing to do.
    /// Once fins stand from 60°, what leans out less isn't counted, and the answer says so.
    @Test func thePrintCheckTellsGentleOverhangsApart() async throws {
        let c = Client()
        // An underside 50° from upright.
        try await c.ok("create_sketch", ["name": "Profile", "plane": "xz", "shapes": [["type": "polyline", "closed": true,
                                         "vertices": [[0, 0], [10, 0], [10, 40], ["-20 * tan(50deg)", 40], ["-20 * tan(50deg)", 30], [0, 10]]]]])
        try await c.ok("extrude", ["name": "Wedge", "sketch": "Profile", "distance": 20])
        let before = try await c.ok("check_print")
        #expect(before["overhang_angle"] == 45 && before["gentle_overhang_area_mm2"]?.number ?? 0 > 500)
        #expect(before["needs_supports"] == false && before["open_overhang_area_mm2"] == 0 && before["next"] == nil)
        #expect(before["overhangs"]?.array?.map { $0["prints_without_fins"] } == [true])
        let r = try await c.ok("supports", ["name": "Fins"])
        #expect(r["supports"]?["fins"] == 0 && r["design"]?["warnings"]?.array?.count == 1)
        #expect(try await c.ok("check_print") == before)
        #expect(try await c.ok("check_print", ["overhang_angle": 60])["overhang_area_mm2"] == 0)
        // The bar's fins look at the wedge too, and leave its underside alone.
        try await c.ok("primitive", ["kind": "box", "dimensions": [10, 60, 5], "at": [5, 0, 40], "name": "Bar", "operation": "join", "targets": "Wedge"])
        let bar = try await c.ok("check_print")
        #expect(bar["needs_supports"] == true && bar["next"]?.string?.contains("`supports`") == true)
        let faces = try #require(bar["overhangs"]?.array)
        #expect(faces.first?["prints_without_fins"] == nil && faces.last?["prints_without_fins"] == true && faces.count > 1)
        try await c.ok("supports", ["name": "Under the bar"])
        let after = try await c.ok("check_print")
        #expect(after["overhang_angle"] == 60 && after["open_overhang_area_mm2"] == 0 && after["gentle_overhang_area_mm2"] == 0)
    }

    /// A tall, thin part: the check says that it is likely to fall over and how to keep it up, with a new
    /// step or in the one that is there, and once braces hold it, by which step. Never about a cube.
    @Test func thePrintCheckSaysWhatMayTipOver() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [20, 20, 20], "at": [60, 0, 0], "name": "Cube"])
        let cube = try await c.ok("check_print")
        #expect(cube["may_tip_over"] == false && cube["tipping"] == nil && cube["tipping_note"] == nil && cube["next"] == nil)

        try await c.ok("primitive", ["kind": "box", "dimensions": [60, 3, 80], "at": [0, 0, 0], "name": "Plate"])
        let bare = try await c.ok("check_print")
        #expect(bare["may_tip_over"] == true && bare["needs_supports"] == false)
        let part = try #require(bare["tipping"]?.array?.first)
        #expect(bare["tipping"]?.array?.count == 1 && part["bodies"] == ["Plate"] && part["risk"] == "likely" && part["braced_by"] == nil)
        #expect(part["hold"]?.number ?? 9 < 0.7 && part["bed_contact_mm2"] == 180)
        #expect(bare["next"]?.string?.contains("“Plate”") == true && bare["next"]?.string?.contains("`supports`") == true)

        // A step without braces, as in a design from before there were any.
        try await c.ok("supports", ["name": "Fins", "braces": "off"])
        let off = try await c.ok("check_print")
        #expect(off["may_tip_over"] == true && off["next"]?.string?.contains("`edit_feature` “Fins”") == true)
        try await c.ok("edit_feature", ["feature": "Fins", "changes": ["kind": ["braces": "on"]]])
        let held = try await c.ok("check_print")
        #expect(held["may_tip_over"] == false && held["next"] == nil && held["needs_supports"] == false)
        let braced = try #require(held["tipping"]?.array?.first)
        #expect(braced["braced_by"] == "Fins" && braced["risk"] == nil && braced["hold_with_braces"]?.number ?? 0 > 3)

        // Calculated, and no more than that.
        #expect(held["tipping_note"]?.string?.contains("not tested in a print") == true && held["tipping_note"]?.string?.contains("should hold") == true)

        // Hidden or not named they hold nothing.
        let alone = try await c.ok("check_print", ["bodies": ["Plate"]])
        #expect(alone["may_tip_over"] == true && alone["fins_left_out"] == ["Fins"] && alone["next"]?.string?.contains("show it") == true)
    }

    /// Fins under a wide arm hold a plate that would tip without them: no alarm and no braces, as long as they
    /// are printed along and fit.
    @Test func thePrintCheckKnowsWhatFinsHoldUpright() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [84, 4, 80], "at": [0, 2, 0], "name": "Plate"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [84, 31, 6], "at": [0, -14.5, 15], "name": "Arm", "operation": "join", "targets": "Plate"])
        #expect(try await c.ok("check_print")["may_tip_over"] == true)
        try await c.ok("supports", ["name": "Fins"])
        let held = try await c.ok("check_print")
        #expect(held["may_tip_over"] == false && held["next"] == nil)
        let part = try #require(held["tipping"]?.array?.first)
        #expect(part["held_by_fins"] == ["Fins"] && part["risk"] == nil && part["braced_by"] == nil)
        let bare = try await c.ok("check_print", ["bodies": ["Plate"]])
        #expect(bare["may_tip_over"] == true && bare["tipping"]?.array?.first?["risk"] == "likely" && bare["tipping"]?.array?.first?["held_by_fins"] == nil)
        #expect(bare["next"]?.string?.contains("“Fins” isn't checked along") == true && bare["next"]?.string?.contains("edit_feature") == false)
        // A later hole: they no longer fit.
        try await c.ok("primitive", ["kind": "box", "dimensions": [8, 20, 8], "at": [0, 0, 60], "name": "Hole", "operation": "cut", "targets": "Plate"])
        let changed = try await c.ok("check_print")
        #expect(changed["may_tip_over"] == true && changed["fins_no_longer_fit"]?.array?.count == 1)
    }

    /// Where braces can't stand, asking for them again is no advice.
    @Test func thePrintCheckSaysWhenBracesCantHelp() async throws {
        let c = Client()
        // Walls close by all round.
        try await c.ok("primitive", ["kind": "box", "dimensions": [60, 3, 80], "at": [0, 0, 0], "name": "Plate"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [78, 26, 60], "at": [0, 0, 0], "name": "Walls"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [66, 9, 62], "at": [0, 0, -1], "name": "Between", "operation": "cut", "targets": "Walls"])
        try await c.ok("supports", ["name": "Fins"])
        let check = try await c.ok("check_print")
        #expect(check["may_tip_over"] == true && check["tipping"]?.array?.first?["risk"] == "likely")
        #expect(check["next"]?.string?.contains("“Fins” can't brace “Plate”: it has something beside it") == true, "\(check["next"] ?? "")")
        // The app's own words, with the tool for it.
        #expect(check["next"]?.string?.contains("Move the parts further apart (`move_bodies`), or tell the user to turn on a brim in the slicer") == true)
        try await c.ok("move_bodies", ["bodies": "Plate", "translate": [0, 45, 0]])
        let moved = try await c.ok("check_print")
        #expect(moved["next"]?.string?.contains("delete “Fins” and add it again") == true, "\(moved["next"] ?? "")")
    }

    /// On a printer whose bed stays still nothing gets braces by itself, and the answers say why. Asked for they come.
    @Test func thePrintCheckIsCalmOnAStillBed() async throws {
        let c = Client()
        try await c.ok("new_design", ["name": "Still", "printer": "bambu-p1s"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [60, 3, 80], "at": [0, 0, 0], "name": "Plate"])
        let reason = "this printer's bed stays still, so braces are often not needed"
        let bare = try await c.ok("check_print")
        #expect(bare["may_tip_over"] == true && bare["tipping"]?.array?.first?["risk"] == "possible")
        #expect(bare["next"]?.string == "“Plate” may tip over, but \(reason). If the user wants them all the same: a `supports` step with braces: \"on\"")
        try await c.ok("supports", ["name": "Fins"])
        let without = try await c.ok("check_print")
        #expect(without["next"]?.string?.contains("“Plate” may tip over, but \(reason)") == true && without["next"]?.string?.contains("`edit_feature` “Fins”") == true)
        try await c.ok("edit_feature", ["feature": "Fins", "changes": ["kind": ["braces": "on"]]])
        let held = try await c.ok("check_print")
        #expect(held["may_tip_over"] == false && held["next"] == nil && held["tipping"]?.array?.first?["braced_by"] == "Fins")
    }

    /// Typed too low: the answer has the change to make, and it works.
    @Test func thePrintCheckSaysWhenBracesAreTooLow() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [4, 4, 175], "at": [0, 0, 0], "name": "Post"])
        try await c.ok("supports", ["name": "Fins", "braces": "on", "brace_height": 10])
        let low = try await c.ok("check_print")
        #expect(low["next"]?.string?.contains("too low to hold “Post”") == true, "\(low["next"] ?? "")")
        try await c.ok("edit_feature", ["feature": "Fins", "changes": ["kind": ["braceHeight": .null]]])
        let height = try await c.ok("get_feature", ["feature": "Fins"])["supports"]?["bracing"]?.array?.first?["reach_mm"]?.number ?? 0
        #expect(height > 50, "\(height)")
    }

    /// An overhang and a part that tips: one step looks after both, and the answer says so.
    @Test func thePrintCheckOffersOneStepForBoth() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [84, 4, 80], "at": [0, 2, 0], "name": "Plate"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [84, 31, 6], "at": [0, -14.5, 15], "name": "Arm", "operation": "join", "targets": "Plate"])
        let check = try await c.ok("check_print")
        #expect(check["next"]?.string?.hasSuffix("stand fins there with `supports`, which braces the part that is likely to tip over too") == true, "\(check["next"] ?? "")")
    }

    @Test func whatLeansOutOnTheFinsIsMeantTo() async throws {
        var sample = try await FinnedShelf()
        // Fins standing on a part, a layer above it: their undersides hang free.
        let raised = try Shape.box(corner: Vec3(-15, -15, 5), size: Vec3(0.8, 21, 19.8))
        let i = try #require(sample.model.bodies.firstIndex { $0.isSupport })
        sample.model.bodies[i].shape = raised
        sample.model.meshes[sample.model.bodies[i].ref] = try raised.tessellate(linearDeflection: 0.1, angularDeflection: 0.3)
        let r = sample.check()
        #expect(r["overhang_area_mm2"] == 1100 && r["open_overhang_area_mm2"] == 0 && r["overhangs"]?.array?.count == 1)
    }

    @Test func finsAreDrawnInTheirOwnColour() async throws {
        let sample = try await FinnedShelf()
        var doc = sample.client.workspace.document
        let fins = try #require(sample.model.bodies.last), part = try #require(sample.model.bodies.first)
        let green = try #require(ViewportColor(hexString: EvaluatedBody.supportColor))
        #expect(DesignRendering.scene(document: doc, model: sample.model).bodies.map(\.color) == [nil, green])
        doc.bodyColors[fins.ref] = "#FF0000"
        #expect(fins.displayColor(in: doc) == "#FF0000" && part.displayColor(in: doc) == nil)
        // Other fins are another shape, so the viewport doesn't keep the old ones.
        var other = fins
        other.shape = try .box(corner: .zero, size: Vec3(0.8, 21, 24.8))
        #expect(other.displayVersion != fins.displayVersion)
    }
}
