import FilletAgent
import FilletCore
import FilletKernel
import FilletViewport
import SwiftUI

/// What tapping in the viewport does right now.
enum PickMode: Equatable {
    case idle
    /// Choosing where a new sketch goes: an origin plane or a flat face.
    case sketchPlane
    /// Sketch mode with the select tool (or a drawing tool, which takes tool input instead).
    case sketch
    /// Choosing profile regions of a sketch (extrude, revolve).
    case regions(sketch: UUID)
    /// Choosing edges (fillet, chamfer).
    case edges
    /// Choosing faces (shell, press pull, texture, supports).
    case faces
    /// Choosing a single face (lay flat).
    case singleFace
    /// Choosing bodies (combine, move, mirror, a body pattern).
    case bodies
    /// Placing hole centres on a flat face (hole).
    case holePoints
    /// Picking things to measure (see `MeasureState`).
    case measure
    /// Choosing where Section view cuts: an origin plane or a flat face.
    case sectionPlane
    /// Section view's handles are up (see `SectionState`): only they take a drag.
    case section
}

extension DesignSession {
    var pickMode: PickMode {
        if sketchEditor != nil { return .sketch }
        if choosingSketchPlane { return .sketchPlane }
        if choosingSectionPlane { return .sectionPlane }
        if measure != nil { return .measure }
        guard let feature = editingFeature else { return sectionMode == .editing ? .section : .idle }
        switch feature.kind {
        case .extrude(let e): return .regions(sketch: e.sketch)
        case .revolve(let r): return .regions(sketch: r.sketch)
        case .fillet, .chamfer: return .edges
        case .shell, .pressPull, .texture, .supports: return .faces
        case .layFlat: return .singleFace
        case .hole: return .holePoints
        // A feature pattern picks its steps in the timeline, not bodies in the viewport.
        case .pattern(let p) where p.objects == .features: return .idle
        case .combine, .move, .scale, .mirror, .pattern: return .bodies
        default: return .idle
        }
    }

    var pickFilter: PickFilter {
        switch pickMode {
        case .idle: [.faces, .edges]
        case .sketchPlane: [.faces, .referencePlanes]
        case .sketch: sketchEditor?.tool == .select ? [.sketchCurves, .sketchPoints] : []
        case .regions: [.regions, .handles]
        case .edges: [.edges]
        case .faces, .singleFace, .bodies, .holePoints: [.faces]
        case .measure: measure?.picksBodies == true ? [.bodies] : [.faces, .edges, .vertices]
        case .sectionPlane: [.faces, .referencePlanes]
        case .section: []
        }
    }

    // MARK: Scene

