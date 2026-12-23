import CFilletKernel
import Foundation
import Synchronization
import simd

// MARK: - Bridging helpers

extension Vec3 {
    init(_ v: FKVec3) { self.init(v.x, v.y, v.z) }
    var fk: FKVec3 { FKVec3(x: x, y: y, z: z) }
}

/// A loft cross-section: an ellipse in `frame`, `width` along its x axis and `height` along y
/// (equal = circle; both 0 = a point, allowed for the first or last section).
public struct LoftSection: Hashable, Sendable {
    public var frame: Plane
    public var width: Double
    public var height: Double

    public init(frame: Plane, width: Double, height: Double) {
        self.frame = frame; self.width = width; self.height = height
    }
}

extension Plane {
    init(_ p: FKPlane) { self.init(origin: Vec3(p.origin), normal: Vec3(p.normal), xDir: Vec3(p.xDir)) }
    var fk: FKPlane { FKPlane(origin: origin.fk, normal: normal.fk, xDir: xDir.fk) }
}

extension KernelError {
    /// The error recorded by the last failing kernel call on this thread.
    static func last(_ fallback: String) -> KernelError {
        let message = fk_last_error().map { String(cString: $0) } ?? ""
        return KernelError(message.isEmpty ? fallback : message)
    }
}

/// Boolean operation kind.
public enum BooleanOperation: Sendable, Hashable {
    case fuse, cut, common

    var fk: FKBoolOp {
        switch self {
        case .fuse: FK_BOOL_FUSE
        case .cut: FK_BOOL_CUT
        case .common: FK_BOOL_COMMON
        }
    }
}

extension FaceInfo {
    init(_ info: FKFaceInfo) {
        self.init(
            surface: SurfaceType(rawValue: Int32(info.surface.rawValue)) ?? .other, centroid: Vec3(info.centroid),
            normal: Vec3(info.normal), area: info.area, boundsMin: Vec3(info.boundsMin),
            boundsMax: Vec3(info.boundsMax))
    }
}

// MARK: - Shape

/// An immutable B-rep shape (solid, compound of solids, face, edge, ...) owned by the kernel.
///
/// Every operation returns a new shape. Face and edge indices are 0-based and
/// only valid for this exact shape (see `faceInfo(_:)` / `edgeInfo(_:)`).
/// A single `Shape` must not be used from several threads at the same time;
/// distinct shapes may be used concurrently. The exception is the cached queries (`faceInfos`,
/// `edgeInfos`, `seamEdges`, the per-index lookups, `bounds`, `volume`, `surfaceArea` and
/// `isValid`), which are safe from any thread.
public final class Shape: @unchecked Sendable {
    let handle: OpaquePointer

    /// Topology query results, computed once on first use: the shape never changes, so they
    /// never go stale. Each has its own lock so a slow face query doesn't hold up edge lookups.
    private let faceCache = Mutex<Indexed<FaceInfo>?>(nil)
    private let edgeCache = Mutex<Indexed<EdgeInfo>?>(nil)
    private let seamCache = Mutex<[Bool]?>(nil)
    private let boundsCache = Mutex<(min: Vec3, max: Vec3)??>(nil)
    private let volumeCache = Mutex<Double?>(nil)
    private let areaCache = Mutex<Double?>(nil)
    private let validCache = Mutex<Bool?>(nil)

    init(owning handle: OpaquePointer) { self.handle = handle }
    deinit { fk_shape_free(handle) }

    /// Wraps a newly returned kernel shape or throws the kernel's error.
    static func make(_ ptr: OpaquePointer?, _ operation: String) throws -> Shape {
        guard let ptr else { throw KernelError.last("\(operation) failed") }
        return Shape(owning: ptr)
    }

    // MARK: Primitives

    /// Axis-aligned box from `corner` spanning `size` (negative components extend the other way).
    public static func box(corner: Vec3, size: Vec3) throws -> Shape {
        try make(fk_box(corner.fk, size.fk), "Box")
    }

