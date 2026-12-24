import FilletKernel
import Foundation
import simd

/// A part of a print that stands on the bed by itself: bodies that touch or overlap are one.
///
/// Found by following the print from the bed up, layer by layer, as PrusaSlicer does. The legs of an arch
/// stand loose until they meet at the top, so each of them is judged by its own foot, and an arch that
/// stands firmly once it is finished can still fall over halfway.
public struct StandingPart: Hashable, Sendable {
    /// Its bodies, as indices of the meshes it was found in.
    public var bodies: Set<Int>
    /// It as a whole and every loose piece it grows together from: what is most likely to fall first, and of
    /// those the least firm.
    public var stances: [Stance]
    /// The same in the same order, for working out what braces do for them.
    var stages: [Stage]

    /// The worst moment of its print.
    public var worst: Stance { stances[0] }
    /// The least it holds at any moment, however low it is by then.
    var hold: Double { stances.reduce(.infinity) { min($0, $1.hold) } }
    /// Its height above the bed, in mm.
    public var height: Double

    /// A piece as long as it stands by itself.
    struct Stage: Hashable, Sendable {
        /// At its highest, just before it meets another piece or is finished: nothing tips it harder.
        var standing: Standing
        /// Around it, seen from above.
        var low, high: SIMD2<Double>
        /// All of the part it belongs to, and not one of several that share a frame.
        var isWhole: Bool
        /// One of several that share a frame: it gets braces however firmly it stands.
        var needsBraces = false
        /// It is only there to hold the frame together: how firmly it stands itself isn't the frame's concern.
        var isFirm = false

        /// Whether a point on the part is on this piece.
        func has(_ p: SIMD3<Double>) -> Bool {
            isWhole || p.z <= standing.height && all(SIMD2(p: p) .>= low - 1) && all(SIMD2(p: p) .<= high + 1)
        }
    }

    /// Parts that share one frame, as one: each of them is a piece of it, which braces have to reach. The `firm` ones
    /// come last: they are there to hold the frame together.
    static func together(_ parts: [StandingPart], with firm: [StandingPart] = []) -> StandingPart {
        // And all of them as a whole: the frame holds them while they all shake at once.
        var whole = parts[0].stages.first(where: \.isWhole)!
        for stage in (parts.dropFirst() + firm).flatMap(\.stages) where stage.isWhole {
            whole.standing += stage.standing
            (whole.low, whole.high) = (simd_min(whole.low, stage.low), simd_max(whole.high, stage.high))
        }
        let all = [(parts[0].worst, whole)] + (parts + firm).enumerated().flatMap { i, part in
            zip(part.stances, part.stages).map { stance, stage in
                (stance, Stage(standing: stage.standing, low: stage.low, high: stage.high, isWhole: false, needsBraces: stage.isWhole, isFirm: i >= parts.count))
            }
        }
        // The parts come in the order of how badly they stand, so the first one's worst is that of all.
        return StandingPart(bodies: (parts + firm).reduce(into: []) { $0.formUnion($1.bodies) }, stances: all.map(\.0), stages: all.map(\.1),
                            height: parts.reduce(0) { max($0, $1.height) })
    }

    /// The part among `bare`, how things stand without fins, that is likely to tip and makes up this one.
    func likely(in bare: [StandingPart]) -> StandingPart? { bare.first { $0.worst.risk == .likely && $0.bodies.isSubset(of: bodies) } }

    /// These parts on their fins, with a mark on those that only stand because of fins that hold too little.
    static func judged(_ parts: [StandingPart], without bare: [StandingPart]) -> [StandingPart] {
        parts.map { part in
            guard part.hold < Stance.enoughOnFins, part.likely(in: bare) != nil else { return part }
            var part = part
            part.stances[0].needsFins = true
            return part
        }
    }

    /// How it stands on this printer's bed. Parts are followed, and their braces planned, as if every bed moves back and
    /// forth. One that stays still shakes nothing, and what would fall on the other only may.
    func onBed(thatMoves moves: Bool) -> StandingPart {
        guard !moves else { return self }
        var part = self
        for i in stages.indices { part.stages[i].standing.shaking = 0 }
        for i in stances.indices { (part.stances[i].hold, part.stances[i].shaken) = (stances[i].calm, stances[i].risk) }
        if part.hold >= Stance.enoughOnFins { for i in stances.indices { part.stances[i].needsFins = false } }
        // Something light may hold less now than something heavy, which was shaken harder.
        let order = part.stances.indices.sorted { part.stances[$0].isWorse(than: part.stances[$1]) }
        (part.stances, part.stages) = (order.map { part.stances[$0] }, order.map { part.stages[$0] })
        return part
    }