    /// The viewport's scene. With `fadesStaleRelief`, a relief that is being rebuilt shows faded
    /// (`staleReliefBodies`); the editor turns that on once a recompute has run long enough to notice.
    func makeScene(fadesStaleRelief: Bool = false) -> ViewportScene {
        var scene = ViewportScene()
        let selected = Set(selection.compactMap(\.pickTarget))
        let stale = fadesStaleRelief ? staleReliefBodies : []
        let tinted = showOverhangs ? tintedOverhangFaces : nil
        for body in model.bodies {
            let mesh = model.meshes[body.ref] ?? .empty
            var highlight = BodyHighlight.none
            if pickMode == .bodies, case .some(let f) = editingFeature, f.kind.selectedBodies.contains(body.ref) {
                highlight = .selected
            } else if selection.contains(.body(body.ref)) {
                highlight = .selected
            }
            var shown = SceneBody(
                id: body.ref.feature, mesh: mesh, version: body.displayVersion,
                color: body.displayColor(in: document).flatMap(ViewportColor.init(hexString:)),
                // Fins being edited show, also when they are hidden otherwise.
                visible: !hiddenBodies.contains(body.ref) || body.ref.feature == editing?.feature && body.isSupport, highlight: highlight)
            // A textured body keeps its edges but not the silhouettes of its relief.
            shown.showsSilhouettes = body.textures.isEmpty
            // Only the relief fades: it's what takes the time to rebuild, and the faces it's on
            // say which texture is out of date.
            if stale.contains(body.ref) { shown.fadedFaces = texturedFaces(of: body) }
            if let tinted { shown.overhangFaces = tinted[body.ref] ?? [] }
            if body.isSupport, fadesStaleRelief, body.ref.feature == editing?.feature, isEditedSupportsUpdating {
                shown.fadedFaces = Set(0..<body.shape.faceCount)
            }
            scene.bodies.append(shown)
        }
        scene.selection = selected.union(editingSelectionTargets())
        if let s = editingSupports { scene.pickedLean = supportsLean(s) }
        scene.hover = hover?.pickTarget
        let preset = document.printerPreset
        scene.plate = BuildPlate(name: preset.name, size: preset.bedSize)
        if showOverhangs {
            let minZ = model.bodies.compactMap { $0.shape.bounds?.min.z }.min() ?? 0
            scene.overhang = OverhangStyle(thresholdDegrees: overhangAngle, bedZ: minZ)
            scene.overhang?.gentleUpTo = alarmingOverhangAngle
        }
        scene.sketch = sketchOverlay()
        if pickMode == .sketchPlane || pickMode == .sectionPlane {
            scene.referencePlanes = originPlanePatches
            scene.pickableFaces = planarFaces()
        }
        if choosingHoleFace { scene.pickableFaces = planarFaces() }
        // Mid-drag the viewport takes each step of the section straight from the drag
        // (`viewportSectionDragged`): read it unsubscribed, so a step doesn't rebuild the scene.
        let section = sectionDrag != nil ? sectionUntracked : self.section
        scene.section = shownSection(section)
        scene.sectionCurves = sectionCurves
        scene.sectionOnly = sectionOnly
        scene.sectionDrawing = section2D
        // A section drawing is the cut on its own: no bed, its name or the ground grid.
        if section2D && scene.section != nil {
            scene.plate = nil
            scene.showsGroundGrid = false
        }
        // Section's readouts are the value pill and angle tags on the canvas (`SectionGizmoOverlay`).
        scene.handles = pickMode == .section ? sectionHandles(section) : editingHandles()
        scene.measures = sketchMeasures() + handleMeasures(pickMode == .section ? [] : scene.handles)
        scene.edgeHighlights = edgeHighlights()
        // What hangs free beside its fins, in the overhang tint's red.
        let open = editingSupports != nil ? shownPatches : showOverhangs ? printCheck?.patches ?? [] : []
        scene.previews = (open.isEmpty ? [] : [OverhangPatch.sceneBody(open)]) + [fallingPart].compactMap(\.self)
        // A fillet's or chamfer's picked edges are the body's before it: hidden by that, not the result.
        scene.bodiesBefore = model.meshesBefore.compactMap { ref, mesh in
            guard let shape = model.bodyBefore(ref)?.shape else { return nil }
            return SceneBody(id: ref.feature, mesh: mesh, version: ObjectIdentifier(shape).hashValue, pickable: false)
        }
        applyMeasure(to: &scene)
        return scene
    }

    /// The origin planes offered while choosing where to sketch: the bed plane as a square around
    /// the origin and the two upright planes standing on the bed, reaching past the visible bodies.
    var originPlanePatches: [ReferencePlane] {
        var reach = 50.0, floor = 0.0
        if let b = visibleBodyBounds {
            reach = max(reach, [b.min.x, b.min.y, b.max.x, b.max.y, b.max.z].map(abs).max()! * 1.15)
            floor = min(0, b.min.z)
        }
        return StandardPlane.allCases.map { p in
            ReferencePlane(id: p.rawValue, plane: p.plane, u: -reach...reach,
                           v: p == .xy ? -reach...reach : floor...reach, label: p.title)
        }
    }

    /// Per shown body, the faces a sketch can go on: the flat ones.
    func planarFaces() -> [UUID: Set<Int>] {
        var result: [UUID: Set<Int>] = [:]
        planarFaceCache = planarFaceCache.filter { cached in model.bodies.contains { $0.ref == cached.key } }
        for body in model.bodies where !hiddenBodies.contains(body.ref) {
            if let cached = planarFaceCache[body.ref], cached.shape === body.shape {
                result[body.ref.feature] = cached.faces
                continue
            }
            let faces = Set((0..<body.shape.faceCount).filter { body.shape.facePlane($0) != nil })
            planarFaceCache[body.ref] = (body.shape, faces)
            result[body.ref.feature] = faces
        }
        return result
    }