    /// Cylinder standing on `base` (axis = base.normal).
    public static func cylinder(base: Plane, radius: Double, height: Double) throws -> Shape {
        try make(fk_cylinder(base.fk, radius, height), "Cylinder")
    }

    public static func sphere(center: Vec3, radius: Double) throws -> Shape {
        try make(fk_sphere(center.fk, radius), "Sphere")
    }

    /// Cone/frustum standing on `base`; either radius may be 0.
    public static func cone(base: Plane, radius1: Double, radius2: Double, height: Double) throws -> Shape {
        try make(fk_cone(base.fk, radius1, radius2, height), "Cone")
    }

    /// Torus centred on `base.origin`, axis = base.normal.
    public static func torus(base: Plane, majorRadius: Double, minorRadius: Double) throws -> Shape {
        try make(fk_torus(base.fk, majorRadius, minorRadius), "Torus")
    }

    /// Compound of several shapes (not fused).
    public static func compound(_ shapes: [Shape]) throws -> Shape {
        let handles: [OpaquePointer?] = shapes.map { $0.handle }
        let result = handles.withUnsafeBufferPointer { fk_compound($0.baseAddress, Int32($0.count)) }
        return try withExtendedLifetime(shapes) { try make(result, "Combine") }
    }

    public func copy() throws -> Shape { try Shape.make(fk_shape_copy(handle), "Copy") }

    // MARK: Features

    /// One solid from prisms that run into each other. Quick, since the result isn't checked. Quicker
    /// still when they are only `touching`: no two overlap, they share parts of faces. `tidy` makes one
    /// face of coplanar ones that meet.
    public static func joiningPrisms(_ shapes: [Shape], touching: Bool = false, tidy: Bool = false) throws -> Shape {
        let handles: [OpaquePointer?] = shapes.map { $0.handle }
        return try withExtendedLifetime(shapes) {
            try make(handles.withUnsafeBufferPointer { fk_join_prisms($0.baseAddress, Int32($0.count), touching, tidy) }, "Join")
        }
    }

    /// This shape turned and moved by a rigid `transform`, sharing its geometry: nearly free.
    public func placed(_ transform: Transform) throws -> Shape {
        try Shape.make(transform.m.withUnsafeBufferPointer { fk_place(handle, $0.baseAddress) }, "Move")
    }

    /// Solid swept from the flat outline through `points` (in order, not closed), square to it. Quick,
    /// since nothing is checked: the outline must not cross itself.
    public static func prism(_ points: [Vec3], sweep: Vec3) throws -> Shape {
        let corners = points.map(\.fk)
        return try make(corners.withUnsafeBufferPointer { fk_prism($0.baseAddress, Int32($0.count), sweep.fk) }, "Extrude")
    }

    /// Prism of this profile (face or faces) along `dir` from `-back` to `+distance`.
    /// `taper` (radians) > 0 narrows the solid as it grows.
    public func extruded(along dir: Vec3, distance: Double, back: Double = 0, taper: Double = 0) throws -> Shape {
        try Shape.make(fk_extrude(handle, dir.fk, distance, back, taper), "Extrude")
    }

    /// Revolves this profile around the axis by `angle` radians (2π = full revolution).
    public func revolved(axisOrigin: Vec3, axisDir: Vec3, angle: Double = 2 * .pi) throws -> Shape {
        try Shape.make(fk_revolve(handle, axisOrigin.fk, axisDir.fk, angle), "Revolve")
    }

    /// Solid skinned through the sections in order (smooth, or straight between them when `ruled`).
    public static func loft(_ sections: [LoftSection], ruled: Bool = false) throws -> Shape {
        let fk = sections.map { FKLoftSection(frame: $0.frame.fk, width: $0.width, height: $0.height) }
        return try Shape.make(fk.withUnsafeBufferPointer { fk_loft($0.baseAddress, Int32($0.count), ruled) }, "Loft")
    }

