import FilletKernel
import Foundation
import simd

/// Plans and builds the braces of a ``Supports`` step. Keeps what it learned about the parts, so changing the
/// fins doesn't look at those again.
struct BraceEngine {
    /// Everything about a step that braces depend on.
    struct Request {
        var bodies: [EvaluatedBody]
        /// Per body, whether the step is about it.
        var targets: [Bool]
        /// What stands on the bed, as indices of `bodies`: with the fins under it, and as if there were none. As on a
        /// bed that moves, whatever the printer's does: so braces that someone asks for are the same on every printer.
        var standing: [StandingPart]
        var bare: [StandingPart]
        /// The printer's bed goes back and forth.
        var bedMoves: Bool
        var settings: SupportSettings
        /// The step picks faces.
        var isPicked: Bool
        var bedSize: SIMD2<Double>?
        var earlier: [UUID: SupportsReport]
        var textures: [BodyRef: [BodyTexture]]
        var map: OverhangMap
        /// With the step's fins.
        var plan: SupportPlan
        /// Per body, of its faces with a texture; empty when nothing has one.
        fileprivate var reliefs: [[Int: Relief]] = []
    }

    typealias Made = (frame: BraceFrame, solids: [SupportBuilder.Solid])
    private typealias Found = Result<BracePlanner.Plan, BracePlanner.Reason>

    /// Everything a survey depends on.
    private struct Sides: Hashable {
        var shapes: [ObjectIdentifier]
        var bodies: Set<Int>
        /// How high braces go.
        var reach: Double
        var reliefs: [[Int: Relief]]
    }

    /// Everything a frame depends on.
    private struct Key: Hashable {
        var sides: Sides
        var part: StandingPart
        var spacing: Double?
        var bedSize: SIMD2<Double>?
        var fins, others: [BraceObstacle]
    }

    /// Something it made for these shapes, which stay with it so their identifiers stay theirs.
    private struct Known<Value> {
        var value: Value
        var shapes: [Shape]
        /// The last round that asked for it.
        var round: Int
    }

    private var surveys: [Sides: Known<BraceSurvey>] = [:]
    private var frames: [Key: Known<Found>] = [:]
    private var round = 0

    /// How many rounds something is kept after its last use: a step back, a value tried twice. A survey holds on to
    /// the whole mesh, and every step of a drag makes a new one, so they go by rounds: however many parts a plate has,
    /// all of its own stay.
    private static let kept = 4

    /// What it holds on to now.
    var known: [ObjectIdentifier] { surveys.values.map { ObjectIdentifier($0.value) } }

    /// Plans and builds braces around every part that needs them, and says how each part stands. Whatever goes
    /// wrong with them, the fins stay: a part then has no braces, and the report says why.
    mutating func make(_ request: Request, with builder: inout SupportBuilder) -> (bracing: [SupportsReport.Bracing], frames: [Made]) {
        var bracing: [SupportsReport.Bracing] = [], frames: [Made] = [], request = request
        round += 1
        defer {
            surveys = surveys.filter { $0.value.round > round - Self.kept }
            self.frames = self.frames.filter { $0.value.round > round - Self.kept }
        }
        request.reliefs = Self.reliefs(request)
        let looked = request.standing.filter { part in part.bodies.contains { request.targets[$0] } }
        let asked = asked(looked, request), needy = asked.filter { bracedBefore($0, request) == nil }
        var others = looked.filter { !needy.contains($0) }
        for group in groups(needy, request) {
            let apart = Sharing(group, plans(for: group, request, besides: frames))
            var best = apart
            /// Whatever holds them all best: a frame for each, or one for all.
            func share(_ firm: [StandingPart] = []) {
                let one = StandingPart.together(group, with: firm), sharing = Sharing([one], plans(for: [one], request, besides: frames))
                if sharing.worth > best.worth { best = sharing }
            }
            if group.count > 1 { share() }
            // Still too little, like for a slim letter with firm ones close to it: those hold the frame too.
            var firm: [StandingPart] = []
            while best.worth < BraceForm.aim {
                let more = others.filter { other in !firm.contains(other) && (group + firm).contains { reaches($0, other, request) } }
                guard !more.isEmpty else { break }
                firm += more
                share(firm)
            }
            var made = build(best, with: &builder)
            if best.parts != apart.parts, made.contains(where: { $0.value == nil }) { (best, made) = (apart, build(apart, with: &builder)) }
            for (part, result) in zip(best.parts, made) {
                switch result {
                case .failure(let reason): bracing.append(about(part, .impossible(reason), request))
                case .success(let made):
                    bracing.append(about(part, .braced(braces(made, for: part, after: frames, request)), request))
                    frames.append((made.plan.frame, made.solids))
                    others.removeAll { $0.bodies.isSubset(of: part.bodies) }
                }
            }
        }
        for part in others { bracing.append(about(part, outcome(of: part, isAsked: asked.contains(part), request), request)) }
        // As the parts stand, whichever of them were done first.
        return (bracing.sorted { $0.alone.isWorse(than: $1.alone) }, frames)
    }

