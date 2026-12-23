import FilletKernel
import Foundation
import simd

/// Turns a ``SupportPlan`` into solids: one per piece that comes off.
enum SupportBuilder {
    /// All fins as one compound of a solid per piece; nil without fins. Built concurrently: every
    /// piece has its own shapes.
    static func build(_ plan: SupportPlan) throws -> Shape? {
        guard !plan.pieces.isEmpty else { return nil }
        var results = [Result<Shape, Error>?](repeating: nil, count: plan.pieces.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let out = Slots(buffer)
            DispatchQueue.concurrentPerform(iterations: plan.pieces.count) { i in
                out.buffer[i] = Result { try solid(plan.pieces[i], of: plan) }
            }
        }
        return try Shape.compound(results.map { try $0!.get() })
    }

    /// Lets `concurrentPerform` write each fin to a place of its own.
    private struct Slots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<Result<Shape, Error>?>
        init(_ buffer: UnsafeMutableBufferPointer<Result<Shape, Error>?>) { self.buffer = buffer }
    }

    private static func solid(_ piece: SupportPlan.Piece, of plan: SupportPlan) throws -> Shape {
        let ties = try piece.ties.map { try plate($0.line, $0.outline, thickness: plan.fins[piece.fins[0]].thickness) }
        let parts = try piece.fins.flatMap { try walls(plan.fins[$0], withTeeth: true) } + ties
        return parts.count == 1 ? parts[0] : try parts[0].boolean(.fuse, Array(parts.dropFirst()))
    }

    /// One fin with its ribs and feet, as drawn or without anything that touches the part.
    static func solid(_ fin: SupportPlan.Fin, withTeeth: Bool = true) throws -> Shape {
        let parts = try walls(fin, withTeeth: withTeeth)
        return parts.count == 1 ? parts[0] : try parts[0].boolean(.fuse, Array(parts.dropFirst()))
    }

    private static func walls(_ fin: SupportPlan.Fin, withTeeth: Bool) throws -> [Shape] {
        let main = try plate(fin.line, withTeeth ? fin.outline : fin.body, thickness: fin.thickness)
        let ribs = try fin.ribs.map { try plate($0.line, withTeeth ? $0.outline : $0.body, thickness: fin.thickness) }
        let feet = try fin.feet.filter { withTeeth || !$0.isToe }.map { foot in
            let side = fin.line.across * foot.halfWidth, a = fin.line.point(foot.from), b = fin.line.point(foot.to)
            return try Shape.prism([a - side, b - side, b + side, a + side].map { Vec3($0.x, $0.y, foot.bottom) }, sweep: Vec3(0, 0, foot.height))
        }
        return [main] + ribs + feet
    }

    /// An upright wall along a line, `outline` seen from its side.
    private static func plate(_ line: FinLine, _ outline: [SIMD2<Double>], thickness: Double) throws -> Shape {
        let half = line.across * (thickness / 2)
        return try Shape.prism(outline.map { p in
            let q = line.point(p.x) - half
            return Vec3(q.x, q.y, p.y)
        }, sweep: Vec3(half.x * 2, half.y * 2, 0))
    }
}