    /// Edges/faces of the feature being edited, shown as selected on the displayed result.
    private func editingSelectionTargets() -> Set<PickTarget> {
        guard let feature = editingFeature else { return [] }
        var targets: Set<PickTarget> = []
        switch feature.kind {
        // A fillet's or chamfer's edges are gone from its result, so resolving them there lands on
        // whatever edge is nearest (after a widening, one inside a pocket). They are drawn dashed
        // from the edges the evaluator resolved instead (`edgeHighlights`).
        // A shell's removed faces are openings in its result, so there is nothing to highlight there
        // either; the inspector lists them.
        case .layFlat(let l):
            // Lay flat only moves the body, so face numbering is unchanged: resolve against the
            // pre-feature body (where the stored signature was taken) and highlight that index.
            if let before = model.bodyBefore(l.body)?.shape,
                let i = ReferenceResolver.resolve(l.face.signature, in: before.faceInfos)
            {
                targets.insert(.face(body: l.body.feature, index: i))
            }
        case .pressPull(let p):
            targets.formUnion(pressPullSelectionTargets(p))
        case .supports(let s):
            targets.formUnion(supportsHighlight(s).targets)
        // A texture's faces aren't tinted: the live texture on them shows what is picked, and a
        // selection tint would hide the very relief being tuned.
        default: break
        }
        return targets
    }

    private func sketchOverlay() -> SketchOverlay? {
        let sketchID: UUID
        var regionsSelectable = false
        var selectedRegions: [RegionRef] = []
        switch pickMode {
        case .sketch:
            guard let id = sketchEditor?.sketch else { return nil }
            sketchID = id
        case .regions(let id):
            sketchID = id
            regionsSelectable = true
            if case .extrude(let e) = editingFeature?.kind { selectedRegions = e.regions }
            if case .revolve(let r) = editingFeature?.kind { selectedRegions = r.regions }
        default:
            guard let id = unconsumedSketch else { return nil }
            sketchID = id
        }
        guard let evaluated = model.sketches[sketchID] else { return nil }
        var overlay = SketchOverlay(plane: evaluated.plane)
        let editor = sketchEditor?.sketch == sketchID ? sketchEditor : nil

        // The revolve axis chosen from the sketch's lines shows as picked.
        var axisLine: UUID?
        if case .revolve(let r) = editingFeature?.kind, case .sketchLine(let id) = r.axis { axisLine = id }
        let ev = model.parameters.evaluator
        // Where the selected vertex is: the dots of every line joined there show it.
        let selectedVertex = editor?.selectedVertex.flatMap { v -> SIMD2<Double>? in
            guard let shape = evaluated.source.shape(v.shape), shape.vertices.indices.contains(v.index) else { return nil }
            return try? shape.vertices[v.index].evaluate(using: ev)
        }
        for shape in evaluated.source.shapes {
            var style: SketchCurveStyle = shape.construction ? .construction : .normal
            // Selected construction stays dashed: a shape just drawn is selected, and solid blue hid
            // that "Draw construction lines" had made it construction.
            // A line whose end is selected is only tinted, so the end reads as what's picked.
            if editor?.selectedVertex?.shape == shape.id, !shape.construction { style = .hover }
            else if editor?.selectedShapes.contains(shape.id) == true || shape.id == axisLine { style = shape.construction ? .selectedConstruction : .selected }
            else if hover == .sketchShape(sketch: sketchID, shape: shape.id) { style = .hover }
            for line in evaluated.curves[shape.id] ?? [] {
                overlay.curves.append(SketchCurve(shapeID: shape.id, points: line, style: style))
            }
            if editor != nil {
                for (i, p) in shape.snapPoints(using: ev).enumerated() where p.kind != .quadrant {
                    let isSelected = selectedVertex.map { (($0 - p.position) * ($0 - p.position)).sum() < 1e-14 } == true
                        && [.endpoint, .point].contains(p.kind)
                    let style: SketchPointStyle = isSelected ? .selected : .normal
                    overlay.points.append(SketchPoint(shapeID: shape.id, index: i, position: p.position, style: style))
                }
            }
        }
        if let regions = evaluated.regions {
            for (i, triangles) in evaluated.regionFills.enumerated() {
                let selected = regionsSelectable && selectedRegions.contains { regions.region(containing: $0.point) == i }
                let hovered = regionsSelectable && hover == .region(sketch: sketchID, index: i)
                overlay.regions.append(SketchRegion(index: i, triangles: triangles, selected: selected, hover: hovered))
            }
        }
        if let editor {
            for line in editor.engine.preview() {
                overlay.curves.append(SketchCurve(shapeID: UUID(), points: line, style: .preview))
            }
            if editor.tool != .select, let c = editor.engine.cursor {
                overlay.points.append(SketchPoint(shapeID: UUID(), index: 0, position: c, style: .snap))
            }
            let snap = editor.move != nil ? editor.moveSnap : editor.tool == .select ? nil
                : SnapResolution(point: .zero, snap: editor.engine.snap, guides: editor.engine.guides, markers: editor.engine.markers)
            if let snap { addSnapFeedback(snap, to: &overlay) }
            overlay.grid = adaptiveGrid(snap: editor.gridSize, plane: evaluated.plane)
        }
        return overlay
    }

