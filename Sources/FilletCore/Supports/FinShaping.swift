import Foundation
import simd

/// Fits fins into the room along a line.
extension SupportPlanner {
    /// The fins along one line under an overhang: one for every stretch with room. With `near`, only
    /// as long as it takes to stand there. A strip too narrow for a fin across it gets one that sticks
    /// out, or comes back as a stub with `leavesStubs`.
    func fins(_ r: Int, _ line: FinLine, within range: ClosedRange<Double> = -Double.infinity...Double.infinity, around others: [FinDraft],
              near: Double? = nil, leavesStubs: Bool = false) -> (fins: [FinDraft], stubs: [Stub]) {
        // Room beside the overhang for a short fin to go on into.
        let margin = max(shortest(for: map.columns.high.z - map.bed), Self.longestStand) + 1
        let blocks = others.flatMap { blocks($0, line) }
        var found: (fins: [FinDraft], stubs: [Stub]) = ([], [])
        for stretch in map.stretches(under: r, along: line, halfWidth: settings.thickness / 2, apart: 2 * margin) {
            let from = max(max(stretch.lowerBound, near.map { $0 - 2 * margin } ?? -.infinity) - margin, range.lowerBound)
            let to = min(min(stretch.upperBound, near.map { $0 + 2 * margin } ?? .infinity) + margin, range.upperBound)
            guard from < to else { continue }
            let section = sections.section(line, from: from, to: to, region: r, map: map, settings: settings, blocks: blocks)
            let more = fins(r, line, cells: section.cells, near: near, leavesStubs: leavesStubs)
            found.fins += more.fins
            found.stubs += more.stubs
        }
        return found
    }

    /// No fin is made longer than this for standing on toes.
    private static let longestStand = 8.0

    /// The least length for a fin this high: shorter ones fall over lengthwise, whatever is beside them.
    private func shortest(for height: Double) -> Double {
        max(4, 1.1 * height * cbrt(4 * Self.leastStiffness / (Self.modulus * settings.thickness)))
    }

    private func fins(_ r: Int, _ line: FinLine, cells: [FinSection.Cell], near: Double?, leavesStubs: Bool)
        -> (fins: [FinDraft], stubs: [Stub])
    {
        let region = map.regions[r]

        // Stretches under the overhang that hang together.
        struct Run { var first, last: Int; var pieces: [FinPiece] }
        var runs: [Run] = []
        for (i, cell) in cells.enumerated() {
            guard let a = cell.start.wanted, let b = cell.end.wanted else { continue }
            let piece = piece(cell, cell.start.rooms[a], cell.end.rooms[b], isWanted: true)
            guard piece.isPassable else { continue }
            if let last = runs.indices.last, runs[last].last == i - 1, joins(runs[last].pieces[runs[last].pieces.count - 1], piece) {
                runs[last].last = i
                runs[last].pieces.append(piece)
            } else {
                runs.append(Run(first: i, last: i, pieces: [piece]))
            }
        }
        // A small hole in the overhang doesn't break the fin.
        var k = 0
        while k + 1 < runs.count {
            let a = runs[k], b = runs[k + 1], end = a.pieces[a.pieces.count - 1]
            var between: [FinPiece] = []
            var last = end
            let top = min(end.high.y, b.pieces[0].high.x)
            if cells[b.first].start.s - end.to < Self.smallHole {
                for i in a.last + 1..<b.first {
                    guard let next = follow(cells[i], from: last, forward: true, top: top) else { break }
                    between.append(next)
                    last = next
                }
            }
            if between.count == b.first - a.last - 1, !between.isEmpty, joins(last, b.pieces[0]) {
                runs[k] = Run(first: a.first, last: b.last, pieces: a.pieces + between + b.pieces)
                runs.remove(at: k + 1)
            } else {
                k += 1
            }
        }

        let islands = region.islands.compactMap { p -> Double? in
            abs(simd_dot(SIMD2(p: p), line.across) - line.offset) <= settings.thickness / 2 ? simd_dot(SIMD2(p: p), line.along) : nil
        }
        var result: [FinDraft] = [], stubs: [Stub] = []
        for (k, var run) in runs.enumerated() {
            // Keeps off the fin before it on this line, which may have been lengthened, and the next one.
            let earliest = result.last.map { $0.to + settings.sideGap } ?? -.infinity
            let latest = k + 1 < runs.count ? runs[k + 1].pieces[0].from - settings.sideGap : .infinity
            Self.trim(&run.pieces, from: earliest, to: latest)
            guard !run.pieces.isEmpty else { continue }
            let start = run.pieces[0].from, end = run.pieces[run.pieces.count - 1].to
            let below = islands.filter { $0 >= start && $0 <= end }
            if let near, near < start - 3 || near > end + 3 { continue }
            // Nowhere far enough from what holds the overhang: a lip, or the end of a bridge.
            if below.isEmpty, near == nil, reach(line, start, end, run.pieces) < Self.lip { continue }

            // A short fin topples: it goes on beside the overhang.
            var draft = FinDraft(region: r, line: line, pieces: run.pieces, teeth: [], toes: [])
            // Longer still on toes, which hold it by a point at each end.
            let height = draft.top - draft.bottom, isOnBed = run.pieces.contains { min($0.low.x, $0.low.y) <= map.bed }
            let length = isOnBed ? shortest(for: height) : max(shortest(for: height), min(height / 5, Self.longestStand))
            var isHeldAtStart = map.isHeld(at: line.point(start - 0.05), z: run.pieces[0].roof.x, outward: -line.along)
            var isHeldAtEnd = map.isHeld(at: line.point(end + 0.05), z: run.pieces[run.pieces.count - 1].roof.y, outward: line.along)
            if let near, end - start > length * 1.5 {
                // Only the bit by the point it is for.
                let a = min(max(near - length / 2, start), end - length), b = a + length
                isHeldAtStart = isHeldAtStart || a > start
                isHeldAtEnd = isHeldAtEnd || b < end
                Self.trim(&run.pieces, from: a, to: b)
            } else if end - start < length {
                if leavesStubs, below.isEmpty, end - start < length / 2, length - (end - start) > 3, isHeldAtStart != isHeldAtEnd {
                    stubs.append(Stub(line: line, open: isHeldAtStart ? end : start, held: isHeldAtStart ? start : end))
                    continue
                }
                lengthen(&run.pieces, first: run.first, last: run.last, cells, to: length, within: earliest...latest)
            }
            draft.pieces = run.pieces
            result += leavingPieces(of: draft, isHeldAtStart: isHeldAtStart, isHeldAtEnd: isHeldAtEnd, islands: below)
        }
        return (result, stubs)
    }