    public func boolean(_ op: BooleanOperation, _ other: Shape) throws -> Shape {
        try withExtendedLifetime(other) { try Shape.make(fk_boolean(handle, other.handle, op.fk), "Boolean") }
    }

    /// `self op tools` as one kernel operation: intersections and clean-up run once instead of
    /// once per tool. Fuse joins everything, cut removes every tool, common keeps what is inside
    /// every tool.
    public func boolean(_ op: BooleanOperation, _ tools: [Shape]) throws -> Shape {
        if tools.count == 1 { return try boolean(op, tools[0]) }
        let handles: [OpaquePointer?] = tools.map { $0.handle }
        let result = handles.withUnsafeBufferPointer { fk_boolean_tools(handle, $0.baseAddress, Int32($0.count), op.fk) }
        return try withExtendedLifetime(tools) { try Shape.make(result, "Boolean") }
    }

    public func fused(with other: Shape) throws -> Shape { try boolean(.fuse, other) }
    public func cut(by other: Shape) throws -> Shape { try boolean(.cut, other) }
    public func common(with other: Shape) throws -> Shape { try boolean(.common, other) }

    /// Constant-radius fillet on the given edge indices.
    public func filleted(edges: [Int], radius: Double) throws -> Shape {
        let idx = edges.map { Int32(clamping: $0) }
        return try Shape.make(idx.withUnsafeBufferPointer { fk_fillet(handle, $0.baseAddress, Int32($0.count), radius) },
                              "Fillet")
    }

    /// Equal-distance chamfer on the given edge indices.
    public func chamfered(edges: [Int], distance: Double) throws -> Shape {
        let idx = edges.map { Int32(clamping: $0) }
        return try Shape.make(
            idx.withUnsafeBufferPointer { fk_chamfer(handle, $0.baseAddress, Int32($0.count), distance) }, "Chamfer")
    }

    /// Hollows the solid, removing the given faces (empty = closed hollow).
    /// Positive thickness grows the wall inward.
    public func shelled(removing faces: [Int], thickness: Double) throws -> Shape {
        let idx = faces.map { Int32(clamping: $0) }
        return try Shape.make(
            idx.withUnsafeBufferPointer { fk_shell(handle, $0.baseAddress, Int32($0.count), thickness) }, "Shell")
    }

    /// Moves the given faces along their outward normals (Press Pull): positive distance adds
    /// material, negative removes it.
    public func offsettingFaces(_ faces: [Int], by distance: Double) throws -> Shape {
        let idx = faces.map { Int32(clamping: $0) }
        return try Shape.make(
            idx.withUnsafeBufferPointer { fk_offset_faces(handle, $0.baseAddress, Int32($0.count), distance) },
            "Press Pull")
    }

    public func transformed(_ transform: Transform) throws -> Shape {
        try Shape.make(transform.m.withUnsafeBufferPointer { fk_transform(handle, $0.baseAddress) }, "Move")
    }

    public func translated(by offset: Vec3) throws -> Shape { try transformed(.translation(offset)) }

    /// Mirrored copy (the original is not included).
    public func mirrored(across plane: Plane) throws -> Shape {
        try Shape.make(fk_mirror(handle, plane.fk), "Mirror")
    }

    // MARK: Topology

    public var faceCount: Int { Int(fk_face_count(handle)) }
    public var edgeCount: Int { Int(fk_edge_count(handle)) }
    /// Vertices are indexed like faces and edges, and only valid for this exact shape.
    public var vertexCount: Int { Int(fk_vertex_count(handle)) }
    public var solidCount: Int { Int(fk_solid_count(handle)) }

    /// Geometric signature of face `index`. Returns a zero `.other` placeholder for an invalid index;
    /// use `faceInfoIfValid(_:)` to distinguish.
    public func faceInfo(_ index: Int) -> FaceInfo {
        faceInfoIfValid(index) ?? Self.facePlaceholder
    }

