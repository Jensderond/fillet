import Foundation
import simd

/// Decides where a part that would tip gets braces, how deep they stand and how they are tied together.
struct BracePlanner {
    let survey: BraceSurvey
    /// How the part stands by itself, or on its fins.
    let part: StandingPart
    /// The fins under this part, which its frame goes around, and what stands near it: other fins, and the
    /// braces of other parts.
    let fins: [BraceObstacle]
    let others: [BraceObstacle]
    /// How far apart braces stand at most.
    let spacing: Double
    /// What the bed measures; nil when nobody knows.
    let bedSize: SIMD2<Double>?

    /// Everything of the part and its fins that is as low as a rail, seen from above, and of all the rest.
    private let low: [BraceSurvey.Shadow]
    private let lowOthers: [BraceSurvey.Shadow]

    private var bed: Double { survey.bed }

    typealias Reason = SupportsReport.Bracing.Reason

    /// A shorter row of braces than this holds a part across it, but hardly along it. On a side this short one
    /// brace is enough: two would be in each other's way when someone pushes them loose.
    static let shortRow = 15.0

    struct Plan: Sendable {
        var frame: BraceFrame
        var hold: Double
        /// How good it is beside another, by what it holds as one block. Braces on one side of a part leave the other
        /// way to the teeth alone, and single plates that no rail ties to another only have the part to stand by: both
        /// count for half. A frame that doesn't get to one of the parts it is for is worth nothing.
        var worth: Double
        /// Why there is nothing on the other side, when there is only one.
        var oneSidedBy: Reason?

        init(_ frame: BraceFrame, around part: StandingPart) {
            self.frame = frame
            hold = frame.hold(part)
            let isTied = !frame.necks.isEmpty || frame.sides.allSatisfy { $0.braces.count > 1 }
            /// The fewest sides that hold on to one of the parts.
            let sides = part.stages.filter { ($0.isWhole || $0.needsBraces) && !$0.isFirm }.map { stage in
                frame.sides.count { $0.braces.contains { $0.teeth.contains { stage.has($0.point) } } }
            }.min() ?? 0
            worth = sides == 0 ? 0 : frame.hold(part, asOne: true) / (isTied && sides > 1 ? 1 : 2)
        }
    }

    /// A pair of places opposite each other, or one of them.
    private struct Pair {
        /// Along the part's side.
        var at: Double
        /// Against the side that faces the braces' way, and against the opposite one.
        var stands: [BraceStand?]
        var isHigh: Bool { stands.compactMap(\.self).allSatisfy(\.isHigh) }
        /// How far up both reach.
        var top: Double { stands.compactMap(\.self).reduce(.infinity) { min($0, $1.top) } }
        var isWhole: Bool { stands.allSatisfy { $0 != nil } }
        /// The fewest teeth one of them has.
        var teeth: Int { stands.compactMap(\.self).reduce(.max) { min($0, $1.teeth.count) } }
    }

    /// One side of a frame before it is drawn: which way it is, its braces, and how far out its rail ends.
    private struct Draft {
        var way: SIMD2<Double>
        var stands: [BraceStand]
        var foot = 0.0
        /// Width of its outer rail.
        var rail = BraceForm.railWidth

        /// How far out the edges of its braces come, and how high.
        var root: Double { stands.reduce(-.infinity) { max($0, $1.inner.max()!) } }
        var top: Double { stands.reduce(0) { max($0, $1.top) } }
        /// The nearest its rail may end.
        var leastFoot: Double { stands.reduce(-.infinity) { max($0, $1.leastFoot(rail: rail)) } }
    }

    init(_ survey: BraceSurvey, of part: StandingPart, spacing: Double?, bedSize: SIMD2<Double>?, fins: [BraceObstacle], others: [BraceObstacle]) {
        self.survey = survey
        self.part = part
        self.fins = fins
        self.others = others
        self.spacing = spacing ?? BraceForm.spacing
        self.bedSize = bedSize
        func low(_ obstacles: [BraceObstacle]) -> [BraceSurvey.Shadow] { obstacles.filter { $0.low < survey.lowTop }.map { BraceSurvey.Shadow($0.corners) } }
        self.low = survey.low + low(fins)
        lowOthers = survey.lowOthers + low(others)
    }