    /// Dashed guides past both their ends (a little past the vertex, further past the pointer, in
    /// on-screen points) and the markers of a snap.
    private func addSnapFeedback(_ snap: SnapResolution, to overlay: inout SketchOverlay) {
        let perPoint = camera.worldUnitsPerPoint(at: overlay.plane.origin, viewSize: viewSize)
        for g in snap.guides {
            let v = g.to - g.from
            let length = (v.x * v.x + v.y * v.y).squareRoot()
            guard length > 1e-9 else { continue }
            let u = v / length
            overlay.guides.append(SketchGuide(from: g.from - u * 12 * perPoint, to: g.to + u * 32 * perPoint))
        }
        for m in snap.markers {
            switch m {
            case .anchor(let p):
                overlay.markers.append(SketchSnapMarker(position: p, shape: .circle, anchor: true))
            case .target(let p, let kind):
                let shape: SketchSnapMarker.Shape = switch kind {
                case .endpoint, .point: .square
                case .midpoint: .triangle
                case .intersection: .cross
                case .quadrant: .diamond
                case .center: .circle
                }
                overlay.markers.append(SketchSnapMarker(position: p, shape: shape))
            }
        }
    }

    /// Grid lines that show the snap step itself when zoomed in enough, coarser
    /// round steps (×5, ×10…) when zoomed out; major lines land on round values.
    private func adaptiveGrid(snap: Double, plane: Plane) -> SketchGrid {
        let base = snap > 0 ? snap : 1
        let mmPerPoint = max(camera.worldUnitsPerPoint(at: plane.origin, viewSize: viewSize), 1e-6)
        let minSpacing = 4 * mmPerPoint  // lines no closer than ~4 pt on screen
        var minor = base
        var multipliers = [5.0, 2.0].makeIterator()  // 1 → 5 → 10 → 50 → 100…
        while minor < minSpacing {
            guard let m = multipliers.next() else { multipliers = [5.0, 2.0].makeIterator(); continue }
            minor *= m
        }
        let leading = minor / pow(10, floor(log10(minor)))
        let majorEvery = abs(leading - 1) < 1e-6 ? 10 : 2
        let visible = Double(max(viewSize.width, viewSize.height)) * mmPerPoint
        return SketchGrid(spacing: minor, majorEvery: majorEvery, extent: max(200, visible * 1.5))
    }