    /// Answered from `faceInfos` once that has been computed, else by asking the kernel for this one face.
    public func faceInfoIfValid(_ index: Int) -> FaceInfo? {
        // Under the lock, so one shape's face queries never run on two threads at once.
        faceCache.withLock { cache in
            if let cache { return cache[index] }
            return kernelFaceInfo(index)
        }
    }

    /// Geometric signature of edge `index`. Returns a zero `.other` placeholder for an invalid index;
    /// use `edgeInfoIfValid(_:)` to distinguish.
    public func edgeInfo(_ index: Int) -> EdgeInfo {
        edgeInfoIfValid(index) ?? Self.edgePlaceholder
    }

    /// Answered from `edgeInfos` once that has been computed, else by asking the kernel for this one edge.
    public func edgeInfoIfValid(_ index: Int) -> EdgeInfo? {
        // Under the lock, so one shape's edge queries never run on two threads at once.
        edgeCache.withLock { cache in
            if let cache { return cache[index] }
            return kernelEdgeInfo(index)
        }
    }

    /// All face signatures, indexed like `faceInfo(_:)`. Computed once per shape.
    public var faceInfos: [FaceInfo] {
        faceCache.withLock { cache in
            if let cache { return cache.all }
            let fresh = kernelFaceInfos()
            cache = fresh
            return fresh.all
        }
    }

    /// All edge signatures, indexed like `edgeInfo(_:)`. Computed once per shape.
    public var edgeInfos: [EdgeInfo] {
        edgeCache.withLock { cache in
            if let cache { return cache.all }
            let fresh = Indexed(count: edgeCount, placeholder: Self.edgePlaceholder, kernelEdgeInfo)
            cache = fresh
            return fresh.all
        }
    }

    /// Whether the edge is a seam or degenerate (fillets and chamfers can't use it).
    public func isSeamEdge(_ index: Int) -> Bool {
        let seams = seamEdges
        return seams.indices.contains(index) && seams[index]
    }

    /// `isSeamEdge` for every edge, indexed like `edgeInfo(_:)`. Computed once per shape.
    public var seamEdges: [Bool] {
        seamCache.withLock { cache in
            if let cache { return cache }
            let count = edgeCount
            var flags = [Bool](repeating: false, count: count)
            let ok = flags.withUnsafeMutableBufferPointer { fk_seam_edges(handle, $0.baseAddress, Int32(count)) }
            // On a kernel failure no edge counts as a seam (as a failed per-edge query did).
            if !ok { flags = [Bool](repeating: false, count: count) }
            cache = flags
            return flags
        }
    }

    /// Default angle for ``tangentChain(from:angleTolerance:)``: 2°, loose enough for curves
    /// approximated as B-splines (imported STEP) and tight enough that a 5° bend still stops a chain.
    public static let tangentTolerance = 2 * Double.pi / 180

    /// The edges joined to `edge` with tangent (G1) continuity, the seed included, in index order:
    /// the run of lines and arcs around a rounded rectangle, say, but not the edges meeting it at
    /// a corner. Seams and degenerate edges never join a chain. Just `[edge]` on a kernel failure.
    public func tangentChain(from edge: Int, angleTolerance: Double = Shape.tangentTolerance) -> [Int] {
        let count = edgeCount
        guard edge >= 0, edge < count else { return [] }
        var flags = [Bool](repeating: false, count: count)
        let ok = flags.withUnsafeMutableBufferPointer {
            fk_tangent_chain(handle, Int32(edge), angleTolerance, $0.baseAddress, Int32(count))
        }
        guard ok else { return [edge] }
        return flags.indices.filter { flags[$0] }
    }