    func plan() throws(Reason) -> Plan {
        let best = try best()
        guard best.hold < Stance.possible, best.hold < max(Stance.likely, 2 * part.worst.hold) else { return best }
        // That is as good as nothing: it doesn't get to the piece that would fall, like a loose leg with fins all
        // round, or helps it too little. What would make it do better is what is in the way.
        func helps(others: [BraceObstacle], bedSize: SIMD2<Double>?) -> Bool {
            let plan = try? BracePlanner(survey, of: part, spacing: spacing, bedSize: bedSize, fins: [], others: others).best()
            return plan?.hold ?? 0 >= Stance.possible
        }
        throw helps(others: others, bedSize: bedSize) ? .fins : helps(others: [], bedSize: bedSize) ? .noRoom : helps(others: [], bedSize: nil) ? .offBed : .tooSmall
    }

    /// The way the part's sides face, or another when fins or anything else stand there: a figure's arms have
    /// theirs on both sides of it, and its front and back are free.
    private func best() throws(Reason) -> Plan {
        var best: Plan?, reason: Reason?
        for way in survey.ways {
            do {
                let plan = try plan(across: way)
                if plan.worth > best?.worth ?? 0 { best = plan }
                if plan.worth >= BraceForm.aim { break }
            } catch {
                reason = reason ?? error
            }
        }
        guard let best else { throw reason ?? .noRoom }
        return best
    }

    private func plan(across way: SIMD2<Double>) throws(Reason) -> Plan {
        let pairs = try pairs(across: way)
        var reason = Reason.noRoom
        /// These sides with feet as deep and rails as wide as it takes for everything to hold, or as there is room.
        func plan(_ sides: [Draft]) -> Plan? {
            var best: Plan?
            for rail in [BraceForm.railWidth, BraceForm.wideRailWidth] {
                let sides = sides.map { Draft(way: $0.way, stands: $0.stands, rail: rail) }
                for depth in stride(from: BraceForm.depth, through: BraceForm.mostDepth, by: 0.1) where best?.hold ?? 0 < BraceForm.aim {
                    do {
                        let plan = Plan(try frame(sides, depth: depth), around: part)
                        guard plan.hold > best?.hold ?? 0 else { break }
                        best = plan
                    } catch {
                        reason = error
                        break
                    }
                }
            }
            return best
        }
        /// The sides that face `way` and away from it, with braces at the best of these places.
        func sides(_ pairs: [Pair], _ way: SIMD2<Double>) -> [Draft] {
            let chosen = chosen(from: pairs).map(staggered)
            return [Draft(way: way, stands: chosen.compactMap(\.stands[0])), Draft(way: -way, stands: chosen.compactMap(\.stands[1]))].filter { !$0.stands.isEmpty }
        }
        let both = sides(pairs.filter(\.isWhole), way)
        if !both.isEmpty {
            let two = plan(both)
            // One pair, or a few close together, keep a slim thing from falling one way only: it gets some
            // across that as well, where the plates of the first two sides leave room for them.
            let row = both[0].stands.map(\.line.offset)
            if let two, row.max()! - row.min()! < Self.shortRow && part.worst.hold < BraceForm.aim || two.hold < BraceForm.aim {
                let across = SIMD2(-way.y, way.x), more = (try? self.pairs(across: across, besides: two.frame.braces.map { $0.obstacle(bed: bed) })) ?? []
                let ends = sides(more.filter(\.isWhole), across)
                if !ends.isEmpty, let four = plan(both + ends) { return four }
            }
            if let two { return two }
        }
        // No side has one opposite to it, like on a triangular post: a brace against each of them.
        if survey.faces.count > 2, let fan = fan() { return fan }
        // Only one side has room.
        let notBoth = both.isEmpty ? nil : reason
        let one = (0...1).compactMap { k in
            var one = plan(sides(pairs.filter { $0.isHigh && $0.stands[k] != nil }.map { Pair(at: $0.at, stands: k == 0 ? [$0.stands[0], nil] : [nil, $0.stands[1]]) }, way))
            one?.oneSidedBy = notBoth ?? whyNot(survey.places(across: way), sides: [1 - k])
            return one
        }
        guard let best = one.max(by: { $0.hold < $1.hold }) else { throw reason }
        return best
    }