    /// A fin with its teeth and toes; or in two or more, end to end, when the whole can't come out of
    /// the part and shorter ones can, like under the rim of a tray.
    private func leavingPieces(of plain: FinDraft, isHeldAtStart: Bool, isHeldAtEnd: Bool, islands: [Double]) -> [FinDraft] {
        func part(_ k: Int, of n: Int) -> FinDraft? {
            var d = plain
            let length = (plain.to - plain.from + settings.sideGap) / Double(n), from = plain.from + length * Double(k)
            Self.trim(&d.pieces, from: from, to: k + 1 < n ? from + length - settings.sideGap : plain.to)
            guard !d.pieces.isEmpty else { return nil }
            d.teeth = topTeeth(d, isHeldAtStart: isHeldAtStart || k > 0, isHeldAtEnd: isHeldAtEnd || k + 1 < n,
                               islands: islands.filter { $0 > d.from && $0 < d.to })
            d.toes = toes(d)
            standOnToes(&d)
            let standsOnBed = d.pieces.contains { $0.low.x == map.bed && $0.to - $0.from > 1e-3 }
            return d.teeth.isEmpty || (!standsOnBed && d.toes.isEmpty) ? nil : d
        }
        guard let whole = part(0, of: 1) else { return [] }
        let most = Int((whole.to - whole.from) / Self.shortestPart)
        guard most > 1, isStuck(whole), let smallest = part(0, of: most), !isStuck(smallest) else { return [whole] }
        for n in 2...most {
            let parts = (0..<n).compactMap { part($0, of: n) }
            if parts.count == n, !parts.contains(where: isStuck) { return parts }
        }
        return [whole]
    }

    /// No fin is cut in parts shorter than this to get it out.
    private static let shortestPart = 8.0

    func piece(_ cell: FinSection.Cell, _ a: FinSection.Room, _ b: FinSection.Room, isWanted: Bool) -> FinPiece {
        func top(_ room: FinSection.Room, _ cap: Double?) -> Double { min(room.high, cap.map { $0 - settings.gap } ?? .infinity) }
        return FinPiece(from: cell.start.s, to: cell.end.s, low: SIMD2(a.low, b.low), high: SIMD2(top(a, cell.start.cap), top(b, cell.end.cap)),
                     floor: SIMD2(a.floor, b.floor), roof: SIMD2(a.roof, b.roof), isWanted: isWanted,
                     isLevel: isWanted && max(cell.start.tilt, cell.end.tilt) <= Self.toothSlope)
    }

    /// Whether a fin can go on from `a` into `b`.
    func joins(_ a: FinPiece, _ b: FinPiece) -> Bool {
        min(a.high.y, b.high.x) - max(a.low.y, b.low.x) >= Self.minimumHeight
    }

