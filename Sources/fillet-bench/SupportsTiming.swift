import FilletCore
import Foundation

/// Times what someone waits for while editing a Supports step: the finished model, display meshes
/// included, after the step is added and after one of its values changes. The part itself is
/// evaluated already, as it is in the app.
@MainActor func timeSupports(_ document: Document, runs: Int) async {
    var plain = document
    let step = plain.features.last { if case .supports = $0.kind { true } else { false } }
        ?? Feature(name: "Supports", .supports(Supports()))
    plain.features.removeAll { $0.id == step.id }
    guard case .supports(let given) = step.kind else { return }
    func with(_ value: SupportsValue?, _ expr: Expr) -> Document {
        var s = given, d = plain, f = step
        if let value { s[value] = expr }
        f.kind = .supports(s)
        d.features.append(f)
        return d
    }

    /// Per change: the whole evaluate, and the stages in it.
    var times: [String: [(whole: Double, stages: [(name: String, seconds: Double)])]] = [:]
    for _ in 0..<runs {
        let evaluator = ModelEvaluator(recordsTimings: true)
        _ = await evaluator.evaluate(plain)
        let changes: [(String, Document)] = [("cold", with(nil, 0))]
            + [7, 9, 7.5].map { ("spacing", with(.spacing, Expr($0))) } + [1.2, 0.9, 1.1].map { ("tooth", with(.toothWidth, Expr($0))) }
        for (name, changed) in changes {
            let start = ContinuousClock.now
            let model = await evaluator.evaluate(changed)
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            let stages = await evaluator.lastSupportStages + [("display", evaluator.lastMeshSeconds)]
            times[name, default: []].append((seconds, stages))
            // What the app asks for after every change, on its main thread.
            let checkStart = ContinuousClock.now
            _ = model.printAnalysis(of: model.bodies, preset: .bambuA1Mini)
            times[name == "cold" ? "first print check" : "print check", default: []].append(((ContinuousClock.now - checkStart) / .seconds(1), []))
        }
    }
    print("| Change | Best ms | Median ms | Stages of the best |\n| --- | ---: | ---: | --- |")
    for name in ["cold", "spacing", "tooth", "first print check", "print check"] {
        guard let all = times[name], let best = all.min(by: { $0.whole < $1.whole }) else { continue }
        print("| \(name) | \(ms(best.whole)) | \(ms(median(all.map(\.whole)))) | "
            + best.stages.map { "\($0.name) \(ms($0.seconds))" }.joined(separator: ", ") + " |")
    }
}