    /// One brace against each flat side, when those are all round the part.
    private func fan() -> Plan? {
        let turns = survey.faces.map { atan2($0.y, $0.x) }.sorted()
        guard zip(turns, turns.dropFirst() + [turns[0] + 2 * .pi]).allSatisfy({ $1 - $0 < .pi - 0.1 }) else { return nil }
        let sides = survey.faces.compactMap { way -> Draft? in
            guard let pairs = try? pairs(across: way) else { return nil }
            let places = topmost(pairs.filter { $0.isHigh && $0.stands[0] != nil }, within: 0.8)
            guard let first = places.first, let last = places.last,
                  let middle = places.min(by: { abs($0.at - (first.at + last.at) / 2) < abs($1.at - (first.at + last.at) / 2) }) else { return nil }
            return Draft(way: way, stands: [middle.stands[0]!])
        }
        guard sides.count == survey.faces.count, let frame = try? frame(sides, depth: BraceForm.depth) else { return nil }
        return Plan(frame, around: part)
    }

    // MARK: Where

    /// Every place along the part where there is room for braces against its sides that face `way` and away
    /// from it. Throws why when there is none.
    /// - Parameter besides: plates of other sides of the frame, which may not stand anywhere in its way.
    private func pairs(across way: SIMD2<Double>, besides: [BraceObstacle] = []) throws(Reason) -> [Pair] {
        let places = survey.places(across: way), pairs = fitting(places, fins, besides)
        guard pairs.isEmpty else {
            guard pairs.contains(where: \.isHigh) else {
                throw places.flatMap(\.stands).contains { (try? $0.get())?.isBehindFoot == true } ? .foot : .noSide
            }
            // Where a plate has room to be pushed sideways, if there is any such place.
            let roomy = pairs.filter { $0.stands.allSatisfy { $0?.isRoomy ?? true } }
            return roomy.isEmpty ? pairs : roomy
        }
        throw whyNot(places, sides: [0, 1])
    }

    /// The places where a brace has room beside these fins and everything else.
    private func fitting(_ places: [BraceSurvey.Place], _ fins: [BraceObstacle], _ besides: [BraceObstacle] = []) -> [Pair] {
        places.map { place in
            Pair(at: place.at, stands: place.stands.map { stand in
                guard var stand = try? stand.get() else { return nil }
                stand.avoid(fins + others, bed: bed)
                stand.avoid(besides, bed: bed, inTheWay: true)
                return stand.fits(stand.leastFoot()) ? stand : nil
            })
        }.filter { $0.stands.contains { $0 != nil } }
    }

    /// Why no brace fits against these sides (0 or 1) at any of these places: the part itself first, then fins, then
    /// whatever else is there.
    private func whyNot(_ places: [BraceSurvey.Place], sides: [Int]) -> Reason {
        let reasons = places.flatMap { place in sides.map { place.stands[$0] } }.map { stand -> Reason? in
            switch stand {
            case .failure(let reason): reason
            case .success(let stand): stand.isHigh ? nil : stand.isBehindFoot ? .foot : .noSide
            }
        }
        guard reasons.contains(nil) else { return reasons.contains(.relief) ? .relief : reasons.contains(.foot) ? .foot : .noSide }
        return fitting(places, []).contains { pair in sides.contains { pair.stands[$0]?.isHigh == true } } ? .fins : .noRoom
    }

    /// The ones that get up high and hold on all the way: further aside a brace may touch only half of it.
    private func topmost(_ pairs: [Pair], within share: Double) -> [Pair] {
        let highest = pairs.reduce(0) { max($0, $1.top) }, high = pairs.filter { $0.top >= highest * share }
        let most = high.reduce(0) { max($0, $1.teeth) }
        return high.filter { Double($0.teeth) >= Double(most) * share }
    }