    /// The boundary loops of a face, outer boundary first, then the holes; each loop's edges in
    /// index order. Empty when the face doesn't exist.
    public func faceLoops(_ face: Int) -> [[Int]] {
        let count = edgeCount
        guard face >= 0, face < faceCount, count > 0 else { return [] }
        var loopOf = [Int32](repeating: -1, count: count)
        let ok = loopOf.withUnsafeMutableBufferPointer { fk_face_loops(handle, Int32(face), $0.baseAddress, Int32(count)) }
        guard ok, let last = loopOf.max(), last >= 0 else { return [] }
        return (0...Int(last)).map { loop in loopOf.indices.filter { loopOf[$0] == Int32(loop) } }
    }

    /// The faces an edge bounds, in index order: two for an ordinary edge, one for a seam.
    public func edgeFaces(_ edge: Int) -> [Int] {
        guard edge >= 0, edge < edgeCount else { return [] }
        var faces = [Int32](repeating: 0, count: 4)
        var n = faces.withUnsafeMutableBufferPointer { fk_edge_faces(handle, Int32(edge), $0.baseAddress, 4) }
        if n > 4 {
            faces = [Int32](repeating: 0, count: Int(n))
            n = faces.withUnsafeMutableBufferPointer { fk_edge_faces(handle, Int32(edge), $0.baseAddress, n) }
        }
        guard n > 0 else { return [] }
        return faces.prefix(Int(n)).map(Int.init)
    }

    /// The loop of `face` that runs through `edge` (all its edges, `edge` included), or nil when
    /// the edge doesn't bound that face.
    public func loop(of face: Int, through edge: Int) -> [Int]? {
        faceLoops(face).first { $0.contains(edge) }
    }

    private static let facePlaceholder =
        FaceInfo(surface: .other, centroid: .zero, normal: .zero, area: 0, boundsMin: .zero, boundsMax: .zero)
    private static let edgePlaceholder =
        EdgeInfo(curve: .other, start: .zero, mid: .zero, end: .zero, tangentAtMid: .zero, length: 0, radius: 0)

    private func kernelFaceInfo(_ index: Int) -> FaceInfo? {
        var info = FKFaceInfo()
        guard index >= 0, fk_face_info(handle, Int32(clamping: index), &info) else { return nil }
        return FaceInfo(info)
    }

    /// Every face's info in one kernel call, which computes the faces in parallel.
    private func kernelFaceInfos() -> Indexed<FaceInfo> {
        let count = faceCount
        guard count > 0 else { return Indexed(count: 0, placeholder: Self.facePlaceholder) { _ in nil } }
        var infos = [FKFaceInfo](repeating: FKFaceInfo(), count: count)
        var ok = [Bool](repeating: false, count: count)
        let done = infos.withUnsafeMutableBufferPointer { i in
            ok.withUnsafeMutableBufferPointer { o in fk_face_infos(handle, i.baseAddress, o.baseAddress, Int32(count)) }
        }
        // If the batch fails as a whole, ask face by face (failing faces get the placeholder).
        guard done else { return Indexed(count: count, placeholder: Self.facePlaceholder, kernelFaceInfo) }
        return Indexed(count: count, placeholder: Self.facePlaceholder) { ok[$0] ? FaceInfo(infos[$0]) : nil }
    }

    private func kernelEdgeInfo(_ index: Int) -> EdgeInfo? {
        var info = FKEdgeInfo()
        guard index >= 0, fk_edge_info(handle, Int32(clamping: index), &info) else { return nil }
        return EdgeInfo(
            curve: CurveType(rawValue: Int32(info.curve.rawValue)) ?? .other, start: Vec3(info.start),
            mid: Vec3(info.mid), end: Vec3(info.end), tangentAtMid: Vec3(info.tangentAtMid), length: info.length,
            radius: info.radius)
    }

    /// Plane of a planar face: origin at the centroid, outward normal, xDir along the longest
    /// straight edge. nil for non-planar faces or invalid indices.
    public func facePlane(_ index: Int) -> Plane? {
        var p = FKPlane()
        guard index >= 0, fk_face_plane(handle, Int32(clamping: index), &p) else { return nil }
        return Plane(p).withReadableXAxis()
    }

