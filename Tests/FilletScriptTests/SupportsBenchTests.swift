import FilletAgent
import FilletCore
import Foundation
import Testing

@testable import FilletScript

/// The parts of scripts/supports-bench.py, judged without a slicer.
@Suite("Supports bench parts")
@MainActor
struct SupportsBenchTests {
    nonisolated static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Benchmarks/supports")
    /// All but the frog, which starts from a design of its own and takes a while.
    nonisolated static let parts: [String] = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasSuffix(".js") && $0 != "frog.js" }.sorted()

    @Test func areThere() { #expect(Self.parts.count >= 16) }

    /// Whatever stands by itself pushes back at its top with 0.15 N/mm at least, or the nozzle moves it.
    @Test(arguments: parts) func nothingSways(part: String) async throws {
        // The script makes the part, the fins come after it: a script that waits long for a tool can
        // lock up with JavaScriptCore's own timers on the main thread.
        let b = try await Bench()
        try await b.session.run(String(contentsOf: Self.folder.appendingPathComponent(part), encoding: .utf8))
        var design = b.workspace.document
        let step = Feature(name: "Supports", .supports(Supports()))
        design.features.append(step)
        let model = await ModelEvaluator(displayMeshes: false).evaluate(design)
        let report = try #require(model.supports[step.id])
        #expect(report.unsupported.allSatisfy { $0.area < 4 }, "\(report.unsupported)")
        guard report.fins > 0 else { return }
        #expect(try #require(report.stiffness) >= 0.15)
        // Nor does a knock of 0.3 N at its top lift it off what it stands on.
        #expect(try #require(report.hold) >= 1)
        let fins = try #require(model.body(BodyRef(step.id)))
        #expect(fins.shape.isValid && fins.shape.solidCount == report.pieces.count && report.pieces.count <= report.fins)
        #expect(MeshCheck.check(try fins.printMesh()).passes)
    }
}