    /// Teeth of a pair against a thin wall aren't opposite each other: together they would cut it in two.
    private func staggered(_ pair: Pair) -> Pair {
        guard pair.isWhole, let front = pair.stands[0], front.teeth.contains(where: { isBuild(.thin, at: $0, of: front) }) else { return pair }
        var pair = pair
        pair.stands[1]!.staggerTeeth()
        return pair
    }

    private func isBuild(_ build: BraceSurvey.Build, at z: Double, of stand: BraceStand) -> Bool {
        survey.build(behind: stand.line, at: z) == build
    }

    /// Of places that are as good as each other one in the middle, or one near each end when that is far apart.
    private func spread(over places: [Pair]) -> [Pair] {
        guard let first = places.first?.at, let last = places.last?.at else { return [] }
        let length = last - first
        // A little in from the ends, where the part's side is whole.
        let wishes = length < Self.shortRow ? [(first + last) / 2] : [first + min(5, length / 6), last - min(5, length / 6)]
        return wishes.map { wish in places.min { abs($0.at - wish) < abs($1.at - wish) }! }
    }

    /// The pairs to make: against every loose piece that would fall, near each end, and more in between where
    /// those are too far apart.
    private func chosen(from pairs: [Pair]) -> [Pair] {
        let good = topmost(pairs.filter(\.isHigh), within: 0.8)
        guard let first = good.first, let last = good.last else { return [] }
        var kept: [Pair] = []
        for (stance, stage) in zip(part.stances, part.stages) where !stage.isWhole && (stage.needsBraces || stance.hold < Stance.possible) {
            // With two teeth at least, however much higher the braces go.
            func isOn(_ stand: BraceStand) -> Bool { stand.teeth.count { stage.has(stand.contact($0).point) } > 1 }
            let high = pairs.filter(\.isHigh), on = high.filter { $0.stands.compactMap(\.self).allSatisfy(isOn) }
            // Or one of the two, when the other can only be against the rest of the part.
            for pair in spread(over: topmost(on.isEmpty ? high.filter { $0.stands.compactMap(\.self).contains(where: isOn) } : on, within: 0.95)) where !kept.contains(where: { abs($0.at - pair.at) < BraceForm.thickness + BraceForm.sideRoom }) {
                kept.append(pair)
            }
        }
        let length = last.at - first.at
        for pair in spread(over: good) where !kept.contains(where: { abs($0.at - pair.at) < max(min(spacing, length), Self.shortRow) / 2 }) { kept.append(pair) }
        kept.sort { $0.at < $1.at }
        // One pair is a hinge along the part. A lower one further on keeps it from turning on that.
        if let from = kept.first?.at, let to = kept.last?.at, to - from < Self.shortRow {
            let low = pairs.filter { !$0.isHigh }
            for side in [low.filter { $0.at < from - Self.shortRow }, low.filter { $0.at > to + Self.shortRow }] {
                let best = topmost(side, within: 0.8)
                if let farthest = best.max(by: { abs($0.at - from) < abs($1.at - from) }) { kept.append(farthest) }
            }
            kept.sort { $0.at < $1.at }
        }
        for (a, b) in zip(kept, kept.dropFirst()) {
            let count = Int(((b.at - a.at) / spacing - 1e-6).rounded(.up))
            for n in 1..<max(count, 1) {
                let wish = a.at + (b.at - a.at) * Double(n) / Double(count)
                let pair = good.min { abs($0.at - wish) < abs($1.at - wish) }!
                if abs(pair.at - wish) < (b.at - a.at) / Double(count) / 2 { kept.append(pair) }
            }
        }
        return kept.sorted { $0.at < $1.at }
    }

    // MARK: The frame