    /// Live dimensions of the shape being drawn, with the size being typed and the locked ones marked.
    private func sketchMeasures() -> [MeasureAnnotation] {
        guard let editor = sketchEditor, let plane = model.sketches[editor.sketch]?.plane else { return [] }
        let fields = editor.engine.dimensionFields()
        func entry(_ field: Int?) -> MeasureEntry {
            guard let field else { return .live }
            if let typing = editor.typing, typing.field == field { return .typing(replacing: typing.text.isEmpty) }
            return fields.indices.contains(field) && fields[field].locked ? .locked : .live
        }
        // A line's angle shows only once it's typed or locked; at other times it would crowd the length.
        let dims = editor.engine.previewDimensions().filter { $0.from != $0.to || entry($0.field) != .live }
        guard !dims.isEmpty else { return [] }
        func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
        // Like dimension lines on a drawing: offset each one outward, away from the shape's middle.
        let lined = dims.filter { length($0.to - $0.from) > 1e-9 }
        let all = lined.flatMap { [$0.from, $0.to] }
        let centre = all.reduce(SIMD2<Double>(0, 0), +) / Double(max(all.count, 1))
        let gap = 16 * camera.worldUnitsPerPoint(at: plane.origin, viewSize: viewSize)
        return dims.enumerated().map { i, d in
            let along = d.to - d.from
            var from = d.from, to = d.to
            if length(along) <= 1e-9, let field = d.field, fields.indices.contains(field) {
                // The angle sits inside the angle it measures, between the +X axis and the line.
                let half = fields[field].value / 2 * .pi / 180
                from += SIMD2(cos(half), sin(half)) * gap * 2.5
                to = from
            } else if lined.count > 1 {
                var normal = SIMD2(-along.y, along.x) / length(along)
                let mid = (d.from + d.to) / 2
                if ((mid - centre) * normal).sum() < 0 { normal = -normal }
                from += normal * gap
                to += normal * gap
            }
            var label = d.label
            if let typing = editor.typing, typing.field == d.field, !typing.text.isEmpty { label = typing.text }
            return MeasureAnnotation(id: "draw-\(i)", from: plane.point(from), to: plane.point(to), label: label,
                                     showsLine: from != to, entry: entry(d.field))
        }
    }

    /// The newest sketch no feature uses yet (shown so it can be extruded).
    var unconsumedSketch: UUID? {
        let active = document.activeFeatures
        let used = Set(active.flatMap(\.referencedFeatures))
        return active.last { if case .sketch = $0.kind { !used.contains($0.id) } else { false } }?.id
    }

    private func editingHandles() -> [Handle] {
        if case .pressPull(let p) = editingFeature?.kind { return pressPullHandles(p) }
        guard case .extrude(let e) = editingFeature?.kind, let sketch = model.sketches[e.sketch],
            let regions = sketch.regions, let first = e.regions.first,
            let distance = try? model.parameters.evaluator.length(e.distance)
        else { return [] }
        let anchor = regions.region(containing: first.point).map { regions.interiorPoint($0) } ?? first.point
        // Orange: it manipulates the feature being edited (active), not something picked.
        return [Handle(id: "distance", origin: sketch.plane.point(anchor), direction: sketch.plane.normal, value: distance,
                       color: ViewportColor(hex: 0xF26B1D))]
    }

    /// The live value beside each handle's arrowhead, so dragging shows the distance on the canvas.
    private func handleMeasures(_ handles: [Handle]) -> [MeasureAnnotation] {
        handles.map { h in
            let perPoint = camera.worldUnitsPerPoint(at: h.tip, viewSize: viewSize)
            let beside = h.tip + h.direction * (60 * perPoint)  // past the 48 pt arrow
            return MeasureAnnotation(id: "handle-\(h.id)", from: beside, to: beside,
                                     label: "\(ExprField.format(h.value)) mm", showsLine: false)
        }
    }
}

// MARK: - Input

extension DesignSession: ViewportDelegate {
    var wantsToolInput: Bool {
        guard let editor = sketchEditor else { return false }
        return editor.tool != .select
    }