    /// Standalone copy of one face (e.g. for measuring or as an extrude profile).
    public func face(_ index: Int) throws -> Shape {
        try Shape.make(fk_subshape_face(handle, Int32(clamping: index)), "Face")
    }

    /// Standalone copy of one edge.
    public func edge(_ index: Int) throws -> Shape {
        try Shape.make(fk_subshape_edge(handle, Int32(clamping: index)), "Edge")
    }

    /// Standalone copy of one vertex.
    public func vertex(_ index: Int) throws -> Shape {
        try Shape.make(fk_subshape_vertex(handle, Int32(clamping: index)), "Vertex")
    }

    /// Position of vertex `index`; nil for an invalid index.
    public func vertexPoint(_ index: Int) -> Vec3? {
        var p = FKVec3()
        guard index >= 0, fk_vertex_point(handle, Int32(clamping: index), &p) else { return nil }
        return Vec3(p)
    }

    /// Radius of a cylindrical or spherical face; nil for other faces or invalid indices.
    public func faceRadius(_ index: Int) -> Double? {
        var r = 0.0
        guard index >= 0, fk_face_radius(handle, Int32(clamping: index), &r) else { return nil }
        return r
    }

    /// The axis a face turns around (cylinder, cone, sphere, torus, surface of revolution);
    /// nil for other faces or invalid indices.
    public func faceAxis(_ index: Int) -> FaceAxis? {
        var kind: Int32 = 0
        var origin = FKVec3(), direction = FKVec3()
        var radius = 0.0, minor = 0.0, angle = 0.0
        guard index >= 0, fk_face_axis(handle, Int32(clamping: index), &kind, &origin, &direction, &radius, &minor, &angle),
            let k = FaceAxis.Kind(rawValue: kind)
        else { return nil }
        return FaceAxis(kind: k, origin: Vec3(origin), direction: Vec3(direction).normalized, radius: radius,
                        minorRadius: minor, semiAngle: angle)
    }

    /// A face's surface sampled on an `nu` × `nv` grid of its parameters (see ``FaceGrid``); nil for
    /// invalid indices or a face without a parameter range.
    public func faceGrid(_ index: Int, nu: Int, nv: Int) -> FaceGrid? {
        guard index >= 0, (2...1024).contains(nu), (2...1024).contains(nv) else { return nil }
        var points = [FKVec3](repeating: FKVec3(), count: nu * nv)
        var bounds = [Double](repeating: 0, count: 4)
        var uClosed = false, vClosed = false, reversed = false
        guard fk_face_grid(handle, Int32(clamping: index), Int32(nu), Int32(nv), &points, &bounds,
                           &uClosed, &vClosed, &reversed)
        else { return nil }
        return FaceGrid(nu: nu, nv: nv, points: points.map(Vec3.init), uRange: bounds[0]...bounds[1],
                        vRange: bounds[2]...bounds[3], uClosed: uClosed, vClosed: vClosed, reversed: reversed)
    }

    /// The solids of this shape as separate shapes.
    public func solids() -> [Shape] {
        guard let list = fk_solids(handle) else { return [] }
        defer { fk_list_free(list) }
        return (0..<fk_list_count(list)).compactMap { i in fk_list_get(list, i).map(Shape.init(owning:)) }
    }

    // MARK: Analysis

    // Bounds, volume, area and validity are computed once per shape, like the topology tables:
    // agent tools report them for every changed body on each request, and the evaluator asks
    // for bounds when picking booleans' targets and the display deflection.

    /// Optimal axis-aligned bounds; nil for an empty shape. Computed once per shape.
    public var bounds: (min: Vec3, max: Vec3)? {
        Self.cached(boundsCache) {
            var lo = FKVec3(), hi = FKVec3()
            guard fk_bounds(handle, &lo, &hi) else { return nil }
            return (Vec3(lo), Vec3(hi))
        }
    }