    /// Braces against these sides with feet this deep, or less where there is no room, with their rails.
    private func frame(_ wanted: [Draft], depth: Double) throws(Reason) -> BraceFrame {
        guard !wanted.isEmpty else { throw .noSide }
        var sides = wanted
        /// Past everything of the part and its fins that is as low as the rail.
        func least(_ side: Draft) -> Double {
            max(side.leastFoot, extent(side.way) + BraceForm.clearance + side.rail)
        }
        func fits(_ side: Draft) -> Bool {
            let along = SIMD2(-side.way.y, side.way.x), across = extent(along: along), middle = side.way * (side.foot - side.rail / 2)
            return side.stands.allSatisfy { $0.fits(side.foot, rail: side.rail) }
                && isFree(BraceFrame.Rail(from: middle + along * across.lowerBound, to: middle + along * across.upperBound, width: side.rail))
        }
        for i in sides.indices {
            let least = least(sides[i])
            sides[i].foot = max(sides[i].root + sides[i].top * depth, least)
            while !fits(sides[i]) {
                guard sides[i].foot > least else { throw .noRoom }
                sides[i].foot = max(sides[i].foot - 1, least)
            }
        }
        /// All the rails that fit on the bed. Around the ends only when there is room for those as well: without
        /// them each side holds together by itself, and all of them by the part.
        func railsOnBed() throws(Reason) -> (rails: [[BraceFrame.Rail]], necks: [BraceFrame.Rail])? {
            // Braces at the ends stand on the rails around them.
            for withEnds in sides.count > 2 ? [true] : [true, false] {
                let found = try self.rails(for: sides, withEnds: withEnds)
                if isOnBed(found.rails.flatMap(\.self)) { return found }
            }
            return nil
        }
        var found = try railsOnBed()
        while found == nil {
            guard sides.allSatisfy({ $0.foot - 1 >= least($0) }) else { throw .offBed }
            for i in sides.indices { sides[i].foot -= 1 }
            guard sides.allSatisfy(fits) else { throw .offBed }
            found = try railsOnBed()
        }
        let (rails, necks) = found!
        let frame = BraceFrame(sides: zip(sides, rails).map { side, rails in
            BraceFrame.Side(way: side.way, braces: side.stands.map { brace($0, side) }, rails: rails)
        }, necks: necks, bed: bed)
        guard !frame.isTangled else { throw .noRoom }
        return frame
    }