    /// The fin going on from `last` into a cell that isn't under the overhang, no higher than `top`.
    func follow(_ cell: FinSection.Cell, from last: FinPiece, forward: Bool, top: Double) -> FinPiece? {
        let near = forward ? cell.start : cell.end, far = forward ? cell.end : cell.start
        let low = forward ? last.low.y : last.low.x
        func room(_ place: FinSection.Place, _ low: Double) -> FinSection.Room? {
            place.rooms.filter { min($0.high, top) - max($0.low, low) >= Self.minimumHeight }
                .max { min($0.high, top) - max($0.low, low) < min($1.high, top) - max($1.low, low) }
        }
        guard let a = room(near, low), let b = room(far, a.low) else { return nil }
        var piece = piece(cell, forward ? a : b, forward ? b : a, isWanted: false)
        piece.high = simd_min(piece.high, SIMD2(repeating: top))
        return piece.isPassable ? piece : nil
    }

    func follow(_ cells: [FinSection.Cell], _ i: Int, from last: FinPiece, forward: Bool, top: Double) -> FinPiece? {
        cells.indices.contains(i) ? follow(cells[i], from: last, forward: forward, top: top) : nil
    }

    /// Leaves out what is before `from` and after `to`.
    static func trim(_ pieces: inout [FinPiece], from: Double, to: Double) {
        pieces.removeAll { $0.to <= from + 1e-6 || $0.from >= to - 1e-6 }
        guard !pieces.isEmpty else { return }
        if pieces[0].from < from { pieces[0].cut(from: from, to: pieces[0].to) }
        let last = pieces.count - 1
        if pieces[last].to > to { pieces[last].cut(from: pieces[last].from, to: to) }
    }

    /// Makes a fin `length` long, half at each end where both have room, its top level there.
    func lengthen(_ pieces: inout [FinPiece], first: Int, last: Int, _ cells: [FinSection.Cell], to length: Double,
                          within range: ClosedRange<Double>) {
        func grow(_ forward: Bool, by amount: Double) -> [FinPiece] {
            var added: [FinPiece] = []
            var from = forward ? pieces[pieces.count - 1] : pieces[0]
            let top = forward ? from.high.y : from.high.x
            var i = forward ? last + 1 : first - 1
            var left = min(amount, max(0, forward ? range.upperBound - from.to : from.from - range.lowerBound))
            while left > 1e-6, var next = follow(cells, i, from: from, forward: forward, top: top) {
                let size = next.to - next.from
                if size > left { next.cut(from: forward ? next.from : next.to - left, to: forward ? next.from + left : next.to) }
                left -= min(size, left)
                added.append(next)
                from = next
                i += forward ? 1 : -1
            }
            return added
        }
        let missing = length - (pieces[pieces.count - 1].to - pieces[0].from)
        func total(_ p: [FinPiece]) -> Double { p.reduce(0) { $0 + $1.to - $1.from } }
        let after = total(grow(true, by: missing)), before = total(grow(false, by: missing))
        // As even as the room allows.
        let forward = min(after, max(missing / 2, missing - before))
        let ahead = grow(true, by: forward), behind = grow(false, by: missing - total(ahead))
        pieces = behind.reversed() + pieces + ahead
    }

    /// The farthest a stretch of a line is from an edge that holds the overhang.
    func reach(_ line: FinLine, _ from: Double, _ to: Double, _ pieces: [FinPiece]) -> Double {
        var farthest = 0.0
        let n = max(1, Int((to - from) / map.cell))
        for i in 0...n {
            let s = from + (to - from) * Double(i) / Double(n)
            guard let p = pieces.first(where: { $0.from <= s && $0.to >= s }), p.isWanted,
                  let node = map.node(at: line.point(s), z: p.at(s, p.roof))
            else { continue }
            farthest = max(farthest, map.nodes[node].reach)
        }
        return farthest
    }

    /// Another fin and its ribs as things in the way along `line`.
    func blocks(_ d: FinDraft, _ line: FinLine) -> [FinSection.Block] {
        ([d] + d.ribs).compactMap { block($0, line) }
    }

    /// A plate as something in the way along `line`: where it comes within the side gap.
    private func block(_ d: FinDraft, _ line: FinLine) -> FinSection.Block? {
        let half = settings.thickness / 2, side = settings.sideGap
        var points = [(d.from - side, -1.0), (d.to + side, -1.0), (d.to + side, 1.0), (d.from - side, 1.0)].map { s, t in
            let p = d.line.point(s) + d.line.across * t * (half + side)
            return SIMD2(simd_dot(p, line.along), simd_dot(p, line.across) - line.offset)
        }
        for sign in [1.0, -1.0] {
            var kept: [SIMD2<Double>] = []
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count], da = half - sign * a.y, db = half - sign * b.y
                if da >= 0 { kept.append(a) }
                if (da > 0 && db < 0) || (da < 0 && db > 0) { kept.append(a + (b - a) * (da / (da - db))) }
            }
            points = kept
            if points.isEmpty { return nil }
        }
        let from = points.reduce(.infinity) { min($0, $1.x) }, to = points.reduce(-.infinity) { max($0, $1.x) }
        return to - from > 1e-3 ? FinSection.Block(from: from, to: to, low: d.bottom, high: d.top) : nil
    }
}