    /// Computed once per shape.
    public var volume: Double { Self.cached(volumeCache) { fk_volume(handle) } }
    /// Computed once per shape.
    public var surfaceArea: Double { Self.cached(areaCache) { fk_surface_area(handle) } }
    /// Volume and surface area integrated to a relative error of `precision` per face (e.g. 1e-9).
    /// Slow; for checks that must not move when only an edge's approximation changes.
    public func massProperties(precision: Double) -> (volume: Double, area: Double)? {
        var v = 0.0, a = 0.0
        guard fk_mass_properties(handle, precision, &v, &a) else { return nil }
        return (v, a)
    }

    /// BRepCheck validity and closed shells. Computed once per shape.
    public var isValid: Bool { Self.cached(validCache) { fk_is_valid(handle) } }

    /// The cached value, computed under the lock on first use (so it is computed only once).
    private static func cached<T>(_ cache: borrowing Mutex<T?>, _ compute: () -> T) -> T {
        cache.withLock { value in
            if let value { return value }
            let fresh = compute()
            value = fresh
            return fresh
        }
    }

    /// Shortest distance between this shape and `other`, with the closest points on each.
    public func distance(to other: Shape) -> (distance: Double, pointA: Vec3, pointB: Vec3)? {
        var d = 0.0
        var a = FKVec3(), b = FKVec3()
        let ok = withExtendedLifetime(other) { fk_distance(handle, other.handle, &d, &a, &b) }
        return ok ? (d, Vec3(a), Vec3(b)) : nil
    }

    /// Angle in radians between this shape and `other`, each a flat face or a straight edge (as
    /// returned by `face(_:)` / `edge(_:)`): 0…π/2 when an edge is involved (lines have no
    /// direction), the angle between the outward normals (0…π) for two faces. Throws for anything else.
    public func angle(to other: Shape) throws -> Double {
        var a = 0.0
        let ok = withExtendedLifetime(other) { fk_angle(handle, other.handle, &a) }
        guard ok else { throw KernelError.last("Angle failed") }
        return a
    }

    // MARK: Tessellation

    /// Triangulates the shape: triangles grouped per face (crisp normals between faces,
    /// smooth within a face, counter-clockwise seen from outside) plus one polyline per edge
    /// (empty for seams and degenerate edges). `parallel` meshes the faces on OCCT's thread
    /// pool, which the kernel sizes so that several shapes meshed at once each get threads.
    /// Same mesh either way.
    public func tessellate(linearDeflection: Double = 0.05, angularDeflection: Double = 0.3, parallel: Bool = true) throws -> Mesh {
        guard let m = fk_tessellate(handle, linearDeflection, angularDeflection, parallel) else {
            throw KernelError.last("Tessellation failed")
        }
        defer { fk_mesh_free(m) }
        let vertexCount = Int(fk_mesh_vertex_count(m))
        let triangleCount = Int(fk_mesh_triangle_count(m))

        var positions = [SIMD3<Float>]()
        var normals = [SIMD3<Float>]()
        positions.reserveCapacity(vertexCount)
        normals.reserveCapacity(vertexCount)
        if vertexCount > 0, let p = fk_mesh_positions(m), let n = fk_mesh_normals(m) {
            for i in 0..<vertexCount {
                positions.append(SIMD3(p[3 * i], p[3 * i + 1], p[3 * i + 2]))
                normals.append(SIMD3(n[3 * i], n[3 * i + 1], n[3 * i + 2]))
            }
        }
        var indices = [UInt32]()
        var triangleFaces = [Int32]()
        if triangleCount > 0, let ip = fk_mesh_indices(m), let fp = fk_mesh_triangle_faces(m) {
            indices = Array(UnsafeBufferPointer(start: ip, count: 3 * triangleCount))
            triangleFaces = Array(UnsafeBufferPointer(start: fp, count: triangleCount))
        }
        let edgeCount = Int(fk_mesh_edge_count(m))
        var edges = [[SIMD3<Float>]]()
        edges.reserveCapacity(edgeCount)
        for e in 0..<edgeCount {
            var count: Int32 = 0
            guard let pts = fk_mesh_edge_points(m, Int32(e), &count), count > 0 else {
                edges.append([])
                continue
            }
            edges.append((0..<Int(count)).map { SIMD3(pts[3 * $0], pts[3 * $0 + 1], pts[3 * $0 + 2]) })
        }
        var cornerCount: Int32 = 0
        var brepVertices = [SIMD3<Float>]()
        if let v = fk_mesh_brep_vertices(m, &cornerCount), cornerCount > 0 {
            brepVertices = (0..<Int(cornerCount)).map { i -> SIMD3<Float> in SIMD3(v[3 * i], v[3 * i + 1], v[3 * i + 2]) }
        }
        return Mesh(positions: positions, normals: normals, indices: indices, triangleFaces: triangleFaces, edges: edges,
                    brepVertices: brepVertices)
    }