    /// Fins that come off together, as the parts on them see it.
    struct Prop: Hashable, Sendable {
        /// The fins and what they stand on the bed with. Ones that only stand on a part hold nothing up.
        var standing: Standing
        /// Where their teeth touch a part, above them or below.
        var teeth: [SIMD3<Double>]
    }

    /// The parts of a print, in the same order. What starts in the air belongs to what it meets later on.
    /// - Parameter props: fins that are printed along. From the height of the first tooth that touches it a part
    ///   stands on their feet too; until then it has to stand by itself.
    static func parts(of meshes: [Mesh], on props: [Prop] = []) -> [StandingPart] {
        guard var sweep = PrintSweep(meshes, on: props) else { return [] }
        return sweep.run().sorted { $0.worst.isWorse(than: $1.worst) }
    }
}

/// Follows a print from the bed up: cuts it into levels, those into rows, and joins the stretches of a row
/// that are solid with the ones beside and below them.
private struct PrintSweep {
    /// Where a row passes a surface, in the order of the rows.
    struct Crossing { var row: Int32; var body: Int32; var enters: Bool; var x: Double }

    struct Stretch { var from, to: Double; var body: Int32; var piece = -1 }

    /// What hangs together so far.
    struct Piece {
        var footprint = Footprint()
        /// Something of a part is on the bed. What only stands on fins is as firm as those, which are judged when
        /// they are planned.
        var stands = false
        /// Of how many pieces that stood by themselves it is made.
        var legs = 0
        /// In kg, and that × position.
        var mass = 0.0
        var first = SIMD3<Double>.zero
        var low = SIMD2<Double>(repeating: .infinity), high = SIMD2<Double>(repeating: -.infinity)
        var bodies: Set<Int> = []
        /// The worst since it last met another piece that stands on the bed.
        var worst: Stance?
        /// The pieces it grew from.
        var before: [(stance: Stance, stage: StandingPart.Stage, legs: Int)] = []
        /// Added to `bodies` last, so the next of the same body needn't look.
        var lastBody: Int32 = -1
        /// How high it is printed so far.
        var top = 0.0
    }

    /// Height of a level: a coarser look at how pieces grow gives the same numbers.
    private static let levelHeight = 1.0
    /// The bed's first level is cut here, in the middle of the first layer.
    private static let firstCut = 0.1
    /// Skin a slicer lays along every surface (two walls of 0.42 mm), and how full it prints the rest.
    private static let skin = 0.87, infill = 0.15

    private let levels: [[Crossing]]
    private let level: Double
    private let height: Double
    /// Where a tooth of a fin touches a part, by the first level above it. A prop's piece has its number.
    private var teeth: [[(row: Int, x: Double, prop: Int)]]
    /// Rows run along x, or along y when that is the longer side.
    private let isTurned: Bool
    private let origin: Double
    private let rowHeight: Double
    private let rowCount: Int
    /// Where a part's surface touches the bed, once per row and millimetre.
    private let bedded: Set<SIMD2<Int32>>
    /// Per body the mass of a cubic millimetre, infill and all, in kg.
    private let densities: [Double]

    private var pieces: [Piece] = []
    private var parent: [Int] = []

