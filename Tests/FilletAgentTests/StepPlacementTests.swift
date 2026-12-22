import FilletCore
import FilletKernel
import Foundation
import Testing

@testable import FilletAgent

@Suite("Names, replacing and what a step did")
@MainActor
struct StepPlacementTests {
    /// A 40 × 40 × 10 block with a 6 mm square pin from a sketch, its upright edges rounded after that.
    private func pinned() async throws -> Client {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [40, 40, 10], "name": "Head"])
        try await c.ok("create_sketch", ["name": "Pin", "shapes": [square(at: -10)]])
        try await c.ok("extrude", ["name": "Pin out", "sketch": "Pin", "distance": 14, "operation": "join", "targets": "Head"])
        try await c.ok("fillet", ["name": "Soft", "body": "Head", "radius": 2, "edges": ["type": "line", "parallel_to": [0, 0, 1], "extreme": "+x"]])
        return c
    }

    private func square(at x: Double) -> JSONValue {
        ["type": "rectangle", "anchor": "center", "position": [.number(x), 0], "width": 6, "height": 6]
    }

    private func pinCenter(_ c: Client) async throws -> Double? {
        try await c.ok("list_faces", ["body": "Head", "filter": ["extreme": "+z", "type": "plane"]])["faces"]?.array?.first?["center"]?.array?[0].number
    }

    @Test func aTakenNameIsRefusedAndSaysWhoUsesIt() async throws {
        let c = try await pinned()
        let before = c.workspace.document
        let r = try await c.call("create_sketch", ["name": "pin", "shapes": [square(at: 10)]])
        #expect(r.isError && r.text.contains("“Pin” already exists (a sketch step, used by “Pin out”"))
        #expect(c.workspace.document == before)
        let renamed = try await c.call("edit_feature", ["feature": "Soft", "changes": ["name": "Pin"]])
        #expect(renamed.isError && c.workspace.document == before)
        // Steps without a name still get one of their own.
        try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 5], "at": [60, 0, 0]])
        try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 5], "at": [80, 0, 0]])
        #expect(c.workspace.document.features.suffix(2).map(\.name) == ["Box 1", "Box 2"])
    }

    @Test func replacingASketchTakesItsExtrudeAlong() async throws {
        let c = try await pinned()
        let ids = c.workspace.document.features.map(\.id)
        // Nowhere near the old outline: a region remembered by its inside point would be gone.
        let r = try await c.ok("create_sketch", ["name": "Pin", "replace": true, "shapes": [square(at: 12)]])
        #expect(r["step"]?["replaced"] == true)
        #expect(try await pinCenter(c) == 12)
        #expect(c.workspace.document.features.map(\.id) == ids)
        #expect(c.workspace.nextUndo()?.action == "Edit Pin")
        try await c.ok("undo")
        #expect(try await pinCenter(c) == -10)
    }

    @Test func aReplacedStepWorksOnTheBodiesBeforeIt() async throws {
        let c = try await pinned()
        let r = try await c.ok("extrude", ["name": "Pin out", "replace": true, "sketch": "Pin", "distance": 20, "operation": "join", "targets": "Head"])
        #expect(r["changed_bodies"] == nil)  // the fillet after it changed the body last
        #expect(try await c.ok("measure")["bodies"]?.array?.first?["bounds"]?["size"]?.array?[2] == 20)
        #expect(c.workspace.document.features.map(\.name) == ["Head", "Pin", "Pin out", "Soft"])

        let kind = try await c.call("extrude", ["name": "Pin", "replace": true, "sketch": "Pin", "distance": 5])
        #expect(kind.isError && kind.text.contains("is a sketch step"))
        // A new name with `replace` is simply a new step.
        try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 5], "at": [60, 0, 0], "name": "Fresh", "replace": true])
        #expect(c.workspace.document.features.last?.name == "Fresh")
    }

    @Test func reportsWhatAStepAddedOrTook() async throws {
        let c = try await pinned()
        let cut = try await c.ok("primitive", ["kind": "box", "dimensions": [10, 10, 4], "at": [0, 15, 8], "operation": "cut", "targets": "Head", "name": "Notch"])
        #expect(cut["step"]?["operation"] == "cut")
        #expect(cut["changed_bodies"]?.array?.first?["volume_change_mm3"] == -200)
        #expect(cut["design"]?["warnings"] == nil)
        let body = try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 5], "at": [60, 0, 0], "name": "Own body"])
        #expect(body["step"]?["operation"] == "new_body")
        #expect(body["changed_bodies"]?.array?.first?["volume_change_mm3"] == nil)
    }

    @Test(arguments: [("cut", 90.0), ("join", 0.0)]) func warnsWhenAStepChangesNothing(_ operation: String, _ x: Double) async throws {
        let c = try await pinned()
        let r = try await c.ok("primitive", ["kind": "box", "dimensions": [5, 5, 5], "at": [.number(x), 0, 2], "operation": .string(operation),
                                             "targets": "Head", "name": "Idle"])
        #expect(r["design"]?["warnings"]?.array?.first?.string?.contains("“Idle” changed nothing: “Head”") == true)
        #expect(c.workspace.document.features.last?.name == "Idle")
        // A move that leaves volume and area alone is no such case.
        let move = try await c.ok("move_bodies", ["bodies": "Head", "translate": [5, 0, 0], "name": "Shift"])
        #expect(move["design"]?["warnings"] == nil)
    }

    @Test func existingStepsGoByNameToo() async throws {
        let c = try await pinned()
        #expect(try await c.ok("get_feature", ["name": "Soft"])["feature"]?["name"] == "Soft")
        #expect(try await c.ok("delete_feature", ["name": "Soft"])["deleted"] == ["Soft"])
        #expect(try await c.call("delete_feature", [:]).isError)
    }

    @Test func thePrintCheckSaysWhereTheOverhangIs() async throws {
        let c = Client()
        try await c.ok("primitive", ["kind": "box", "dimensions": [10, 10, 30], "name": "Post"])
        try await c.ok("primitive", ["kind": "box", "dimensions": [40, 10, 5], "at": [0, 0, 25], "operation": "join", "targets": "Post", "name": "Bar"])
        let r = try await c.ok("check_print")
        let overhangs = try #require(r["overhangs"]?.array)
        #expect(r["overhang_area_mm2"] == 300)
        #expect(overhangs.compactMap { $0["area_mm2"]?.number }.reduce(0, +) == 300)
        for o in overhangs {
            #expect(o["body"] == "Post" && o["angle"] == 90 && o["center"]?.array?[2] == 25)
            // The index is the one list_faces uses.
            let face = try #require(o["face"]?.int)
            let faces = try await c.ok("list_faces", ["body": "Post"])["faces"]?.array
            #expect(faces?[face]["normal"]?.array?[2] == -1)
        }
        #expect(r["pla_grams_note"]?.string?.contains("solid") == true)
    }
}
