import FilletKernel
import Foundation
import simd

/// Turns a ``SupportPlan`` into solids: one per fin, with its foot fused on.
enum SupportBuilder {
    /// All fins as one compound; nil without fins. Built concurrently: every fin has its own shapes.
    static func build(_ plan: SupportPlan) throws -> Shape? {
        guard !plan.fins.isEmpty else { return nil }
        var results = [Result<Shape, Error>?](repeating: nil, count: plan.fins.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let out = Slots(buffer)
            DispatchQueue.concurrentPerform(iterations: plan.fins.count) { i in
                out.buffer[i] = Result { try solid(plan.fins[i], outline: plan.fins[i].outline) }
            }
        }
        return try Shape.compound(results.map { try $0!.get() })
    }

    /// Lets `concurrentPerform` write each fin to a place of its own.
    private struct Slots: @unchecked Sendable {
        let buffer: UnsafeMutableBufferPointer<Result<Shape, Error>?>
        init(_ buffer: UnsafeMutableBufferPointer<Result<Shape, Error>?>) { self.buffer = buffer }
    }

    static func solid(_ fin: SupportPlan.Fin, outline: [SIMD2<Double>]) throws -> Shape {
        let across = fin.line.across, bottom = fin.bottom
        func place(_ s: Double, _ t: Double, _ z: Double) -> Vec3 {
            let p = fin.line.point(s) + across * t
            return Vec3(p.x, p.y, z)
        }
        let plate = try Shape.prism(outline.map { place($0.x, -fin.thickness / 2, $0.y) },
                                    sweep: Vec3(across.x * fin.thickness, across.y * fin.thickness, 0))
        guard !fin.feet.isEmpty else { return plate }
        let feet = try fin.feet.map { foot in
            try Shape.prism([place(foot.from, -foot.halfWidth, bottom), place(foot.to, -foot.halfWidth, bottom),
                             place(foot.to, foot.halfWidth, bottom), place(foot.from, foot.halfWidth, bottom)],
                            sweep: Vec3(0, 0, foot.height))
        }
        return try plate.boolean(.fuse, feet)
    }
}