    func viewportDidTap(target: PickTarget?, hit: PickHit?, ray: Ray, location: CGPoint, modifiers: ViewportModifiers,
                        pointer: PointerKind) {
        noteTap(target)
        switch pickMode {
        case .idle:
            selectionTapped(target, modifiers: modifiers, pointer: pointer)
        case .sketchPlane:
            // Empty space and curved faces keep waiting; the bar over the viewport says what to pick.
            switch target {
            case .referencePlane(let id):
                if let plane = StandardPlane(rawValue: id) { startSketch(on: plane) }
            case .face(let body, let index):
                startSketch(onFace: BodyRef(body), index)
            default: break
            }
        case .sketch:
            guard let id = sketchEditor?.sketch else { return }
            switch target {
            case .sketchPoint(let shape, let point) where sketchVertex(shape: shape, point: point) != nil:
                // A line's end selects just that point (and its line, for the inspector); tapped again, neither.
                let vertex = sketchVertex(shape: shape, point: point)
                if sketchEditor?.selectedVertex == vertex {
                    sketchEditor?.selectedShapes.remove(shape)
                } else {
                    sketchEditor?.selectedShapes.insert(shape)
                    sketchEditor?.selectedVertex = vertex
                }
            case .sketchShape(let shape), .sketchPoint(let shape, _):
                guard model.sketches[id]?.source.shape(shape) != nil else { return }
                if sketchEditor?.selectedShapes.contains(shape) == true {
                    if sketchEditor?.selectedVertex?.shape == shape {
                        sketchEditor?.selectedVertex = nil  // from its end to the whole line
                    } else {
                        sketchEditor?.selectedShapes.remove(shape)
                    }
                } else {
                    sketchEditor?.selectedShapes.insert(shape)
                }
            default:
                sketchEditor?.selectedShapes = []
            }
        case .regions(let sketchID):
            guard case .region(let index) = target, let regions = model.sketches[sketchID]?.regions else { return }
            updateEditing { feature in
                func toggle(_ refs: inout [RegionRef]) {
                    if let i = refs.firstIndex(where: { regions.region(containing: $0.point) == index }) {
                        refs.remove(at: i)
                    } else {
                        refs.append(RegionRef(regions.interiorPoint(index)))
                    }
                }
                if case .extrude(var e) = feature.kind { toggle(&e.regions); feature.kind = .extrude(e) }
                if case .revolve(var r) = feature.kind { toggle(&r.regions); feature.kind = .revolve(r) }
            }
        case .edges:
            guard case .edge(let bodyID, let index) = target else { return }
            toggleEditingEdge(body: BodyRef(bodyID), displayedEdge: index)
        case .faces, .singleFace:
            guard case .face(let bodyID, let index) = target else { return }
            if editingSupports != nil { supportsTapped(target, hit: hit); return }
            toggleEditingFace(body: BodyRef(bodyID), displayedFace: index, single: pickMode == .singleFace)
        case .bodies:
            guard let bodyID = target?.bodyID else { return }
            toggleEditingBody(BodyRef(bodyID))
        case .holePoints:
            holeTapped(target: target, hit: hit)
        case .measure:
            measureTapped(target)
        case .sectionPlane:
            // Like choosing a sketch plane: empty space and curved faces keep waiting.
            switch target {
            case .referencePlane(let id):
                if let plane = StandardPlane(rawValue: id) { startSection(on: plane) }
            case .face(let body, let index):
                startSection(onFace: BodyRef(body), index)
            default: break
            }
        case .section:
            // Only the handles take input; a stray tap mustn't throw the cut somewhere else.
            break
        }
    }

    func viewportDidDoubleTap(target: PickTarget?, face: PickTarget?, location: CGPoint, modifiers: ViewportModifiers,
                              pointer: PointerKind) -> Bool {
        doubleTapped(target, face: face, modifiers: modifiers, pointer: pointer)
    }

    func viewportDidBoxSelect(_ targets: [PickTarget], box: SelectionBox) {
        boxSelected(targets, box: box)
    }

    func viewportHoverChanged(target: PickTarget?) {
        let sketchID = sketchEditor?.sketch ?? { if case .regions(let s) = pickMode { s } else { nil } }()
        switch target {
        case .region(let i): hover = sketchID.map { .region(sketch: $0, index: i) }
        // A line's end lights alone: dragging it moves only that end. Other points move the whole shape.
        case .sketchPoint(let shape, let point) where sketchVertex(shape: shape, point: point) != nil:
            hover = sketchID.map { .sketchPoint(sketch: $0, shape: shape, index: point) }
        case .sketchShape(let shape), .sketchPoint(let shape, _): hover = sketchID.map { .sketchShape(sketch: $0, shape: shape) }
        case .some(let t): hover = Selection(t)
        case nil: hover = nil
        }
    }

    func viewportToolHover(_ event: ViewportToolEvent) {
        guard let (p, ctx) = sketchInput(event) else { return }
        sketchEditor?.engine.hover(p, context: ctx)
    }

    func viewportToolBegan(_ event: ViewportToolEvent) {
        if event.pointer == .pencil { pencilHasDrawn = true }
        guard let (p, ctx) = sketchInput(event) else { return }
        sketchEditor?.engine.press(p, context: ctx)
    }