    /// The exact lines where `plane` cuts the shape (a section view's outline): one polyline per
    /// section edge, discretised to `linearDeflection` (mm) and `angularDeflection` (radians).
    /// Empty when the plane misses the shape. A boolean, so tens of milliseconds on a big body:
    /// run it off the main thread.
    public func section(by plane: Plane, linearDeflection: Double = 0.01, angularDeflection: Double = 0.1) throws -> [[SIMD3<Float>]] {
        guard let m = fk_section(handle, plane.fk, linearDeflection, angularDeflection) else {
            throw KernelError.last("Section failed")
        }
        defer { fk_mesh_free(m) }
        return (0..<Int(fk_mesh_edge_count(m))).compactMap { e in
            var count: Int32 = 0
            guard let pts = fk_mesh_edge_points(m, Int32(e), &count), count > 1 else { return nil }
            return (0..<Int(count)).map { SIMD3(pts[3 * $0], pts[3 * $0 + 1], pts[3 * $0 + 2]) }
        }
    }

    // MARK: Exchange

    public static func importSTEP(url: URL) throws -> Shape {
        try make(url.withUnsafeFileSystemRepresentation { fk_import_step($0) }, "STEP import")
    }

    /// Writes the shapes as separately named solids into one STEP file (AP214, mm).
    public static func exportSTEP(_ items: [(Shape, String)], url: URL) throws {
        let handles: [OpaquePointer?] = items.map { $0.0.handle }
        let names = items.map { strdup($0.1) }
        defer { names.forEach { free($0) } }
        let constNames: [UnsafePointer<CChar>?] = names.map { $0.map { UnsafePointer($0) } }
        let ok = url.withUnsafeFileSystemRepresentation { path in
            handles.withUnsafeBufferPointer { h in
                constNames.withUnsafeBufferPointer { n in
                    fk_export_step(h.baseAddress, n.baseAddress, Int32(items.count), path)
                }
            }
        }
        withExtendedLifetime(items) {}
        if !ok { throw KernelError.last("STEP export failed") }
    }

    /// Native OCCT text serialisation (geometry only, no triangulation). Empty on failure.
    public func brepString() -> String {
        guard let s = fk_brep_write_string(handle) else { return "" }
        defer { fk_string_free(s) }
        return String(cString: s)
    }

    public static func fromBRep(_ string: String) throws -> Shape {
        try make(string.withCString { fk_brep_read_string($0) }, "BRep import")
    }
}

/// Every face's or edge's info, with the indices the kernel couldn't answer for (those hold a placeholder).
private struct Indexed<Info: Sendable>: Sendable {
    var all: [Info]
    var failed: Set<Int>

    init(count: Int, placeholder: Info, _ query: (Int) -> Info?) {
        all = []
        all.reserveCapacity(count)
        failed = []
        for i in 0..<count {
            if let info = query(i) {
                all.append(info)
            } else {
                all.append(placeholder)
                failed.insert(i)
            }
        }
    }

    subscript(index: Int) -> Info? {
        all.indices.contains(index) && !failed.contains(index) ? all[index] : nil
    }
}
