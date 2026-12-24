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

    /// The ones that are there for their braces, and how many bodies stand on the bed.
    nonisolated static let falling = [("gate.js", 1), ("letters.js", 4), ("panel.js", 1)]

    @Test func areThere() {
        #expect(Self.parts.count >= 23)
        #expect(Self.falling.allSatisfy { Self.parts.contains($0.0) })
    }

    /// The part a script makes, with a new Supports step after it: the fins need none of the meshes a tool would
    /// make for the view, the print check does.
    private func supported(_ part: String, withMeshes: Bool = false) async throws -> (step: UUID, model: EvaluatedModel, report: SupportsReport) {
        let b = try await Bench()
        try await b.session.run(String(contentsOf: Self.folder.appendingPathComponent(part), encoding: .utf8))
        var design = b.workspace.document
        let step = Feature(name: "Supports", .supports(Supports()))
        design.features.append(step)
        let model = await ModelEvaluator(displayMeshes: withMeshes).evaluate(design)
        return (step.id, model, try #require(model.supports[step.id]))
    }

    /// Each of them would fall over by itself. With braces all of it holds three times over, and nothing needs fins.
    @Test(arguments: falling) func braceWhatFalls(part: String, bodies: Int) async throws {
        let (step, model, report) = try await supported(part, withMeshes: true)
        #expect(report.fins == 0 && report.openArea == 0, "a part for braces alone")
        #expect(Set(report.bracing.flatMap(\.bodies)).count == bodies)
        for bracing in report.bracing {
            #expect(bracing.alone.risk == .likely, "\(bracing.alone)")
            let braces = try #require(bracing.braces, "\(bracing.outcome)")
            #expect(braces.hold >= 3 && !braces.isOneSided && braces.height >= 0.5 * bracing.height, "\(braces)")
        }
        #expect(model.stepWarnings[step, default: []].isEmpty)
        let verdict = model.tipVerdict(of: model.bodies)
        #expect(verdict.open.isEmpty && !verdict.held.isEmpty)
    }

    /// Whatever stands by itself pushes back at its top with 0.15 N/mm at least, or the nozzle moves it.
    @Test(arguments: parts) func nothingSways(part: String) async throws {
        let (step, model, report) = try await supported(part)
        #expect(report.openArea < 10, "\(report.openArea) mm² hangs free: \(report.bareSpots)")
        if report.fins > 0 {
            #expect(try #require(report.stiffness) >= 0.15)
            // Nor does a knock of 0.3 N at its top lift it off what it stands on.
            #expect(try #require(report.hold) >= 1)
        }
        guard !report.pieces.isEmpty else { return }
        let fins = try #require(model.body(BodyRef(step)))
        #expect(fins.shape.isValid && fins.shape.solidCount == report.pieces.count && report.pieces.count { !$0.isBrace } <= report.fins)
        #expect(MeshCheck.check(try fins.printMesh()).passes)
        // They touch the part and nowhere run into it, however round it is.
        var shared = 0.0
        for body in model.bodies where !body.isSupport {
            // The kernel throws when there is nothing in common; any other failure must not pass for that.
            do { shared += try body.shape.common(with: fins.shape).volume } catch { #expect("\(error)".contains("do not overlap")) }
        }
        // The teeth of braces do go into its sides, a fifth of a millimetre at most.
        let contacts = report.teeth + report.footTeeth, sideTeeth = report.bracing.compactMap(\.braces).reduce(0) { $0 + $1.teeth }
        #expect(shared <= 0.01 * Double(contacts) + 0.1 * Double(sideTeeth), "\(shared) mm³ of the fins is inside the part, over \(contacts) and \(sideTeeth) contacts")
    }
}