    // MARK: Who gets them

    /// The parts that get braces, unless an earlier step made them. `automatic` takes what is likely to tip. `on` takes
    /// everything that may, and what stands firmly only when nothing does: then someone knows more than this does, like
    /// that a thin stem sways.
    private func asked(_ parts: [StandingPart], _ request: Request) -> [StandingPart] {
        guard request.settings.braces == .on else { return request.bedMoves && !request.isPicked ? parts.filter(\.worst.isUnsafe) : [] }
        let shaky = parts.filter { $0.worst.risk > .none }
        return shaky.isEmpty ? parts : shaky
    }

    /// What there is to say of a part that gets none.
    private func outcome(of part: StandingPart, isAsked: Bool, _ request: Request) -> SupportsReport.Bracing.Outcome {
        guard isAsked || part.onBed(thatMoves: request.bedMoves).worst.isUnsafe else { return withoutFins(part, request) == nil ? .firm : .heldByFins }
        return bracedBefore(part, request).map { .bracedBefore(step: $0) } ?? (request.bedMoves ? .unasked : .stillBed)
    }

    /// The earlier step that braces a part already.
    private func bracedBefore(_ part: StandingPart, _ request: Request) -> UUID? {
        let bodies = part.bodies.map { request.bodies[$0].ref }
        return request.earlier.first { $0.value.bracing.contains { $0.braces != nil && !Set($0.bodies).isDisjoint(with: bodies) } }?.key
    }

    private func about(_ part: StandingPart, _ outcome: SupportsReport.Bracing.Outcome, _ request: Request) -> SupportsReport.Bracing {
        var bracing = SupportsReport.Bracing(bodies: part.bodies.sorted().map { request.bodies[$0].ref }, alone: part.onBed(thatMoves: request.bedMoves).worst, height: part.height, outcome: outcome)
        bracing.withoutFins = withoutFins(part, request)
        return bracing
    }

    /// How a part would stand without its fins, when it is those that keep it from being likely to tip.
    private func withoutFins(_ part: StandingPart, _ request: Request) -> Stance? {
        part.worst.risk < .likely ? part.likely(in: request.bare)?.onBed(thatMoves: request.bedMoves).worst : nil
    }

    private func braces(_ made: (plan: BracePlanner.Plan, solids: [SupportBuilder.Solid]), for part: StandingPart, after frames: [Made], _ request: Request) -> SupportsReport.Braces {
        var faces: [BodyRef: Set<Int>] = [:]
        for tooth in made.plan.frame.braces.flatMap(\.teeth) {
            let t = request.map.columns.triangles[Int(tooth.triangle)]
            faces[request.bodies[Int(t.body)].ref, default: []].insert(Int(t.face))
        }
        let first = request.plan.pieces.count + frames.reduce(0) { $0 + $1.solids.count }
        var braces = SupportsReport.Braces(made.plan, volume: made.solids.reduce(0) { $0 + $1.volume }, pieces: first..<first + made.solids.count, faces: faces)
        if !request.bedMoves { braces.hold = made.plan.frame.hold(part.onBed(thatMoves: false)) }
        braces.typedHeight = request.settings.braceHeight
        return braces
    }

    // MARK: Together

    /// The parts by the frame they get: ones whose own frames would run into each other are together.
    private mutating func groups(_ parts: [StandingPart], _ request: Request) -> [[StandingPart]] {
        guard parts.count > 1 else { return parts.map { [$0] } }
        // Each as if there were no other frames, a bit wider than it is, for the room between two. And as much as
        // one would like to have: a part between two others may have no room for any.
        let shadows = parts.map { part in
            let wanted = survey(of: part, request).wanted
            guard let plan = try? self.plan(part, request, besides: []).get() else { return [wanted] }
            return [wanted] + plan.frame.sides.flatMap { side in
                (side.rails.map { $0.corners(room: BraceForm.clearance / 2) } + side.braces.map { $0.obstacle(bed: 0).corners }).map(BraceSurvey.Shadow.init)
            }
        }
        var group = Array(parts.indices)
        for i in parts.indices {
            for j in parts.indices where j > i && group[i] != group[j] && shadows[i].contains(where: { a in shadows[j].contains { !$0.isApart(from: a) } }) {
                let (kept, gone) = (min(group[i], group[j]), max(group[i], group[j]))
                for k in group.indices where group[k] == gone { group[k] = kept }
            }
        }
        return Set(group).sorted().map { g in parts.indices.filter { group[$0] == g }.map { parts[$0] } }
    }