    init?(_ meshes: [Mesh], on props: [StandingPart.Prop]) {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for p in meshes.lazy.flatMap(\.positions) { low = simd_min(low, p); high = simd_max(high, p) }
        guard high.z > low.z, high.x > low.x, high.y > low.y else { return nil }
        let turned = high.y - low.y > high.x - low.x, across = turned ? 0 : 1, along = 1 - across
        let bed = Double(low.z), size = Double(high.z) - bed
        let count = max(1, Int((size / Self.levelHeight).rounded(.up))), step = size / Double(count)
        let origin = Double(low[across]), width = Double(high[across]) - origin
        // From edge to edge: a thin wall is a few rows.
        let rowCount = min(max(Int((width / 0.1).rounded(.up)), 1), 600), rowHeight = width / Double(rowCount)
        var levels = [[Crossing]](repeating: [], count: count)
        var densities: [Double] = [], bedded: Set<SIMD2<Int32>> = []
        for (body, mesh) in meshes.enumerated() {
            var volume = 0.0, surface = 0.0
            for t in 0..<mesh.triangleCount {
                func corner(_ k: Int) -> SIMD3<Double> { SIMD3<Double>(mesh.positions[Int(mesh.indices[3 * t + k])]) - SIMD3(0, 0, bed) }
                let p = corner(0), q = corner(1), r = corner(2), normal = simd_cross(q - p, r - p)
                volume += simd_dot(p, simd_cross(q, r)) / 6
                surface += simd_length(normal) / 2
                let bottom = min(p.z, q.z, r.z), top = max(p.z, q.z, r.z)
                if bottom < 0.05 {
                    for v in [p, q, r] where v.z < 0.05 {
                        bedded.insert(SIMD2(Int32(min(max(Int((v[across] - origin) / rowHeight), 0), rowCount - 1)), Int32(v[along].rounded())))
                    }
                }
                guard normal[along] != 0, bottom < top else { continue }
                for i in max(0, Int(bottom / step - 0.5))...min(count - 1, Int(top / step) + 1) {
                    let z = i == 0 ? min(Self.firstCut, step / 2) : (Double(i) + 0.5) * step
                    guard bottom <= z, top > z else { continue }
                    // Two of its three sides pass the cut.
                    let ends = (Self.cut(p, q, at: z), Self.cut(q, r, at: z), Self.cut(r, p, at: z))
                    guard var a = ends.0 ?? ends.1, var b = ends.2 ?? ends.1, a[across] != b[across] else { continue }
                    if a[across] > b[across] { swap(&a, &b) }
                    let slope = (b[along] - a[along]) / (b[across] - a[across])
                    // From the middle of a row up to, not including, the other end.
                    let first = Int(((a[across] - origin) / rowHeight - 0.5).rounded(.up)), end = Int(((b[across] - origin) / rowHeight - 0.5).rounded(.up))
                    for r in max(first, 0)..<max(min(end, rowCount), max(first, 0)) {
                        let y = origin + (Double(r) + 0.5) * rowHeight
                        levels[i].append(Crossing(row: Int32(r), body: Int32(body), enters: normal[along] < 0, x: a[along] + (y - a[across]) * slope))
                    }
                }
            }
            volume = max(abs(volume), 1e-12)
            let shell = min(volume, surface * Self.skin)
            densities.append(Material.pla.density * 1e-6 * (shell + Self.infill * (volume - shell)) / volume)
        }
        self.densities = densities
        self.bedded = bedded
        (self.levels, level, height) = (levels, step, size)
        (isTurned, self.origin, self.rowHeight, self.rowCount) = (turned, origin, rowHeight, rowCount)
        teeth = Array(repeating: [], count: count)
        for prop in props where prop.standing.footprint.area > 0 {
            for tooth in prop.teeth {
                let i = min(max(Int(((tooth.z - bed) / step - 0.5).rounded(.up)), 0), count - 1), row = Int((tooth[across] - origin) / rowHeight)
                teeth[i].append((min(max(row, 0), rowCount - 1), tooth[along], pieces.count))
            }
            parent.append(pieces.count)
            pieces.append(Piece(footprint: prop.standing.footprint, mass: prop.standing.mass, first: prop.standing.center * prop.standing.mass))
        }
    }

    /// Where a side of a triangle passes a height. Both triangles at it get exactly the same point.
    private static func cut(_ a: SIMD3<Double>, _ b: SIMD3<Double>, at z: Double) -> SIMD3<Double>? {
        guard (a.z > z) != (b.z > z) else { return nil }
        let (a, b) = (a.x, a.y, a.z) < (b.x, b.y, b.z) ? (a, b) : (b, a)
        return a + (b - a) * ((z - a.z) / (b.z - a.z))
    }