    /// The rails that tie each side's braces together and go on around the part, and the necks between them.
    /// Without `withEnds`, or with no room for those, only each side's own.
    private func rails(for sides: [Draft], withEnds: Bool) throws(Reason) -> (rails: [[BraceFrame.Rail]], necks: [BraceFrame.Rail]) {
        // Sides that aren't square to each other stand each on a rail of their own.
        guard sides.allSatisfy({ let c = abs(simd_dot($0.way, sides[0].way)); return c < 1e-6 || c > 1 - 1e-6 }) else {
            let rails = sides.map { side in
                let along = SIMD2(-side.way.y, side.way.x), at = simd_dot(side.stands[0].line.point(0), along), half = (side.foot - side.root) * 0.6
                let middle = side.way * (side.foot - side.rail / 2)
                return [BraceFrame.Rail(from: middle + along * (at - half), to: middle + along * (at + half), width: side.rail)]
            }
            guard rails.joined().allSatisfy(isFree) else { throw .noRoom }
            return (rails, [])
        }
        let way = sides[0].way, along = SIMD2(-way.y, way.x), width = sides[0].rail, neck = BraceForm.neckLength
        func at(_ s: Double, _ t: Double) -> SIMD2<Double> { along * s + way * t }
        /// Which of the four ways a side is: along the part's length, across it, and at which end.
        func place(_ side: Draft) -> (isEnd: Bool, sign: Double) {
            let across = simd_dot(side.way, way), length = simd_dot(side.way, along)
            return abs(across) > 0.5 ? (false, across.sign == .minus ? -1 : 1) : (true, length.sign == .minus ? -1 : 1)
        }
        // How far the frame goes along the part: up to the feet at its ends, or just past the part.
        let places = sides.map(place), part = extent(along: along), braces = sides.filter { !place($0).isEnd }.flatMap(\.stands).map { simd_dot($0.line.point(0), along) }
        let past = BraceForm.endRoom + width
        let least = BraceForm.thickness / 2 + past
        var from = min(part.lowerBound - past, braces.min()! - least), to = max(part.upperBound + past, braces.max()! + least)
        for (side, place) in zip(sides, places) where place.isEnd { if place.sign > 0 { to = side.foot } else { from = -side.foot } }
        if !withEnds {
            (from, to) = (braces.min()! - BraceForm.thickness, braces.max()! + BraceForm.thickness)
            // A single plate stands on a rail about as long as its foot is deep, or as long as fits.
            if to - from < Self.shortRow {
                let long = sides.map { ($0.foot - $0.root) * 0.6 }.min()!, middle = (from + to) / 2
                let half = stride(from: long, through: (to - from) / 2, by: -1).first { half in
                    let rails = zip(sides, places).map { BraceFrame.Rail(from: at(middle - half, $1.sign * ($0.foot - width / 2)), to: at(middle + half, $1.sign * ($0.foot - width / 2)), width: width) }
                    return rails.allSatisfy(isFree) && isOnBed(rails)
                }
                guard let half, half >= Self.shortRow / 2 else { throw .noRoom }
                (from, to) = (middle - half, middle + half)
            }
        }

        var rails = [[BraceFrame.Rail]](repeating: [], count: sides.count), necks: [BraceFrame.Rail] = []
        for (i, place) in places.enumerated() where !place.isEnd {
            let t = place.sign * (sides[i].foot - width / 2)
            rails[i].append(BraceFrame.Rail(from: at(from, t), to: at(to, t), width: width))
            // From plate to plate through them, where they are higher than it.
            let row = sides[i].stands.map { simd_dot($0.line.point(0), along) }.sorted(), root = sides[i].root, end = sides[i].foot - width
            guard row.count > 1, let middle = BraceForm.innerRailPlaces.map({ place.sign * (root + (end - root) * $0) }).first(where: { middle in
                // It goes out past everything between it and the outer rail, so no fin may stand there.
                isFree(BraceFrame.Rail(from: at(row[0], (middle + t) / 2), to: at(row[row.count - 1], (middle + t) / 2), width: abs(t - middle) + width))
            }) else { continue }
            let tops = sides[i].stands.map { (at: simd_dot($0.line.point(0), along), top: $0.top) }.sorted { $0.at < $1.at }.map(\.top)
            for (k, (a, b)) in zip(row, row.dropFirst()).enumerated() where min(tops[k], tops[k + 1]) > 3 * BraceForm.innerRailHeight {
                rails[i].append(BraceFrame.Rail(from: at(a + BraceForm.thickness / 2, middle), to: at(b - BraceForm.thickness / 2, middle), height: BraceForm.innerRailHeight))
            }
        }
        if places.contains(where: \.isEnd) {
            // The long rails take the corners; the ones at the ends hang between them.
            let low = -(sides[1].foot - width), high = sides[0].foot - width
            for (i, place) in places.enumerated() where place.isEnd {
                let s = place.sign * (sides[i].foot - width / 2)
                rails[i].append(BraceFrame.Rail(from: at(s, low + neck), to: at(s, high - neck), width: width))
                necks += [self.neck(from: at(s, low), to: at(s, low + neck)), self.neck(from: at(s, high - neck), to: at(s, high))]
            }
        } else if withEnds {
            // The rails go around the ends, back to the middle of the part, where the sides meet.
            let across = extent(along: way), middle = (across.lowerBound + across.upperBound) / 2
            for s in [from + width / 2, to - width / 2] {
                let arms = zip(sides, places).map { BraceFrame.Rail(from: at(s, middle + $1.sign * neck / 2), to: at(s, $1.sign * ($0.foot - width)), width: width) }
                guard arms.allSatisfy(isFree) else { continue }
                for i in arms.indices { rails[i].append(arms[i]) }
                if arms.count == 2 { necks.append(self.neck(from: at(s, middle - neck / 2), to: at(s, middle + neck / 2))) }
            }
        }
        guard rails.joined().allSatisfy(isFree) else {
            // The outer rails go on to the ends, where something may stand.
            guard withEnds, sides.count <= 2 else { throw .noRoom }
            return try self.rails(for: sides, withEnds: false)
        }
        return withEnds && sides.count > 1 && necks.isEmpty ? try self.rails(for: sides, withEnds: false) : (rails, necks)
    }