    /// Whether a frame around a part would want the room where another stands.
    private mutating func reaches(_ part: StandingPart, _ other: StandingPart, _ request: Request) -> Bool {
        let whole = other.stages.first(where: \.isWhole)!, (low, high) = (whole.low, whole.high)
        return !survey(of: part, request).wanted.isApart(from: BraceSurvey.Shadow([low, SIMD2(high.x, low.y), high, SIMD2(low.x, high.y)]))
    }

    /// Parts, some of which may share a frame, and what there is to make for each.
    private struct Sharing {
        var parts: [StandingPart]
        var plans: [Found]

        init(_ parts: [StandingPart], _ plans: [Found]) { (self.parts, self.plans) = (parts, plans) }

        /// The least of them all; nothing when one has none. Frames that stand around each other are half as good.
        var worth: Double {
            let outlines = plans.compactMap { $0.value?.frame.outline }, isNested = outlines.indices.contains { i in outlines[..<i].contains { !$0.isApart(from: outlines[i]) } }
            return plans.reduce(.infinity) { min($0, $1.value?.worth ?? 0) } / (isNested ? 2 : 1)
        }
    }

    /// A frame for each, one after another, so that they stay clear of each other.
    private mutating func plans(for parts: [StandingPart], _ request: Request, besides frames: [Made]) -> [Found] {
        var frames = frames
        return parts.map { part in
            let found = plan(part, request, besides: frames)
            if let plan = found.value { frames.append((plan.frame, [])) }
            return found
        }
    }

    // MARK: Making them

    private func build(_ sharing: Sharing, with builder: inout SupportBuilder) -> [Result<(plan: BracePlanner.Plan, solids: [SupportBuilder.Solid]), BracePlanner.Reason>] {
        sharing.plans.map { found in
            found.flatMap { plan in
                guard let solids = try? builder.build(plan.frame) else { return .failure(.failed) }
                return .success((plan, solids))
            }
        }
    }

    private mutating func plan(_ part: StandingPart, _ request: Request, besides made: [Made]) -> Found {
        let map = request.map, plan = request.plan
        func isUnder(_ overhang: Int) -> Bool { map.regions[plan.overhangs[overhang].region].parts.contains { part.bodies.contains($0.body) } }
        let key = Key(sides: sides(of: part, request), part: part, spacing: request.settings.braceSpacing, bedSize: request.bedSize,
                      fins: plan.obstacles(under: isUnder), others: plan.obstacles { !isUnder($0) } + made.flatMap(\.frame.obstacles))
        if let found = frames[key] {
            frames[key]!.round = round
            return found.value
        }
        let planner = BracePlanner(survey(of: part, request), of: part, spacing: key.spacing, bedSize: key.bedSize, fins: key.fins, others: key.others)
        let found = Found { () throws(BracePlanner.Reason) in try planner.plan() }
        frames[key] = Known(value: found, shapes: request.bodies.map(\.shape), round: round)
        return found
    }

    private func sides(of part: StandingPart, _ request: Request) -> Sides {
        Sides(shapes: request.bodies.map { ObjectIdentifier($0.shape) }, bodies: part.bodies,
              reach: min(request.settings.braceHeight ?? part.height * BraceForm.reach, part.height), reliefs: request.reliefs)
    }

    private mutating func survey(of part: StandingPart, _ request: Request) -> BraceSurvey {
        let key = sides(of: part, request)
        if let found = surveys[key] {
            surveys[key]!.round = round
            return found.value
        }
        let survey = BraceSurvey(columns: request.map.columns, isPart: request.bodies.indices.map(part.bodies.contains), reliefs: key.reliefs, reach: key.reach)
        surveys[key] = Known(value: survey, shapes: request.bodies.map(\.shape), round: round)
        return survey
    }

    private static func reliefs(_ request: Request) -> [[Int: Relief]] {
        guard !request.textures.isEmpty else { return [] }
        return request.bodies.map { body in
            (request.textures[body.ref] ?? []).reduce(into: [:]) { faces, texture in
                guard let relief = TextureCatalog.make(texture.pattern, texture.values).map({ Relief($0) }) else { return }
                for face in TextureEngine.faces(of: texture, on: body.shape) { faces[face] = .max(faces[face] ?? Relief(), relief) }
            }
        }
    }
}

private extension Result {
    var value: Success? { try? get() }
}