    mutating func run() -> [StandingPart] {
        // The stretches of the level below, and per row where they start.
        var below: [Stretch] = [], belowStarts = [Int](repeating: 0, count: rowCount + 1)
        for (i, crossings) in levels.enumerated() {
            let sorted = Self.byRow(crossings, rowCount)
            var now: [Stretch] = [], starts = [Int](repeating: 0, count: rowCount + 1)
            now.reserveCapacity(below.count)
            var k = 0
            for r in 0..<rowCount {
                starts[r] = now.count
                let first = k
                var depth = 0, from = 0.0, body: Int32 = 0
                while k < sorted.count, sorted[k].row == r {
                    let c = sorted[k]
                    k += 1
                    if c.enters {
                        if depth == 0 { (from, body) = (c.x, c.body) }
                        depth += 1
                    } else if depth > 0 {
                        depth -= 1
                        guard depth == 0, c.x > from else { continue }
                        // Bodies side by side are one.
                        if now.count > starts[r], from - now[now.count - 1].to < SolidColumns.touching { now[now.count - 1].to = c.x } else {
                            now.append(Stretch(from: from, to: c.x, body: body))
                        }
                    }
                }
                let beside = r > 0 ? starts[r - 1]..<starts[r] : 0..<0
                for s in starts[r]..<now.count {
                    for other in beside where now[other].from < now[s].to && now[other].to > now[s].from { now[s].piece = join(now[s].piece, now[other].piece, at: i) }
                    for other in belowStarts[r]..<belowStarts[r + 1] where below[other].from < now[s].to && below[other].to > now[s].from {
                        now[s].piece = join(now[s].piece, below[other].piece, at: i)
                    }
                    if now[s].piece < 0 {
                        now[s].piece = pieces.count
                        parent.append(pieces.count)
                        pieces.append(Piece())
                    }
                    add(now[s], row: r, level: i)
                }
                for c in sorted[first..<k] where c.enters { note(c, now[starts[r]...]) }
            }
            starts[rowCount] = now.count
            for tooth in teeth[i] {
                // A part above the tooth is in this level, one below it in the last.
                func piece(_ level: [Stretch], _ starts: [Int]) -> Int? {
                    level[starts[tooth.row]..<starts[tooth.row + 1]].first { $0.from <= tooth.x && $0.to >= tooth.x }?.piece
                }
                if let piece = piece(now, starts) ?? piece(below, belowStarts) { _ = join(piece, tooth.prop, at: i) }
            }
            if i == 1 { standOnPoints(now, starts) }
            var present: [Int] = []
            for s in now.indices {
                now[s].piece = root(now[s].piece)
                if !present.contains(now[s].piece) { present.append(now[s].piece) }
            }
            let top = Double(i + 1) * level
            for p in present { pieces[p].top = top }
            if top >= min(Stance.lowest, height) - 1e-9 {
                for p in present where pieces[p].stands {
                    pieces[p].footprint.tidy()
                    let stance = stance(of: p, at: top)
                    // By what it means too: what stands on a point holds as little when it is still low.
                    if pieces[p].worst.map(stance.isWorse) ?? true { pieces[p].worst = stance }
                }
            }
            (below, belowStarts) = (now, starts)
        }
        return pieces.indices.filter { parent[$0] == $0 && pieces[$0].stands }.map { p in
            // A part lower than what is judged is as firm as it is then.
            let piece = pieces[p], worst = piece.worst ?? stance(of: p, at: piece.top)
            let whole = StandingPart.Stage(standing: standing(p, at: piece.top), low: piece.low, high: piece.high, isWhole: true)
            let all = (piece.before + [(worst, whole, piece.legs)]).sorted { $0.stance.isWorse(than: $1.stance) }
            let stances = all.map { one in
                var stance = one.stance
                stance.isLeg = one.legs < piece.legs
                return stance
            }
            return StandingPart(bodies: piece.bodies, stances: stances, stages: all.map(\.stage), height: piece.top)
        }
    }

    /// A point or a sharp edge on the bed is too small for the first cut, but it is what a part stands on.
    private mutating func standOnPoints(_ level: [Stretch], _ starts: [Int]) {
        let points = bedded.sorted { ($0.x, $0.y) < ($1.x, $1.y) }.compactMap { b -> (piece: Int, foot: Footprint)? in
            let row = Int(b.x), x = Double(b.y), y = origin + (Double(row) + 0.5) * rowHeight
            guard let s = level[starts[row]..<starts[row + 1]].first(where: { $0.from <= x + 1 && $0.to >= x - 1 }), !pieces[root(s.piece)].stands else { return nil }
            let line = isTurned ? FinLine(along: SIMD2(0, 1), offset: -y) : FinLine(along: SIMD2(1, 0), offset: y)
            return (root(s.piece), Footprint(along: line, from: x - 0.01, to: x + 0.01, width: 0.02))
        }
        for (p, foot) in points {
            pieces[p].footprint += foot
            (pieces[p].stands, pieces[p].legs) = (true, 1)
        }
    }

    // MARK: Pieces

    private mutating func root(_ i: Int) -> Int {
        var i = i
        while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
        return i
    }