    func viewportToolMoved(_ event: ViewportToolEvent) {
        guard let (p, ctx) = sketchInput(event) else { return }
        sketchEditor?.engine.drag(p, context: ctx)
    }

    func viewportToolEnded(_ event: ViewportToolEvent) {
        guard lockTypedBeforePlacing() else { return }  // the toast says what was wrong with the typed size
        guard let (p, ctx) = sketchInput(event), let shapes = sketchEditor?.engine.release(p, context: ctx) else { return }
        addSketchShapes(shapes)
    }

    func viewportToolCancelled() {
        sketchEditor?.engine.cancel()
    }

    func viewportHandleDragged(id: String, value: Double) {
        if dragSectionHandle(id: id, value: value) { return }
        if id == Self.pressPullHandleID { dragPressPullHandle(to: value); return }
        guard id == "distance" else { return }
        let rounded = (value * 10).rounded() / 10
        updateEditing { feature in
            if case .extrude(var e) = feature.kind {
                e.distance = Expr(rounded == 0 ? 0.1 : rounded)
                feature.kind = .extrude(e)
            }
        }
    }

    func viewportSectionDragged(id: String) -> SectionDragStep? { sectionDragStep(id: id) }

    func viewportHandlePressed(id: String) { pressSectionHandle(id: id) }

    func viewportHandleDragEnded(id: String, value: Double) {
        if sectionDrag != nil { sectionDrag = nil }
        // A tilt turned in 2D: look straight at the cut where it ended up.
        if section2D, id == Self.sectionTiltUHandleID || id == Self.sectionTiltVHandleID { lookStraightAtSection() }
    }

    /// Select tool: a press on a shape that starts to move drags the selection, a press on a line's
    /// end drags that end (see `beginSketchMove`).
    func viewportShouldBeginDrag(target: PickTarget, event: ViewportToolEvent) -> Bool {
        guard pickMode == .sketch, sketchEditor?.tool == .select, let (press, _) = sketchInput(event) else { return false }
        let adding = !event.modifiers.isDisjoint(with: [.shift, .command])
        switch target {
        case .sketchShape(let shape): return beginSketchMove(grabbing: shape, point: nil, at: press, adding: adding)
        case .sketchPoint(let shape, let i): return beginSketchMove(grabbing: shape, point: i, at: press, adding: adding)
        default: return false
        }
    }

    func viewportDragMoved(_ event: ViewportToolEvent) {
        guard let (p, ctx) = sketchInput(event) else { return }
        dragSketchMove(to: p, context: ctx)
    }

    func viewportDragEnded(_ event: ViewportToolEvent) {
        guard let (p, ctx) = sketchInput(event) else { cancelSketchMove(); return }
        endSketchMove(at: p, context: ctx)
    }

    func viewportDragCancelled() {
        cancelSketchMove()
    }

    func viewportCameraChanged(_ camera: Camera) {
        self.camera = camera
    }

    func viewportKeyDown(_ key: ViewportKey) -> Bool {
        handleDimensionKey(key)
    }

    func viewportPencilToolSwitch() {
        sketchEditor?.switchPencilTool()
    }

    /// Fingers orbit by default on iPad. A second finger orbit or tap while a drawing tool waits,
    /// with no Pencil stroke yet, reads as someone without a Pencil trying to draw: offer finger drawing.
    func viewportFingerMissedTool() {
        guard !pencilHasDrawn, !offeredFingerDrawing else { return }
        fingerMissedToolCount += 1
        guard fingerMissedToolCount >= 2 else { return }
        offeredFingerDrawing = true
        message = ToastMessage("No Apple Pencil? Turn on finger drawing to sketch with your finger.", action: .drawWithFinger)
    }

    // MARK: Helpers

    /// The vertex a picked point of the open sketch is (a line's end, not its midpoint).
    func sketchVertex(shape: UUID, point: Int) -> SketchVertex? {
        guard let editor = sketchEditor, case .sketch(let sketch)? = document.feature(editor.sketch)?.kind else { return nil }
        return sketch.vertex(shape: shape, point: point, using: model.parameters.evaluator)
    }