    private func neck(from: SIMD2<Double>, to: SIMD2<Double>) -> BraceFrame.Rail {
        BraceFrame.Rail(from: from, to: to, width: BraceForm.neckWidth, height: BraceForm.neckHeight)
    }

    private func brace(_ stand: BraceStand, _ side: Draft) -> BraceFrame.Brace {
        func outline(withTeeth: Bool) -> [SIMD2<Double>] { stand.outline(foot: side.foot, rail: side.rail, bed: bed, withTeeth: withTeeth) }
        let isSlim = stand.teeth.contains { isBuild(.slim, at: $0, of: stand) || isBuild(.thin, at: $0, of: stand) }
        return BraceFrame.Brace(line: stand.line, outline: outline(withTeeth: !isSlim), body: outline(withTeeth: false), narrowTeeth: isSlim ? stand.narrowTeeth(on: survey) : [],
                         teeth: stand.teeth.map(stand.contact), from: stand.root, to: side.foot - side.rail, foot: side.foot, height: stand.top)
    }

    // MARK: Room

    /// How far the part and its fins reach in a direction, as low as a rail.
    private func extent(_ way: SIMD2<Double>) -> Double {
        low.reduce(-.infinity) { $1.corners.reduce($0) { max($0, simd_dot($1, way)) } }
    }

    private func extent(along way: SIMD2<Double>) -> ClosedRange<Double> { -extent(-way)...extent(way) }

    /// Whether a rail keeps its room to everything on the bed.
    private func isFree(_ rail: BraceFrame.Rail) -> Bool {
        let around = BraceSurvey.Shadow(rail.corners(room: BraceForm.clearance - 1e-3))
        return low.allSatisfy(around.isApart) && lowOthers.allSatisfy(around.isApart)
    }

    /// Whether everything that is printed still fits the bed with these rails, one way round or the other.
    private func isOnBed(_ rails: [BraceFrame.Rail]) -> Bool {
        guard let bedSize else { return true }
        var low = SIMD2(p: survey.columns.low), high = SIMD2(p: survey.columns.high)
        for p in rails.flatMap({ $0.corners() }) + others.flatMap(\.corners) { low = simd_min(low, p); high = simd_max(high, p) }
        let size = high - low - 1e-6
        return all(size .<= bedSize) || all(size .<= SIMD2(bedSize.y, bedSize.x))
    }
}

extension SupportPlan {
    /// Fins as things in the way: the ones under the overhangs asked for, and their ties.
    func obstacles(under isAsked: (Int) -> Bool) -> [BraceObstacle] {
        func plate(_ line: FinLine, _ outline: [SIMD2<Double>], from right: Double, to left: Double) -> BraceObstacle {
            let s = outline.map(\.x), z = outline.map(\.y), a = line.point(s.min()!), b = line.point(s.max()!)
            return BraceObstacle(corners: [a + line.across * right, b + line.across * right, b + line.across * left, a + line.across * left],
                                 low: z.min()!, high: z.max()!)
        }
        let half = (fins.first?.thickness ?? 0) / 2
        return fins.filter { isAsked($0.overhang) }.flatMap { fin in
            [plate(fin.line, fin.outline, from: -half, to: half)] + fin.ribs.map { plate($0.line, $0.outline, from: -half, to: half) }
                + fin.feet.map { foot in
                    let across = foot.outline.map(\.x)
                    return plate(fin.line, [SIMD2(foot.from, foot.bottom), SIMD2(foot.to, foot.top)], from: across.min()!, to: across.max()!)
                }
        } + pieces.filter { piece in piece.fins.contains { isAsked(fins[$0].overhang) } }.flatMap(\.ties).map { plate($0.line, $0.outline, from: -half, to: half) }
    }
}