    /// Makes two pieces one; −1 is none yet.
    private mutating func join(_ a: Int, _ b: Int, at level: Int) -> Int {
        guard a >= 0 else { return root(b) }
        let a = root(a), b = root(b)
        guard a != b else { return a }
        let (kept, gone) = a < b ? (a, b) : (b, a)
        let top = Double(level) * self.level
        // Both stood by themselves up to here.
        if pieces[kept].footprint.area > 0, pieces[gone].footprint.area > 0 {
            for p in [kept, gone] {
                guard var stance = pieces[p].worst else { continue }
                pieces[p].footprint.tidy()
                stance.looseUntil = top
                let stage = StandingPart.Stage(standing: standing(p, at: top), low: pieces[p].low, high: pieces[p].high, isWhole: false)
                pieces[p].before.append((stance, stage, pieces[p].legs))
                pieces[p].worst = nil
            }
        }
        let other = pieces[gone]
        pieces[gone] = Piece()
        parent[gone] = kept
        pieces[kept].footprint += other.footprint
        pieces[kept].stands = pieces[kept].stands || other.stands
        // On the bed itself rows of the same foot find each other.
        pieces[kept].legs = level == 0 ? max(pieces[kept].legs, other.legs) : pieces[kept].legs + other.legs
        pieces[kept].mass += other.mass
        pieces[kept].first += other.first
        pieces[kept].low = simd_min(pieces[kept].low, other.low)
        pieces[kept].high = simd_max(pieces[kept].high, other.high)
        pieces[kept].bodies.formUnion(other.bodies)
        pieces[kept].before += other.before
        if pieces[kept].worst == nil { pieces[kept].worst = other.worst }
        return kept
    }

    private mutating func add(_ s: Stretch, row: Int, level i: Int) {
        let y = origin + (Double(row) + 0.5) * rowHeight, x = (s.from + s.to) / 2, mass = (s.to - s.from) * rowHeight * level * densities[Int(s.body)]
        let low = SIMD2(s.from, y - rowHeight / 2), high = SIMD2(s.to, y + rowHeight / 2)
        pieces[s.piece].mass += mass
        pieces[s.piece].first += mass * SIMD3(isTurned ? y : x, isTurned ? x : y, (Double(i) + 0.5) * level)
        pieces[s.piece].low = simd_min(pieces[s.piece].low, isTurned ? SIMD2(low.y, low.x) : low)
        pieces[s.piece].high = simd_max(pieces[s.piece].high, isTurned ? SIMD2(high.y, high.x) : high)
        guard i == 0 else { return }
        (pieces[s.piece].stands, pieces[s.piece].legs) = (true, 1)
        let line = isTurned ? FinLine(along: SIMD2(0, 1), offset: -y) : FinLine(along: SIMD2(1, 0), offset: y)
        pieces[s.piece].footprint += Footprint(along: line, from: s.from, to: s.to, width: rowHeight)
    }

    /// Remembers which body the row passes into.
    private mutating func note(_ c: Crossing, _ row: ArraySlice<Stretch>) {
        guard let s = row.first(where: { $0.from <= c.x && $0.to >= c.x }) else { return }
        let p = root(s.piece)
        guard pieces[p].lastBody != c.body else { return }
        pieces[p].bodies.insert(Int(c.body))
        pieces[p].lastBody = c.body
    }

    private func standing(_ p: Int, at top: Double) -> Standing {
        Standing(footprint: pieces[p].footprint, mass: pieces[p].mass, center: pieces[p].first / max(pieces[p].mass, 1e-12), height: top)
    }

    private func stance(of p: Int, at top: Double) -> Stance {
        let standing = standing(p, at: top), (hold, way) = standing.weakest
        return Stance(hold: hold, height: top, direction: (atan2(way.y, way.x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360),
                      contact: pieces[p].footprint.area, middle: pieces[p].footprint.middle, calm: standing.calm.weakest.hold)
    }

    /// Sorted by row, then along it. Counting the rows is several times faster than comparing them.
    private static func byRow(_ crossings: [Crossing], _ rows: Int) -> [Crossing] {
        guard var last = crossings.first else { return [] }
        var starts = [Int](repeating: 0, count: rows + 1)
        for c in crossings { starts[Int(c.row) + 1] += 1 }
        for r in 0..<rows { starts[r + 1] += starts[r] }
        var fill = starts, sorted = [Crossing](repeating: last, count: crossings.count)
        for c in crossings {
            // Into its row, past what lies further along. Going in before coming out where bodies touch.
            var i = fill[Int(c.row)]
            fill[Int(c.row)] += 1
            while i > starts[Int(c.row)] {
                last = sorted[i - 1]
                guard last.x > c.x || (last.x == c.x && c.enters && !last.enters) else { break }
                sorted[i] = last
                i -= 1
            }
            sorted[i] = c
        }
        return sorted
    }
}