    /// Projects a tool event onto the open sketch's plane, with snapping context.
    private func sketchInput(_ event: ViewportToolEvent) -> (SIMD2<Double>, SnapContext)? {
        guard let editor = sketchEditor, let evaluated = model.sketches[editor.sketch],
            let world = evaluated.plane.intersect(rayOrigin: event.ray.origin, direction: event.ray.direction)
                ?? evaluated.plane.intersect(rayOrigin: event.ray.origin, direction: -event.ray.direction)
        else { return nil }
        let p = evaluated.plane.project(world)
        let ev = model.parameters.evaluator
        // The document's sketch, so shapes drawn since the last recompute snap too.
        var sketch = evaluated.source
        if case .sketch(let current)? = document.feature(editor.sketch)?.kind { sketch = current }
        // The snap radius is the pointer's pick tolerance on screen, in mm at the pointer's depth.
        let perPoint = camera.worldUnitsPerPoint(at: world, viewSize: viewSize)
        let tolerance = editor.snapSettings.radius(pointerTolerance: event.pointer.tolerance, unitsPerPoint: perPoint)
        var context = SnapContext(targets: snapTargets(sketch, on: evaluated.plane, using: ev), tolerance: tolerance, gridSize: editor.gridSize)
        context.settings = editor.snapSettings
        // Offset picks curves, including ones drawn since the last recompute.
        if editor.tool == .offset { context.sketch = sketch; context.evaluator = ev }
        return (p, context)
    }

    /// Snap targets of `sketch`, the sketch origin and the edges of visible bodies lying in `plane`
    /// (the face a sketch is on, the bed under a part), rebuilt only when one of them changes.
    private func snapTargets(_ sketch: Sketch, on plane: Plane, using ev: Evaluator) -> SnapTargets {
        let bodies = snapBodies
        let key = bodies.map { ObjectIdentifier($0.shape) }
        if let cached = snapTargetCache, cached.sketch == sketch, cached.values == ev.values, cached.plane == plane, cached.bodies == key {
            return cached.targets
        }
        let references = bodies.map { $0.shape.snapReference(in: plane, source: $0.ref.feature) }.filter { !$0.isEmpty }
        let targets = sketch.snapTargets(using: ev, references: references)
            .adding([SnapPoint(position: .zero, kind: .point, shape: UUID())])
        snapTargetCache = (sketch, ev.values, plane, key, targets)
        return targets
    }

    /// The bodies the open sketch snaps to: the visible ones as they were just before it, so
    /// editing an early sketch doesn't snap to what later steps made of it.
    private var snapBodies: [EvaluatedBody] {
        #if DEBUG
        // The "before" take of the snapping demo: only the sketch's own shapes snap.
        if ProcessInfo.processInfo.environment["FILLET_SNAP_BODY_EDGES"] == "0" { return [] }
        #endif
        let bodies = editing?.feature == sketchEditor?.sketch ? model.bodiesBefore ?? model.bodies : model.bodies
        return bodies.filter { !hiddenBodies.contains($0.ref) }
    }
}

extension Selection {
    init?(_ target: PickTarget) {
        switch target {
        case .face(let b, let i): self = .face(BodyRef(b), i)
        case .edge(let b, let i): self = .edge(BodyRef(b), i)
        case .body(let b): self = .body(BodyRef(b))
        case .referencePlane(let id):
            guard let plane = StandardPlane(rawValue: id) else { return nil }
            self = .originPlane(plane)
        default: return nil
        }
    }

    var pickTarget: PickTarget? {
        switch self {
        case .face(let b, let i): .face(body: b.feature, index: i)
        case .edge(let b, let i): .edge(body: b.feature, index: i)
        case .body(let b): .body(b.feature)
        case .region(_, let i): .region(i)
        case .sketchShape(_, let s): .sketchShape(s)
        case .sketchPoint(_, let s, let i): .sketchPoint(shape: s, index: i)
        case .originPlane(let p): .referencePlane(p.rawValue)
        }
    }
}

extension FeatureKind {
    /// Bodies a body-level feature (combine, move, scale, mirror, pattern) operates on.
    var selectedBodies: [BodyRef] {
        switch self {
        case .combine(let c): [c.target] + c.tools
        case .move(let m): m.bodies
        case .scale(let s): s.bodies
        case .mirror(let m): m.bodies
        case .pattern(let p): p.objects == .bodies ? p.bodies : []
        default: []
        }
    }
}
