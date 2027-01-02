#if DEBUG
import Foundation
import QuartzCore
import simd

/// Plays hundreds of rounds without showing them and checks that the fight is fair, always the same, and something a body can do.
///
///     Pet --check-fight
///
/// Takes about half a minute when built with `SWIFT_OPTIMIZATION_LEVEL=-O`, and many times as long without.
nonisolated enum FightCheck {
    private struct Line: Sendable { let isGood: Bool, text: String }

    /// `games` are the rounds for each pair, for when a fighter has been changed and more certainty is wanted.
    static func run(games: Int = 8) async -> Bool {
        let start = CACurrentMediaTime()
        guard let library = await MotionLibrary.load() else { print("FAIL the recordings are not there, see the README"); return false }
        let everyone = Figure.all.filter(\.isInstalled).compactMap { FighterKit($0, library: library) }
        guard everyone.count == Figure.all.count else { print("FAIL only \(everyone.count) of \(Figure.all.count) characters are there"); return false }
        var parts: [(name: String, run: @Sendable () async -> [Line])] = [
            ("reach", { await reach(everyone) }), ("motion", { await motion(everyone) }), ("look", { await look(everyone) }), ("falls", { await RoomyThread.result { falls(everyone) } }), ("flights", { await flights(everyone) }), ("floor", { await floor(everyone) }), ("stomp", { await RoomyThread.result { stomp(everyone) } }), ("moves", { await moves(everyone) }), ("edge", { await edge(everyone) }), ("joints", { await joints(everyone) }), ("solid", { await solid(everyone) }), ("sides", { await sides(everyone) }), ("balance", { await balance(everyone, games: games) }), ("ladder", { await ladder(everyone) }),
            ("bosses", { await bosses(everyone, games: games * 2) }), ("same", { await RoomyThread.result { same(everyone) } }), ("duel", { await RoomyThread.result { duel(everyone) } }),
            ("ghost", { await RoomyThread.result { ghost(everyone) } }), ("powers", { await RoomyThread.result { powers(everyone) } }),
            ("training", { await RoomyThread.result { training(everyone) } }),
        ]
        // While something is being tuned, `--part look,balance` runs only those.
        if let at = CommandLine.arguments.firstIndex(of: "--part"), CommandLine.arguments.indices.contains(at + 1) {
            let wanted = CommandLine.arguments[at + 1].split(separator: ",").map(String.init)
            parts.removeAll { !wanted.contains($0.name) }
        }
        let results = await withTaskGroup(of: (Int, [Line]).self) { group in
            for (index, part) in parts.enumerated() { group.addTask(priority: .userInitiated) { (index, await part.run()) } }
            var all = Array(repeating: [Line](), count: parts.count)
            for await (index, lines) in group { all[index] = lines }
            return all.flatMap { $0 }
        }
        for line in results { print((line.isGood ? "ok   " : "FAIL ") + line.text) }
        let bad = results.filter { !$0.isGood }.count
        print(String(format: "%@ in %.0f s", bad == 0 ? "all passed" : "\(bad) failed", CACurrentMediaTime() - start))
        return bad == 0
    }

    /// Nine apps and a power, different for every number.
    static func loadout(_ number: Int) -> Fighter.Loadout {
        let all = AppPower.allCases
        return Fighter.Loadout(
            slots: (0..<9).map { n in let power = all[(number * 3 + n * 4) % all.count]; return AppSlot(bundleID: "app.\(power.rawValue)", name: power.name, power: power) },
            power: MacPower.allCases[number % MacPower.allCases.count]
        )
    }

    /// Buttons as somebody would press them who just tries everything.
    private struct Hands {
        var dice: Dice
        private var held: [Buttons] = [[], []], left = [0, 0]
        init(seed: UInt64) { dice = Dice(seed: seed) }

        mutating func next() -> [Buttons] {
            for i in 0..<2 {
                left[i] -= 1
                guard left[i] <= 0 else { continue }
                left[i] = dice.count(4, 22)
                let ahead: Buttons = i == 0 ? .right : .left, back: Buttons = i == 0 ? .left : .right
                let all: [Buttons] = [[ahead], [ahead], [ahead, .punch], [.punch], [.kick], [ahead, .kick], [back], [back, .kick], [.down], [.down, .kick], [.down, .punch], [back, .down], [.up], [back, .punch], [ahead, .up], [back, .up], [ahead, .down], []]
                held[i] = all[dice.count(0, all.count - 1)]
            }
            return held
        }
    }

    /// Plays until the round is decided. Returns who won, or nil.
    private static func round(_ match: inout Match, _ a: inout Brain, _ b: inout Brain, each: (Match) -> Void = { _ in }) -> Int? {
        let end = match.ticks + 60 * 130
        while match.ticks < end {
            switch match.phase {
            case .decided(let winner): return winner
            case .over(let winner): return winner
            default: break
            }
            match.tick([a.buttons(for: 0, in: match), b.buttons(for: 1, in: match)])
            each(match)
        }
        return nil
    }

    private static func isHit(_ match: Match) -> Bool { match.events.contains { if case .hit = $0.kind { true } else { false } } }

    // MARK: What a body can do

    /// Everybody tries every blow on everybody else, from a good distance, a little too near and a little too far.
    private static func reach(_ everyone: [FighterKit]) async -> [Line] {
        let (tries, misses, late) = await withTaskGroup(of: (Int, Int, Int).self) { group in
            for first in everyone { for second in everyone { group.addTask { await RoomyThread.result {
                var result = (0, 0, 0)
                for id in Blow.ID.allCases where first.style.blows.contains(id) { for extra in [Float(-22), 0, 12] {
                    guard let reach = first.reaches[id], let blow = first.blows[id] else { continue }
                    var match = Match([first, second]), landed: Int?
                    match.stage(distance: max(reach.spot.z + reach.travel + 22 + extra, 52))
                    for tick in 0..<(24 + Int(blow.startup * 1.1 + blow.active + 8)) where landed == nil {
                        if tick == 20 { match.strike(0, id) }
                        match.tick([[], []])
                        if isHit(match) { landed = tick - 20 }
                    }
                    result.0 += 1
                    if let landed { if abs(Float(landed) - match.fighters[0].startup(blow) * 60) > blow.active + 7 { result.2 += 1 } } else { result.1 += 1 }
                } }
                return result
            } } } }
            return await group.reduce((0, 0, 0)) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) }
        }
        return [
            Line(isGood: Double(misses) / Double(tries) < 0.03, text: "blows reach the other one: \(misses) of \(tries) missed"),
            Line(isGood: Double(late) / Double(tries) < 0.02, text: "blows land when they should: \(late) of \(tries) did not"),
        ]
    }

    /// How high the middle of a body is, by how heavy its parts are.
    private static func middle(of one: Fighter) -> Float {
        func height(_ bone: Bone) -> Float { one.outside(one.body.place(bone)).y }
        let trunk = (height(.hips) + height(.spine1)) * 0.115 + (height(.spine1) + height(.neck)) * 0.13 + height(.head) * 0.08
        return Side.allCases.reduce(trunk) { sum, side in
            let leg = (height(side.upLeg) + height(side.leg)) * 0.0525 + (height(side.leg) + height(side.foot)) * 0.0225 + (height(side.foot) + height(side.toe)) * 0.0075
            return sum + leg + (height(side.arm) + height(side.foreArm)) * 0.015 + (height(side.foreArm) + height(side.hand)) * 0.01
        }
    }

    private static let jointsThatJump: [Bone] = [.head, .leftForeArm, .leftHand, .rightForeArm, .rightHand, .leftLeg, .leftFoot, .rightLeg, .rightFoot]

    /// Plays rounds with wild buttons and looks for what a body could not do.
    private static func motion(_ everyone: [FighterKit]) async -> [Line] {
        struct Worst: Sendable { var jolts: [Float] = [], jolt: Float = 0, joltWhen = "", out = 0, seen = 0, slides: [Float] = [], hips: Float = 0, hipsWhen = "", below: Float = 0, belowWhen = "", outside: Float = -999, outsideWhen = "", isSound = true }
        let all = await withTaskGroup(of: Worst.self) { group in
            for a in everyone.indices { for seed in 0..<6 { group.addTask { await RoomyThread.result {
                let pair = [everyone[a], everyone[(a + seed) % everyone.count]], width: Float = 615
                var worst = Worst(), match = Match(pair, rules: Match.Rules(width: width)), hands = Hands(seed: UInt64(a * 10 + seed + 1)), before = match.fighters, last = before, came = ["", ""]
                /// Where every joint is, seen from the hips.
                func spots(_ one: Fighter) -> [simd_float3] { let hips = one.outside(one.body.place(.hips)); return Self.jointsThatJump.map { one.outside(one.body.place($0)) - hips } }
                // The way the camera sees it, from a little more than twelve metres away and as high as the middle of the screen.
                // Only the spot on the floor counts, because a heel may lift.
                func seen(_ place: simd_float3) -> simd_float2 { simd_float2(place.x, -200) * 1255 / (1255 - place.z) }
                for _ in 0..<1500 {
                    let was = match.arena.breach
                    match.tick(hands.next())
                    // On the way to the next desktop somebody is out of the picture, and `edge` looks at that.
                    if was != nil || match.arena.breach != nil { last = match.fighters; before = last; continue }
                    for i in 0..<2 {
                        if !match.fighters[i].isReady { came[i] = match.fighters[i].summary }
                        let b = before[i], c = match.fighters[i], hips = c.outside(c.body.place(.hips))
                        if !hips.x.isFinite || !hips.y.isFinite || !hips.z.isFinite { worst.isSound = false }
                        let step = simd_length(hips - b.outside(b.body.place(.hips)))
                        if step > worst.hips { (worst.hips, worst.hipsWhen) = (step, "\(c.kit.figure.id): \(b.summary), then \(c.summary)") }
                        for bone in [Bone.hips, .head, .leftFoot, .rightFoot] {
                            // As the camera sees it, from a little more than twelve metres away.
                            let place = c.onScreen(c.outside(c.body.place(bone))), outside = abs(place.x * 1255 / (1255 - place.z)) - width / 2
                            worst.seen += 1
                            if outside > 0 { worst.out += 1 }
                            if outside > worst.outside { (worst.outside, worst.outsideWhen) = (outside, "\(bone) of \(c.kit.figure.id): \(c.summary)") }
                        }
                        // A limb that meets something stops at once, and that is right.
                        let isHit = c.attack?.hasTouched != b.attack?.hasTouched || c.isReeling && c.time < 0.1
                        if !isHit {
                            for (k, (x, (y, z))) in zip(spots(last[i]), zip(spots(b), spots(c))).enumerated() {
                                let jolt = simd_length(z - 2 * y + x)
                                worst.jolts.append(jolt)
                                if jolt > 34, CommandLine.arguments.contains("--jolt") {
                                    let bone = Self.jointsThatJump[k], side: Side = [Bone.leftForeArm, .leftHand, .leftLeg, .leftFoot].contains(bone) ? .left : .right, anatomy = c.kit.library.anatomy
                                    for one in [last[i], b, c] { print("JOLT \(c.kit.figure.id) \(bone) \(one.summary) came \(came[i]) held \(one.held.rawValue) crouch \(one.crouch) cover \(one.cover) hand \(one.body.place(side.hand)) elbow \(one.body.place(side.foreArm)) foot \(one.body.place(side.foot)) knee \(one.body.place(side.leg)) ball \(one.footing[side].now.ball) \(one.footing[side].summary) root \(one.root) leg \(anatomy.leg(side, one.pose)) hips \(one.body.place(.hips))\n     arm \(anatomy.arm(side, one.pose))") }
                                }
                                if jolt > worst.jolt { (worst.jolt, worst.joltWhen) = (jolt, "\(Self.jointsThatJump[k]) of \(c.kit.figure.id): \(b.summary), then \(c.summary)\(c.isReady ? " after \(came[i])" : "")") }
                            }
                        }
                        guard !c.isDown, !b.isDown else { continue }
                        for side in Side.allCases {
                            if c.footing[side].isDown, b.footing[side].isDown { worst.slides.append(simd_length(seen(c.onScreen(c.outside(c.body.place(side.toe)))) - seen(b.onScreen(b.outside(b.body.place(side.toe))))) * 60) }
                            for k in 0..<2 {
                                let low = -c.outside(c.body.place(c.kit.rig.soles[side.rawValue * 2 + k])).y
                                if low > worst.below { (worst.below, worst.belowWhen) = (low, "\(c.kit.figure.id): \(c.summary)") }
                            }
                        }
                    }
                    last = before
                    before = match.fighters
                }
                return worst
            } } } }
            var all: [Worst] = []
            for await one in group { all.append(one) }
            return all
        }
        let slides = all.flatMap(\.slides).sorted(), hips = all.max { $0.hips < $1.hips }!, low = all.max { $0.below < $1.below }!, out = all.max { $0.outside < $1.outside }!, share = 100 * Double(all.map(\.out).reduce(0, +)) / Double(all.map(\.seen).reduce(0, +))
        let jolts = all.flatMap(\.jolts).sorted(), jolt = all.max { $0.jolt < $1.jolt }!
        if CommandLine.arguments.contains("--why") { for one in all.sorted(by: { $0.jolt > $1.jolt }).prefix(36) { print(String(format: "WHY  jolt %.1f ", one.jolt) + one.joltWhen) } }
        let usual = slides[slides.count / 2], worst = slides[slides.count * 99 / 100]
        return [
            Line(isGood: all.allSatisfy(\.isSound), text: "every place is a real number"),
            Line(isGood: usual < 1 && worst < 32, text: String(format: "standing feet stay where they are: %.1f cm/s typically, %.0f in the worst hundredth", usual, worst)),
            Line(isGood: hips.hips < 15, text: String(format: "no body jumps: %.1f cm in a sixtieth of a second at most (%@)", hips.hips, hips.hipsWhen)),
            Line(isGood: jolts[jolts.count * 999 / 1000] < 15 && jolt.jolt < 37, text: String(format: "no joint jumps: %.1f cm in the worst hundredth, %.1f in the worst thousandth, %.1f at most (%@)", jolts[jolts.count * 99 / 100], jolts[jolts.count * 999 / 1000], jolt.jolt, jolt.joltWhen)),
            Line(isGood: low.below < 2, text: String(format: "feet stay above the floor: %.1f cm below it at most (%@)", low.below, low.belowWhen)),
            Line(isGood: out.outside < 45 && share < 0.5, text: String(format: "nobody leaves the screen: a hand, a foot or the head does for %.2f%% of the time, by %.0f cm at most (%@)", share, out.outside, out.outsideWhen)),
        ]
    }

    /// Whether loose things lie where nobody steps into them, and really come to rest.
    private static func floor(_ everyone: [FighterKit]) async -> [Line] {
        let (seen, under, loose, still) = await withTaskGroup(of: SIMD4<Int>.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                var match = Match([everyone[a], everyone[b]], loadouts: [loadout(a + b), loadout(a * 3 + b + 4)], rules: Match.Rules(wins: 1, width: 615)), one = Brain(.hard, seed: UInt64(a * 10 + b + 1)), two = Brain(.hard, seed: UInt64(a * 10 + b + 71)), count = SIMD4<Int>.zero
                for _ in 0..<2400 {
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    for thing in match.arena.things where thing.holder == nil && thing.age > 1.5 {
                        count[2] += 1
                        if thing.isStill { count[3] += 1 }
                        count[0] += 1
                        let points = thing.shape.points.map { thing.point($0) }, low = points.reduce(points[0]) { simd_min($0, $1) }, high = points.reduce(points[0]) { simd_max($0, $1) }
                        let isIn = match.fighters.contains { f in !f.isDown && Side.allCases.contains { side in
                            let foot = f.onScreen(f.outside(f.body.place(side.toe))) + simd_float3(0, 0, f.depth)
                            return foot.y < high.y + 2 && foot.x > low.x - 2 && foot.x < high.x + 2 && foot.z > low.z - 4 && foot.z < high.z + 4
                        } }
                        if isIn { count[1] += 1 }
                    }
                }
                return count
            } } } }
            return await group.reduce(into: SIMD4<Int>.zero) { $0 = $0 &+ $1 }
        }.parts
        return [Line(isGood: Double(under) < 0.01 * Double(seen) && Double(still) > 0.9 * Double(loose), text: String(format: "nobody stands in what lies on the floor: %.1f%% of the time, and things lie still for %.0f%% of it", 100 * Double(under) / Double(max(seen, 1)), 100 * Double(still) / Double(max(loose, 1))))]
    }

    /// Everybody goes through every way of getting about, on both sides.
    private static func moves(_ everyone: [FighterKit]) async -> [Line] {
        struct Found: Sendable { var name = "", fast: Float = 0, halt: Float = 0, high: [Float] = [], air: [Float] = [], pull: [Float] = [], far: [Float] = [], aside: [Float] = [], slide: Float = 0, slideWhen = "", jolt: Float = 0, joltWhen = "", sweeps = 0, clears = 0, slips = 0, tries = 0, kicks = 0, isSame = true, gap: Float = 0 }
        let all = await withTaskGroup(of: Found.self) { group in
            for kit in everyone { group.addTask { await RoomyThread.result {
                var found = Found(name: kit.figure.id), ends: [[Float]] = [[], []]
                for i in 0..<2 {
                    func turned(_ keys: Buttons) -> Buttons {
                        guard i == 1 else { return keys }
                        var keys = keys
                        let isLeft = keys.contains(.left), isRight = keys.contains(.right)
                        keys.subtract([.left, .right])
                        if isLeft { keys.insert(.right) }
                        if isRight { keys.insert(.left) }
                        return keys
                    }
                    /// Plays one thing and looks at every step of it.
                    func play(_ keys: [(Buttons, Int)], distance: Float, against blow: (Blow.ID, Int)? = nil, other: FighterKit? = nil, _ look: (Int, Match) -> Void) {
                        var match = Match(i == 0 ? [kit, other ?? kit] : [other ?? kit, kit], rules: Match.Rules(width: 900), sway: 0)
                        match.stage(distance: distance)
                        for tick in 0..<keys.map(\.1).reduce(0, +) {
                            var left = tick, now = Buttons()
                            for key in keys { if left < key.1 { now = key.0; break }; left -= key.1 }
                            if let blow, blow.1 == tick { match.strike(1 - i, blow.0) }
                            var both: [Buttons] = [[], []]
                            both[i] = turned(now)
                            let b = match.fighters[i]
                            match.tick(both)
                            let c = match.fighters[i]
                            if CommandLine.arguments.contains("--feet"), i == 0, !c.isReady || c.time < 0.1 { print("FEET \(kit.figure.id) \(c.summary) root \(Int(c.root.z)) hips \(Int(c.outside(c.body.place(Bone.hips)).y))" + Side.allCases.map { side in let f = c.footing[side], toe = c.outside(c.body.place(side.toe)); return String(format: "  %d x%.0f y%.1f z%.0f toe x%.0f z%.0f low %.1f", f.isDown ? 1 : 0, f.now.ball.x, f.now.ball.y, f.now.ball.z, toe.x, toe.z, min(c.outside(c.body.place(c.kit.rig.soles[side.rawValue * 2])).y, c.outside(c.body.place(c.kit.rig.soles[side.rawValue * 2 + 1])).y)) }.joined()) }
                            for side in Side.allCases where c.footing[side].isDown && b.footing[side].isDown && !c.isReeling {
                                let slide = simd_length((c.outside(c.body.place(side.toe)) - b.outside(b.body.place(side.toe))).flat) * 60
                                if slide > found.slide { (found.slide, found.slideWhen) = (slide, "\(kit.figure.id), \(c.summary)") }
                            }
                            look(tick, match)
                        }
                        ends[i].append(match.fighters[i].root.z)
                    }
                    // Runs, lets go, and stands.
                    var last: Float = 0, letGo: Float = 0
                    play([([], 20), (.right, 3), ([], 2), (.right, 60), ([], 60)], distance: 760) { tick, match in
                        let z = match.fighters[i].root.z
                        if tick > 50, tick < 85 { found.fast = max(found.fast, (z - last) * 60) }
                        if tick == 85 { letGo = z }
                        last = z
                    }
                    found.halt = max(found.halt, last - letGo)
                    // Holding the key does not run anybody over.
                    play([([], 20), (.right, 3), ([], 2), (.right, 150)], distance: 500) { _, match in found.gap = max(found.gap, 47 - match.distance) }
                    for way in [Buttons.up, [.up, .right], [.up, .left]] {
                        var start: Float?, heights: [Float] = [], feet: Float = 0
                        play([([], 20), (way, 14), ([], 76)], distance: 420) { _, match in
                            let one = match.fighters[i], low = one.kit.rig.soles.map { one.outside(one.body.place($0)).y }.min()!
                            start = start ?? one.root.z
                            feet = max(feet, low)
                            if low > 5 { heights.append(middle(of: one)) }
                            last = one.root.z
                        }
                        let time = Float(heights.count - 1) / 60, rise = heights.count > 4 ? heights[heights.count / 2] - (heights[0] + heights[heights.count - 1]) / 2 : 0
                        found.high.append(feet); found.air.append(time); found.far.append(last - (start ?? 0)); found.pull.append(time > 0 ? 8 * rise / (time * time) / 981 : 0)
                    }
                    for keys in [[([], 20), (.up, 4), ([], 60)], [([], 20), (.down, 4), ([], 60)], [([], 20), (.up, 4), ([], 8), (.up, 40), ([], 4)], [([], 20), (.down, 4), ([], 8), (.down, 40), ([], 4)]] as [[(Buttons, Int)]] {
                        var most: Float = 0
                        play(keys, distance: 260) { _, match in let x = match.fighters[i].root.x; if abs(x) > abs(most) { most = x } }
                        found.aside.append(most)
                    }
                    // Over a sweep, and under a punch to the head.
                    for other in everyone {
                        found.tries += 1
                        for isJumping in [false, true] {
                            var isHit = false
                            play([([], 20), (isJumping ? .up : [], 14), ([], 50)], distance: 125, against: (.sweep, 20), other: other) { _, match in if match.events.contains(where: { if case .hit = $0.kind { $0.who == 1 - i } else { false } }) { isHit = true } }
                            if isJumping { found.clears += isHit ? 0 : 1 } else { found.sweeps += isHit ? 1 : 0 }
                        }
                        var isHit = false
                        play([([], 20), ([.down, .left], 4), ([], 50)], distance: 125, against: (.cross, 24), other: other) { _, match in if match.events.contains(where: { if case .hit = $0.kind { $0.who == 1 - i } else { false } }) { isHit = true } }
                        found.slips += isHit ? 0 : 1
                    }
                    if kit.style.moves[Command(heading: .dash, button: .kick)] == .flyingKick {
                        play([([], 20), ([.up, .right], 14), (.kick, 3), ([], 60)], distance: 300) { _, match in if match.events.contains(where: { if case .hit = $0.kind { $0.who == i } else { false } }) { found.kicks |= 1 << i } }
                    } else { found.kicks = 3 }
                }
                found.isSame = zip(ends[0], ends[1]).allSatisfy { abs($0 - $1) < 0.01 }
                return found
            } } }
            return await group.reduce(into: [Found]()) { $0.append($1) }.sorted { $0.name < $1.name }
        }
        if CommandLine.arguments.contains("--why") { for one in all {
            func list(_ values: [Float]) -> String { values.map { String(format: "%.2f", $0) }.joined(separator: " ") }
            print("WHY  \(one.name) run \(one.fast) halt \(one.halt) feet \(list(one.high)) air \(list(one.air)) pull \(list(one.pull)) far \(list(one.far)) aside \(list(one.aside)) slide \(one.slide) \(one.slideWhen) sweep hits \(one.sweeps) cleared \(one.clears) slipped \(one.slips) of \(one.tries) kicks \(one.kicks) gap \(one.gap)")
        } }
        let slide = all.max { $0.slide < $1.slide }!, high = all.flatMap(\.high), pulls = all.flatMap(\.pull), tries = all.map(\.tries).reduce(0, +)
        return [
            Line(isGood: all.allSatisfy { $0.fast > 260 && $0.fast < 520 && $0.halt > 25 && $0.halt < 130 && $0.gap < 6 }, text: String(format: "everybody runs, %.0f to %.0f cm/s, and comes to a halt within %.0f cm", all.map(\.fast).min()!, all.map(\.fast).max()!, all.map(\.halt).max()!)),
            Line(isGood: high.min()! > 8 && high.max()! < 80 && pulls.allSatisfy { $0 > 0.7 && $0 < 1.3 }, text: String(format: "jumps are as high as people jump, %.0f to %.0f cm under the drawn-up feet, with %.2f to %.2f of gravity", high.min()!, high.max()!, pulls.min()!, pulls.max()!)),
            Line(isGood: all.allSatisfy { one in one.aside.enumerated().allSatisfy { ($0.offset % 2 == 0 ? $0.element : -$0.element) > ($0.offset % 4 < 2 ? 25 : 45) } }, text: "up steps away from the viewer and down towards them, and held it goes on"),
            Line(isGood: all.map(\.clears).reduce(0, +) == tries && all.map(\.sweeps).reduce(0, +) > tries * 8 / 10, text: "a jump clears a sweep: \(all.map(\.clears).reduce(0, +)) of \(tries), and standing there \(all.map(\.sweeps).reduce(0, +)) are hit"),
            Line(isGood: all.map(\.slips).reduce(0, +) >= tries * 9 / 10, text: "a slip gets under a punch to the head: \(all.map(\.slips).reduce(0, +)) of \(tries)"),
            Line(isGood: all.allSatisfy { $0.kicks == 3 }, text: "a kick in the middle of a jump lands"),
            Line(isGood: slide.slide < 360, text: String(format: "nobody slides while getting about: a standing foot moves %.1f cm in one step at most (%@)", slide.slide / 60, slide.slideWhen)),
            Line(isGood: all.allSatisfy(\.isSame), text: "getting about is the same on both sides"),
        ]
    }

    /// Everybody kicks everybody else through both edges, and then plays on. And how often it happens in real rounds.
    private static func edge(_ everyone: [FighterKit]) async -> [Line] {
        struct Found: Sendable { var tries = 0, through = 0, over = 0, long: Float = 0, off: Float = 0, hips: Float = 0, joint: Float = 0, hipsWhen = "", isIn = 0, rounds = 0, breaks = 0 }
        let all = await withTaskGroup(of: Found.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                var found = Found()
                for i in 0..<2 {
                    var match = Match([everyone[a], everyone[b]], rules: Match.Rules(width: 615), sway: 0), began: Int?, last = match.fighters.map { $0.onScreen($0.outside($0.body.place(.hips))).x }, high = [Float(0), 0], limbs: [[simd_float3]]?
                    match.stage(distance: 200)
                    found.tries += 1
                    for tick in 0..<700 {
                        if tick == 20 { match.rehearse(by: i) }
                        match.tick([[], []])
                        let isOn = match.arena.breach != nil
                        if isOn, began == nil { began = tick; found.through += 1 }
                        let now = match.fighters.map { $0.onScreen($0.outside($0.body.place(.hips))).x - match.shift }, heights = match.fighters.map { $0.body.place(.hips).y }
                        // The picture moves on by itself while the next desktop comes in. Apart from that nobody jumps.
                        if let breach = match.arena.breach, breach.stage != .pan, breach.clock > 0.02, tick > 30 { for n in 0..<2 where !(breach.stage == .entrance && breach.clock < 0.05) {
                            let step = max(abs(now[n] - last[n]), abs(heights[n] - high[n]))
                            if step > found.hips { (found.hips, found.hipsWhen) = (step, "\(match.fighters[n].kit.figure.id) in \(breach.stage): \(match.fighters[n].summary)") }
                        } }
                        let spots = match.fighters.map { one in Self.jointsThatJump.map { one.outside(one.body.place($0)) - one.outside(one.body.place(.hips)) } }
                        if isOn, let breach = match.arena.breach, breach.clock > 0.06, let old = limbs { for n in 0..<2 { for k in spots[n].indices { found.joint = max(found.joint, simd_distance(spots[n][k], old[n][k])) } } }
                        limbs = spots
                        (last, high) = (now, heights)
                        if let start = began, !isOn {
                            found.over += 1
                            found.long = max(found.long, Float(tick - start) / 60)
                            if match.fighters.allSatisfy({ abs($0.onScreen($0.root).x) < 307 && !$0.isDown }) { found.isIn += 1 }
                            began = .max
                            break
                        }
                    }
                }
                var match = Match([everyone[a], everyone[b]], rules: Match.Rules(wins: 2, width: 615)), one = Brain(.hard, seed: UInt64(a * 10 + b + 3)), two = Brain(.hard, seed: UInt64(a * 10 + b + 73))
                for _ in 0..<9000 {
                    if case .over = match.phase { break }
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    if match.events.contains(where: { if case .edgeBreaks = $0.kind { true } else { false } }) { found.breaks += 1 }
                }
                found.rounds = match.round
                return found
            } } } }
            return await group.reduce(into: [Found]()) { $0.append($1) }
        }
        func sum(_ path: KeyPath<Found, Int>) -> Int { all.map { $0[keyPath: path] }.reduce(0, +) }
        let worst = all.max { $0.hips < $1.hips }!, tries = sum(\.tries), often = 100 * Double(sum(\.breaks)) / Double(max(sum(\.rounds), 1))
        return [
            Line(isGood: sum(\.through) == tries && sum(\.over) == tries && sum(\.isIn) == tries, text: String(format: "a kick goes through the edge, and both are on the next desktop: %d of %d, %d end, %d stand inside, %.1f s at most", sum(\.through), tries, sum(\.over), sum(\.isIn), all.map(\.long).max() ?? 0)),
            Line(isGood: worst.hips < 16 && all.allSatisfy { $0.joint < 42 }, text: String(format: "nobody jumps on the way there: %.1f cm in one step at most (%@), and %.0f for a hand or a foot", worst.hips, worst.hipsWhen, all.map(\.joint).max() ?? 0)),
            Line(isGood: (4...40).contains(often), text: String(format: "it stays something special: in %.0f%% of %d rounds", often, sum(\.rounds))),
        ]
    }

    /// Everybody stomps and chooses every one of their apps in turn.
    private static func stomp(_ everyone: [FighterKit]) -> [Line] {
        var right = 0, all = 0, slow = 0, high: Float = 0, hidden = 0, close: Float = .infinity, own: Float = .infinity, waits: [Int] = [], isHurtOut = true, isBack = true
        for (n, kit) in everyone.enumerated() {
            for number in 1...9 {
                var match = Match([kit, everyone[(n + 1) % 6]], loadouts: [loadout(n), loadout(n + 2)]), since = 0, isPicked = false, last = match.events
                match.stage(distance: 300)
                for tick in 0..<400 {
                    last = match.events
                    let isChoosing = match.isChoosing(0)
                    since = isChoosing ? since + 1 : since
                    if since == 24, isChoosing, let ring = match.arena.rings.first {
                        // The moment somebody looks at them.
                        if match.pace < 0.08 { slow += 1 }
                        let places = ring.slots.indices.compactMap { ring.place($0)?.place }
                        hidden += ring.slots.count - places.count
                        for a in places.indices { for b in places.indices where a < b { close = min(close, simd_distance(simd_float2(places[a].x, places[a].y), simd_float2(places[b].x, places[b].y))) } }
                        for rod in match.hull(0).rods { for place in places { own = min(own, simd_distance(rod.nearest(to: place), place) - rod.radius) } }
                    }
                    match.tick([tick == 20 ? .app : since == 25 && isChoosing ? .pick(number) : [], []])
                    if number == 1, CommandLine.arguments.contains("--why"), case .handling(.stomp, _, _) = match.fighters[0].state { let f = match.fighters[0]; print(String(format: "WHY  stomp %@ %d heel %.1f toe %.1f", kit.figure.id, tick - 20, f.outside(f.body.place(kit.rig.soles[2])).y, f.outside(f.body.place(kit.rig.soles[3])).y)) }
                    if match.events.contains(where: { if case .stomp = $0.kind { true } else { false } }) {
                        let one = match.fighters[0], foot = one.outside(one.body.place(one.kit.rig.soles[2])).y
                        high = max(high, abs(foot))
                        waits.append(tick - 20)
                    }
                    if !isPicked, let id = match.fighters[0].tool?.id, let thing = match.arena.things.first(where: { $0.id == id }) {
                        isPicked = true
                        if thing.kind == .tile(owner: 0, slot: number - 1) { right += 1 }
                    }
                }
                _ = last
                all += 1
                if !match.arena.rings.isEmpty || match.pace < 1 { isBack = false }
            }
            // Hit in the middle of choosing: nothing is taken, and time goes on.
            var match = Match([kit, everyone[(n + 1) % 6]], loadouts: [loadout(n), loadout(n + 2)])
            match.stage(distance: 300)
            for tick in 0..<300 {
                match.tick([tick == 20 ? .app : [], []])
                if match.isChoosing(0), match.pace < 0.08 { match.putDown(0, .back) }
            }
            if match.fighters[0].tool != nil || match.pace < 1 { isHurtOut = false }
        }
        return [
            Line(isGood: right == all && isBack, text: "every number brings its own app into the hand: \(right) of \(all), and time goes on afterwards"),
            Line(isGood: high < 4, text: String(format: "the floor shakes when the heel is down: %.1f cm above it at most, after %.2f to %.2f s", high, Double(waits.min() ?? 0) / 60, Double(waits.max() ?? 0) / 60)),
            Line(isGood: slow == all && hidden == 0 && close > 15 && own > 8, text: String(format: "all apps can be seen while time is slow: %d of %d, %.0f cm apart at least, and %.0f cm from the own body", slow, all, close, own)),
            Line(isGood: isHurtOut, text: "whoever is hit while choosing gets nothing"),
        ]
    }

    /// Whether a human body could do it: every joint of every fighter in real rounds.
    private static func joints(_ everyone: [FighterKit]) async -> [Line] {
        typealias Asked = [(joint: String, share: Float, when: String)]
        let all = await withTaskGroup(of: Asked.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                let anatomy = everyone[a].library.anatomy
                var match = Match([everyone[a], everyone[b]], loadouts: [loadout(a + b), loadout(a * 3 + b + 4)], rules: Match.Rules(wins: 1, width: 615)), one = Brain(.hard, seed: UInt64(a * 10 + b + 1)), two = Brain(.hard, seed: UInt64(a * 10 + b + 71))
                var asked: Asked = [], came = ["", ""], now = ["", ""]
                for _ in 0..<1500 {
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    for (i, fighter) in match.fighters.enumerated() {
                        let kind = String(fighter.summary.prefix { $0 != "(" && $0 != " " })
                        if !now[i].hasPrefix(kind) { came[i] = now[i] }
                        now[i] = fighter.summary
                        var pose = fighter.pose
                        let worst = anatomy.settle(&pose).all.max { $0.1 < $1.1 }!
                        asked.append((worst.0, worst.1, "\(fighter.kit.figure.id): \(fighter.summary) after \(came[i])"))
                    }
                }
                return asked
            } } } }
            return await group.reduce(into: Asked()) { $0 += $1 }
        }
        let over = all.filter { $0.share > 1.08 }, worst = all.max { $0.share < $1.share }!, share = 100 * Double(over.count) / Double(max(all.count, 1))
        if CommandLine.arguments.contains("--why") { for one in over.sorted(by: { $0.share > $1.share }).prefix(14) { print(String(format: "WHY  %.2f ", one.share) + one.joint + " " + one.when) } }
        return [Line(isGood: share < 1 && worst.share < 1.6, text: String(format: "joints only go as far as joints go: one is beyond that for %.2f%% of the time, and by %.0f%% at most (%@ of %@)", share, max(worst.share - 1, 0) * 100, worst.joint, worst.when))]
    }

    /// The same fight twice, with the sides swapped. Everything has to happen just the same, only the other way round. Counting who wins
    /// takes hundreds of rounds to find what this finds at once.
    private static func sides(_ everyone: [FighterKit]) async -> [Line] {
        let found = await withTaskGroup(of: String?.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                // Without apps, because how a dropped tile bounces is up to chance.
                var one = Match([everyone[a], everyone[b]], rules: Match.Rules(wins: 1), sway: 0), two = Match([everyone[b], everyone[a]], rules: Match.Rules(wins: 1), sway: 0)
                var x = Brain(.hard, seed: UInt64(a * 10 + b + 1)), y = Brain(.hard, seed: UInt64(a * 10 + b + 71)), u = y, v = x
                for _ in 0..<1500 {
                    one.tick([x.buttons(for: 0, in: one), y.buttons(for: 1, in: one)])
                    two.tick([u.buttons(for: 0, in: two), v.buttons(for: 1, in: two)])
                    for i in 0..<2 {
                        let p = one.fighters[i], q = two.fighters[1 - i], off = max(simd_distance(p.root, q.root), abs(p.health - q.health), Bone.allCases.map { simd_distance(p.body.place($0), q.body.place($0)) }.max()!)
                        if off > 0.05 { return "\(everyone[a].figure.id) and \(everyone[b].figure.id) at \(one.ticks): \(one.fighters[0].summary), \(one.fighters[1].summary)" }
                    }
                }
                return nil
            } } } }
            return await group.reduce(into: [String]()) { if let one = $1 { $0.append(one) } }
        }
        if CommandLine.arguments.contains("--why") { for one in found { print("WHY  not the same: \(one)") } }
        return [Line(isGood: found.isEmpty, text: "the left and the right side are the same: \(36 - found.count) of 36 fights with the sides swapped are exact mirror images\(found.first.map { " (\($0))" } ?? "")")]
    }

    /// Whether anything goes through anything, measured on the real skin as it is drawn, and whether keeping it out makes anything jump.
    private static func solid(_ everyone: [FighterKit]) async -> [Line] {
        let skin = await SkinCheck.fights(everyone, count: 12), calm = await SkinCheck.twitches(everyone, count: 12, isQuiet: true)
        let own = skin.share(of: "own", over: 3), other = skin.share(of: "the other's", over: 3), held = skin.share(of: "held", over: 3), touch = skin.share(of: "own forearm in head", over: 1.5)
        return [
            Line(isGood: own < 1.5 && touch < 1.5, text: String(format: "no arm or leg is in the own body: more than three centimetres for %.1f%% of the time, and a hand in the face for %.1f%%", own, touch)),
            Line(isGood: other < 2.5, text: String(format: "nobody goes through the other one: more than three centimetres for %.1f%% of the time", other)),
            Line(isGood: held < 1, text: String(format: "what they hold is solid as well: more than three centimetres in somebody for %.1f%% of the time", held)),
            Line(isGood: calm.shakes < 1.6 && calm.jumps < 2, text: String(format: "nothing twitches because of it: back and forth for %.1f%% of the time, jerked for %.1f%%, and %.2f ms for a picture", calm.shakes, calm.jumps, calm.time)),
        ]
    }

    // MARK: What it looks like

    /// What makes a fight look like one: bodies stay out of each other, a hit moves whoever takes it, there is room between the
    /// two, and nobody swings at nothing. Measured in real rounds between computer players.
    private static func look(_ everyone: [FighterKit]) async -> [Line] {
        struct Sight: Sendable {
            var ticks = 0, through = 0, legs = 0, depth: [Float] = [], gaps: [Float] = [], light: [Float] = [], heavy: [Float] = [], blows = 0, wasted = 0, repeated = 0, crossed = 0, blind = 0, why: [String: Int] = [:]
            mutating func add(_ other: Sight) {
                ticks += other.ticks; through += other.through; legs += other.legs; depth += other.depth; gaps += other.gaps; light += other.light; heavy += other.heavy
                blows += other.blows; wasted += other.wasted; repeated += other.repeated; crossed += other.crossed; blind += other.blind; why.merge(other.why) { $0 + $1 }
            }
        }
        let all = await withTaskGroup(of: Sight.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                var sight = Sight(), match = Match([everyone[a], everyone[b]], rules: Match.Rules(wins: 1, width: 615)), one = Brain(.hard, seed: UInt64(a * 10 + b + 1)), two = Brain(.hard, seed: UInt64(a * 10 + b + 71))
                var last: [(id: Blow.ID?, time: Float)] = [(nil, 0), (nil, 0)], row = [0, 0], previous: [Blow.ID?] = [nil, nil], sinceTouch = [99, 99], hits: [(tick: Int, who: Int, from: Float, isHeavy: Bool)] = []
                _ = round(&match, &one, &two) { match in
                    guard match.phase == .fighting else { return }
                    let f = match.fighters
                    sight.ticks += 1
                    for i in 0..<2 {
                        sinceTouch[i] += 1
                        if let attack = f[i].attack {
                            if attack.hasTouched, sinceTouch[i] > 90 { sinceTouch[i] = 0 }
                            if attack.blow.id != last[i].id || f[i].time < last[i].time {
                                sight.blows += 1
                                // Nobody there to be hit, or nowhere near.
                                if f[1 - i].isDown || match.distance > 260 { sight.wasted += 1; sight.why["wasted \(attack.blow.id.rawValue) \(f[1 - i].isDown ? f[1 - i].summary.prefix(7) : "far \(Int(match.distance / 20) * 20)")", default: 0] += 1 }
                                // Long enough under way to be seen, and not there yet.
                                if let other = f[1 - i].attack, !other.hasTouched, f[1 - i].time < f[1 - i].startup(other.blow) { sight.crossed += 1; if f[1 - i].time > 0.2 { sight.blind += 1 } }
                                row[i] = attack.blow.id == previous[i] ? row[i] + 1 : 1
                                if row[i] >= 3 { sight.repeated += 1; sight.why["repeated \(f[i].kit.figure.id) \(attack.blow.id.rawValue)", default: 0] += 1 }
                                previous[i] = attack.blow.id
                            }
                            last[i] = (attack.blow.id, f[i].time)
                        } else { last[i] = (nil, 0); if sinceTouch[i] < 90 { sinceTouch[i] = 99 } }
                    }
                    for event in match.events {
                        if case .hit(_, let force, _, _) = event.kind, !f[1 - event.who].isDown { hits.append((match.ticks, 1 - event.who, f[1 - event.who].onScreen(f[1 - event.who].root).x, force > 1.05)) }
                    }
                    for hit in hits where match.ticks == hit.tick + (hit.isHeavy ? 36 : 20) && !f[hit.who].isDown {
                        let moved = (f[hit.who].onScreen(f[hit.who].root).x - hit.from) * -f[hit.who].facing
                        if hit.isHeavy { sight.heavy.append(moved) } else { sight.light.append(moved) }
                    }
                    guard !f[0].isDown, !f[1].isDown else { return }
                    if f[0].isReady, f[1].isReady { sight.gaps.append(match.distance) }
                    // The limb that has just hit is where it should be.
                    let (depth, who) = match.entanglement
                    if depth > 4 {
                        if who.contains("trunk") || who.contains("head") { sight.through += 1 } else { sight.legs += 1 }
                        func kind(_ one: Fighter) -> String { String(one.summary.prefix { $0 != "(" && $0 != " " }) }
                        if CommandLine.arguments.contains("--why") { sight.why["inside \(who.replacingOccurrences(of: "Pet.Side.", with: "")) while \(kind(f[0])) and \(kind(f[1]))", default: 0] += 1 }
                        if CommandLine.arguments.contains("--places") {
                            let one = match.hull(0).rods[0].a, two = match.hull(1).rods[0].a
                            print("PLACE gap \(Int(match.distance)) roots \(Int(f[0].onScreen(f[0].root).z)) \(Int(f[1].onScreen(f[1].root).z)) hips \(Int(one.z)) \(Int(two.z)) apart \(Int(two.x - one.x)) depth \(Int(depth)) \(who) \(kind(f[0])) \(kind(f[1]))")
                        }
                    }
                    sight.depth.append(depth)
                }
                return sight
            } } } }
            return await group.reduce(into: Sight()) { $0.add($1) }
        }
        if CommandLine.arguments.contains("--why") { for (what, count) in all.why.sorted(by: { $0.value > $1.value }).prefix(40) { print("WHY \(count) \(what)") }; print("WHY of \(all.blows) blows") }
        func middle(_ values: [Float]) -> Float { values.isEmpty ? 0 : values.sorted()[values.count / 2] }
        func share(_ n: Int, _ of: Int) -> Double { 100 * Double(n) / Double(max(of, 1)) }
        let depth = all.depth.sorted(), deep = depth[depth.count * 99 / 100]
        return [
            Line(isGood: share(all.through, all.depth.count) < 1 && share(all.legs, all.depth.count) < 2 && deep < 8, text: String(format: "bodies stay out of each other: something in a trunk or a head for %.1f%% of the time, legs in legs for %.1f%%, %.0f cm deep in the worst hundredth", share(all.through, all.depth.count), share(all.legs, all.depth.count), deep)),
            Line(isGood: middle(all.light) > 14 && middle(all.heavy) > 45, text: String(format: "a hit drives the other one back: %.0f cm for a light one, %.0f cm for a heavy one", middle(all.light), middle(all.heavy))),
            Line(isGood: (130...230).contains(middle(all.gaps)), text: String(format: "there is room between them: %.0f cm when nobody is attacking", middle(all.gaps))),
            Line(isGood: share(all.wasted, all.blows) < 1.5, text: String(format: "nobody swings at nothing: %.1f%% of the blows had nobody in front of them", share(all.wasted, all.blows))),
            Line(isGood: share(all.blind, all.blows) < 8, text: String(format: "they watch each other: %.0f%% of the blows started into one that could be seen coming, %.0f%% at the same time", share(all.blind, all.blows), share(all.crossed - all.blind, all.blows))),
            Line(isGood: share(all.repeated, all.blows) < 3, text: String(format: "they mix it up: %.1f%% of the blows were the third same one in a row", share(all.repeated, all.blows))),
        ]
    }

    /// Every way of going down and getting up again, for everybody. Nobody hangs in the air on the way, and nobody sinks in.
    private static func falls(_ everyone: [FighterKit]) -> [Line] {
        var ticks = 0, hanging = 0, sunk = 0, worst = "nobody", most: Float = 0
        for kit in everyone { for kind in MotionSet.Drop.allCases {
            var match = Match([everyone[0], kit]), last: Float?
            match.stage(distance: 200)
            for _ in 0..<20 { match.tick([[], []]) }
            match.putDown(1, kind)
            for _ in 0..<300 {
                match.tick([[], []])
                let one = match.fighters[1]
                guard one.isDown else { break }
                let low = Hull.lowest(of: one.body, one.kit.rig, chest: one.kit.chestDepth, belly: one.kit.bellyDepth) * one.kit.rig.size
                ticks += 1
                // In a jump or a fall the lowest part is on its way up or down. Something that stays up there hangs.
                if low > 5, let last, abs(low - last) < 0.5 { hanging += 1; if low > most { (most, worst) = (low, "\(kit.figure.id), \(kind)") } }
                if low < -7 { sunk += 1 }
                last = low
            }
        } }
        return [Line(isGood: Double(hanging) / Double(ticks) < 0.01 && Double(sunk) / Double(ticks) < 0.02, text: String(format: "falls end on the floor: hanging above it for %.1f%% of the time (%@), in it for %.1f%%", 100 * Double(hanging) / Double(ticks), worst, 100 * Double(sunk) / Double(ticks)))]
    }

    /// Everybody jumps at everybody else, a little earlier or later, so that one or both are hit in the air. From there on only gravity
    /// takes them down.
    private static func flights(_ everyone: [FighterKit]) async -> [Line] {
        struct Flight: Sendable { var offs: [Float] = [], most: Float = 0, when = "", falls = 0 }
        let all = await withTaskGroup(of: Flight.self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                var flight = Flight()
                for (late, blow) in [(0, Blow.ID.flyingKick), (5, .flyingKick), (10, .flyingKick), (16, .flyingKick), (8, .highKick), (12, .highKick)] {
                    var match = Match([everyone[a], everyone[b]]), isHit = [false, false]
                    var before: [(height: Float, speed: Float, took: Float, steps: Int)] = [(0, 0, 1, 0), (0, 0, 1, 0)]
                    match.stage(distance: 250)
                    for tick in 0..<110 {
                        if tick == 20 { match.strike(1, .flyingKick) }
                        if tick == 20 + late { match.strike(0, blow) }
                        let up = match.fighters.map(\.isInAir)
                        match.tick([[], []])
                        for i in 0..<2 {
                            let one = match.fighters[i], took = match.pace / 60, height = middle(of: one), speed = (height - before[i].height) / max(took, 1e-4)
                            if up[i], one.isDropping, !isHit[i] { isHit[i] = true; flight.falls += 1 }
                            let isUp = Hull.lowest(of: one.body, one.kit.rig, chest: one.kit.chestDepth, belly: one.kit.bellyDepth) > 6
                            before[i].steps = isUp ? before[i].steps + 1 : 0
                            if isHit[i], before[i].steps > 2 {
                                let off = abs(speed - before[i].speed + 981 * (took + before[i].took) / 2)
                                flight.offs.append(off)
                                if off > flight.most { (flight.most, flight.when) = (off, "\(one.kit.figure.id) by \(match.fighters[1 - i].kit.figure.id), \(one.summary)") }
                            }
                            (before[i].height, before[i].speed, before[i].took) = (height, speed, took)
                        }
                    }
                }
                return flight
            } } } }
            return await group.reduce(into: [Flight]()) { $0.append($1) }
        }
        let offs = all.flatMap(\.offs).sorted(), worst = all.max { $0.most < $1.most }!
        if CommandLine.arguments.contains("--why") { for one in all.sorted(by: { $0.most > $1.most }).prefix(36) { print(String(format: "WHY  air %.0f ", one.most) + one.when) } }
        // And whoever jumps by themselves comes down the same way. Nobody hangs there, and nobody is pulled down.
        var strange: [String] = [], jumps = 0
        for kit in everyone { for id in Blow.ID.allCases where kit.style.blows.contains(id) {
            var match = Match([kit, everyone[0]]), heights: [Float] = [], isUp: [Bool] = []
            match.stage(distance: 420)
            for tick in 0..<120 {
                if tick == 20 { match.strike(0, id) }
                match.tick([[], []])
                let one = match.fighters[0]
                heights.append(middle(of: one))
                isUp.append(tick > 20 && Hull.lowest(of: one.body, one.kit.rig, chest: one.kit.chestDepth, belly: one.kit.bellyDepth) > 4)
            }
            var start = 0
            while start < isUp.count {
                var end = start
                while end < isUp.count, isUp[end] { end += 1 }
                if end - start >= 8 {
                    // How strong gravity was, from how long it took and how high it went.
                    let time = Float(end - start - 1) / 60, rise = heights[(start + end) / 2] - (heights[start] + heights[end - 1]) / 2, pull = 8 * rise / (time * time) / 981
                    jumps += 1
                    if pull < 0.7 || pull > 1.25 { strange.append(String(format: "%@ %@: %.2f", kit.figure.id, id.rawValue, pull)) }
                }
                start = max(end, start + 1)
            }
        } }
        guard !offs.isEmpty else { return [Line(isGood: false, text: "in the air only gravity pulls: nobody was hit there")] }
        return [
            Line(isGood: offs[offs.count * 9 / 10] < 30 && worst.most < 200, text: String(format: "in the air only gravity pulls: in %d falls %.0f cm/s off in a step typically, %.0f in the worst tenth, %.0f at most (%@)", all.map(\.falls).reduce(0, +), offs[offs.count / 2], offs[offs.count * 9 / 10], worst.most, worst.when)),
            Line(isGood: strange.isEmpty && jumps > 0, text: "jumps go up and down the way gravity wants it, and nobody hovers: \(jumps - strange.count) of \(jumps)\(strange.isEmpty ? "" : " (\(strange.joined(separator: ", ")))")"),
        ]
    }

    // MARK: Fair

    /// Everybody against everybody, on both sides, with apps, played by the computer.
    private static func balance(_ everyone: [FighterKit], games: Int) async -> [Line] {
        struct Tally: Sendable { var wins = [0, 0], ticks = 0, rounds = 0, hits = 0, blocks = 0, draws = 0, why: [[String: (Int, Int, Float)]] = [[:], [:]] }
        let results = await withTaskGroup(of: (Int, Int, Tally).self) { group in
            for a in everyone.indices { for b in everyone.indices { group.addTask { await RoomyThread.result {
                var tally = Tally()
                for game in 0..<games {
                    let seed = UInt64(a * 1000 + b * 100 + game * 2)
                    var match = Match([everyone[a], everyone[b]], loadouts: [loadout(a * 7 + b + game), loadout(a + b * 5 + game * 3 + 2)], rules: Match.Rules(wins: 1, width: 615)), one = Brain(.hard, seed: seed + 1), two = Brain(.hard, seed: seed + 2)
                    var last: [Blow.ID?] = [nil, nil], times: [Float] = [0, 0], health = match.fighters.map(\.health)
                    let isCurious = CommandLine.arguments.contains("--why")
                    let winner = round(&match, &one, &two) { match in
                        if isCurious {
                            // How often everybody throws what, how often it lands, and what it takes.
                            for i in 0..<2 {
                                let f = match.fighters[i]
                                if let attack = f.attack, attack.blow.id != last[i] || f.time < times[i] { tally.why[i][attack.blow.id.rawValue, default: (0, 0, 0)].0 += 1 }
                                (last[i], times[i]) = (f.attack?.blow.id, f.time)
                                let lost = health[1 - i] - match.fighters[1 - i].health
                                if lost > 0 { let name = f.attack?.blow.id.rawValue ?? "apps"; tally.why[i][name, default: (0, 0, 0)].1 += 1; tally.why[i][name, default: (0, 0, 0)].2 += lost }
                            }
                            health = match.fighters.map(\.health)
                        }
                        for event in match.events {
                            if case .hit = event.kind { tally.hits += 1 }
                            if case .blocked = event.kind { tally.blocks += 1 }
                        }
                    }
                    if let winner { tally.wins[winner] += 1 } else { tally.draws += 1 }
                    tally.ticks += match.ticks
                    tally.rounds += 1
                }
                return (a, b, tally)
            } } } }
            var all: [(Int, Int, Tally)] = []
            for await one in group { all.append(one) }
            return all
        }
        var won = Array(repeating: 0.0, count: everyone.count), played = won, left = 0.0, right = 0.0, ticks = 0, rounds = 0, hits = 0, blocks = 0
        for (a, b, tally) in results {
            won[a] += Double(tally.wins[0]); won[b] += Double(tally.wins[1])
            played[a] += Double(tally.wins.reduce(0, +)); played[b] += Double(tally.wins.reduce(0, +))
            left += Double(tally.wins[0]); right += Double(tally.wins[1])
            ticks += tally.ticks; rounds += tally.rounds; hits += tally.hits; blocks += tally.blocks
        }
        if CommandLine.arguments.contains("--why") {
            // The same blow from the left and from the right.
            var sides: [[String: (Int, Int, Float)]] = [[:], [:]]
            for (_, _, tally) in results { for i in 0..<2 { sides[i].merge(tally.why[i]) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) } } }
            func rate(_ i: Int, _ name: String) -> Double { let one = sides[i][name] ?? (0, 0, 0); return 100 * Double(one.1) / Double(max(one.0, 1)) }
            for name in sides[0].keys.sorted(by: { abs(rate(0, $0) - rate(1, $0)) > abs(rate(0, $1) - rate(1, $1)) }) where name != "apps" {
                print(String(format: "SIDE %@: left %d thrown %.0f%% land %.0f, right %d thrown %.0f%% land %.0f", name, sides[0][name]?.0 ?? 0, rate(0, name), sides[0][name]?.2 ?? 0, sides[1][name]?.0 ?? 0, rate(1, name), sides[1][name]?.2 ?? 0))
            }
            print("SIDE all: left \(Int(sides[0].values.reduce(0) { $0 + $1.2 })), right \(Int(sides[1].values.reduce(0) { $0 + $1.2 }))")
            for (n, one) in everyone.enumerated() {
                var all: [String: (Int, Int, Float)] = [:], rounds = 0
                for (a, b, tally) in results { for (i, who) in [a, b].enumerated() where who == n { rounds += tally.rounds; all.merge(tally.why[i]) { ($0.0 + $1.0, $0.1 + $1.1, $0.2 + $1.2) } } }
                print("WHY \(one.figure.id) takes \(Int(all.values.reduce(0) { $0 + $1.2 } / Float(max(rounds, 1)))) a round: " + all.sorted { $0.value.2 > $1.value.2 }.map { String(format: "%@ %.1f thrown %.0f%% land %.1f", $0.key, Double($0.value.0) / Double(rounds), 100 * Double($0.value.1) / Double(max($0.value.0, 1)), $0.value.2 / Float(rounds)) }.joined(separator: ", "))
                print("WHY \(one.figure.id) beats " + everyone.indices.map { m in let games = results.filter { $0.0 == n && $0.1 == m }.map { $0.2.wins } + results.filter { $0.0 == m && $0.1 == n }.map { [$0.2.wins[1], $0.2.wins[0]] }; let w = games.reduce(0) { $0 + $1[0] }, all = games.reduce(0) { $0 + $1[0] + $1[1] }; return "\(everyone[m].figure.id) \(w * 100 / max(all, 1))%" }.joined(separator: ", "))
            }
        }
        let shares = zip(won, played).map { 100 * $0 / max($1, 1) }, side = 100 * left / max(left + right, 1), length = Double(ticks) / Double(rounds) / 60, landed = Double(hits) / Double(rounds)
        return [
            Line(isGood: shares.allSatisfy { (33...67).contains($0) }, text: "nobody is too strong: " + zip(everyone, shares).map { String(format: "%@ %.0f%%", $0.figure.name, $1) }.joined(separator: ", ")),
            Line(isGood: (46...54).contains(side), text: String(format: "both sides are equal: the left one wins %.0f%% of %d rounds", side, rounds)),
            Line(isGood: (15...50).contains(length) && landed > 8, text: String(format: "a round is a real fight: %.0f s, %.0f hits and %.0f blocks", length, landed, Double(blocks) / Double(rounds))),
        ]
    }

    /// Better opponents have to win more often.
    private static func ladder(_ everyone: [FighterKit]) async -> [Line] {
        var lines: [Line] = []
        for (one, two) in [(Brain.Skill.normal, Brain.Skill.easy), (.hard, .normal), (.expert, .hard)] {
            let games = 180, wins = await withTaskGroup(of: Int.self) { group in
                for game in 0..<games { group.addTask { await RoomyThread.result {
                    let isFirst = game % 2 == 0
                    var match = Match([everyone[game % 6], everyone[(game * 5 + 1) % 6]], loadouts: [loadout(game), loadout(game + 5)], rules: Match.Rules(wins: 1, width: 615)), a = Brain(isFirst ? one : two, seed: UInt64(game * 2 + 11)), b = Brain(isFirst ? two : one, seed: UInt64(game * 2 + 12))
                    return round(&match, &a, &b) == (isFirst ? 0 : 1) ? 1 : 0
                } } }
                return await group.reduce(0, +)
            }
            lines.append(Line(isGood: wins * 100 / games >= 58, text: "\(one.name) beats \(two.name) \(wins * 100 / games)% of the time"))
        }
        return lines
    }

    // MARK: Always the same

    private static func sum(_ match: Match, _ start: UInt64 = 1469598103934665603) -> UInt64 {
        var sum = start
        func mix(_ value: Float) { sum = (sum ^ UInt64(value.bitPattern)) &* 1099511628211 }
        for one in match.fighters { mix(one.health); mix(one.energy); mix(one.root.x); mix(one.root.z); for bone in Bone.allCases { let place = one.body.place(bone); mix(place.x); mix(place.y); mix(place.z) } }
        for thing in match.arena.things { mix(thing.place.x); mix(thing.place.y) }
        return sum
    }

    /// The same buttons have to lead to the same fight, or nobody could play over a network.
    private static func same(_ everyone: [FighterKit]) -> [Line] {
        func play() -> UInt64 {
            var total: UInt64 = 1469598103934665603
            for game in 0..<6 {
                var match = Match([everyone[game % 6], everyone[(game * 5 + 2) % 6]], loadouts: [loadout(game), loadout(game + 3)], rules: Match.Rules(wins: 2)), dice = Dice(seed: UInt64(game + 1)), held: [Buttons] = [[], []], left = [0, 0]
                match.wait()
                for _ in 0..<2500 {
                    if match.phase == .waiting { match.begin() }
                    for i in 0..<2 {
                        left[i] -= 1
                        if left[i] <= 0 { left[i] = dice.count(3, 20); held[i] = Buttons(rawValue: UInt16(dice.count(0, 255))).union(.pick(dice.count(0, 9))) }
                    }
                    match.tick(held)
                }
                total = sum(match, total)
            }
            // The same with two computer players, so that a film can be compared with the one from before.
            for game in 0..<3 {
                var match = Match([everyone[game], everyone[game + 3]], rules: Match.Rules(wins: 1)), one = Brain(.hard, seed: UInt64(game + 1)), two = Brain(.hard, seed: UInt64(game + 51))
                for _ in 0..<2000 { match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)]) }
                total = sum(match, total)
            }
            return total
        }
        let first = play(), second = play()
        return [Line(isGood: first == second, text: "the same buttons make the same fight, every time (\(String(first, radix: 16)), which has to be the same in every run)")]
    }

    /// Two Macs with a slow line between them.
    private static func duel(_ everyone: [FighterKit]) -> [Line] {
        var lines: [Line] = []
        for (delay, jitter) in [(1, 1), (3, 2), (6, 4), (12, 6)] {
            var match = Match([everyone[0], everyone[3]], loadouts: [loadout(2), loadout(7)], rules: Match.Rules(wins: 2, seconds: 20)), dice = Dice(seed: 77)
            match.wait()
            var duels = [Duel(match, side: 0), Duel(match, side: 1)], brains = [Brain(.hard, seed: 5), Brain(.hard, seed: 6)], post: [(at: Int, to: Int, tick: Int, buttons: Buttons, lead: Int)] = [], order = [0, 0], held = 0, steps = 0, rounds = 0
            for frame in 0..<3000 {
                for i in 0..<2 {
                    // One of the two starts a little later.
                    if i == 1, frame < 20 { continue }
                    for one in post where one.to == i && one.at <= frame { duels[i].hear(one.tick, one.buttons, lead: one.lead) }
                    post.removeAll { $0.to == i && $0.at <= frame }
                    if duels[i].isWaiting, duels[1 - i].isWaiting {
                        for n in 0..<2 { duels[n].begin() }
                    }
                    let result = duels[i].step(brains[i].buttons(for: i, in: duels[i].now))
                    if duels[i].isHeldUp { held += 1 }
                    steps += 1
                    if let send = result.send {
                        order[1 - i] = max(order[1 - i], frame + delay + dice.count(0, jitter))
                        post.append((order[1 - i], 1 - i, send.tick, send.buttons, send.lead))
                    }
                }
            }
            rounds = duels[0].now.round
            let both = Set(duels[0].checks.keys).intersection(duels[1].checks.keys), agree = both.filter { duels[0].checks[$0] == duels[1].checks[$0] }.count, slow = Double(held) / Double(steps)
            lines.append(Line(isGood: agree == both.count && both.count > 15 && rounds > 1 && (delay > 6 || slow < 0.05), text: String(format: "two Macs %d to %d ms apart see the same fight: %d of %d checks agree over %d rounds, held up %.0f%% of the time", delay * 1000 / 60, (delay + jitter) * 1000 / 60, agree, both.count, rounds, slow * 100)))
        }
        return lines
    }

    // MARK: Everything else

    private static func ghost(_ everyone: [FighterKit]) -> [Line] {
        var habits = Habits()
        for game in 0..<10 {
            var match = Match([everyone[0], everyone[(game % 5) + 1]], loadouts: [loadout(game), loadout(game + 5)], rules: Match.Rules(wins: 1)), one = Brain(.hard, seed: UInt64(game * 2 + 1)), two = Brain(.hard, seed: UInt64(game * 2 + 2)), watcher = HabitWatcher(habits, side: 0)
            _ = round(&match, &one, &two) { watcher.watch($0) }
            watcher.finish()
            habits = watcher.habits
        }
        func wins(_ skill: Brain.Skill) -> Int {
            (0..<30).reduce(0) { won, game in
                var match = Match([everyone[0], everyone[(game % 5) + 1]], loadouts: [loadout(game), loadout(game + 5)], rules: Match.Rules(wins: 1)), ghost = GhostBrain(habits, seed: UInt64(game + 50)), other = Brain(skill, seed: UInt64(game + 90))
                while match.ticks < 9000 {
                    if case .decided(let winner) = match.phase { return won + (winner == 0 ? 1 : 0) }
                    match.tick([ghost.buttons(for: 0, in: match), other.buttons(for: 1, in: match)])
                }
                return won
            }
        }
        let size = (try? JSONEncoder().encode(habits).count) ?? 0, easy = wins(.easy) * 100 / 30, expert = wins(.expert) * 100 / 30
        return [
            Line(isGood: habits.isReady && size < 8000, text: "a ghost learns from \(habits.fights) fights and takes up \(size) bytes"),
            Line(isGood: easy >= 45 && easy > expert + 20, text: "it fights back: it beats Easy \(easy)% of the time and Expert \(expert)%"),
        ]
    }

    /// Every power does something, and leaves nobody stuck.
    private static func powers(_ everyone: [FighterKit]) -> [Line] {
        var idle: [String] = [], stuck: [String] = []
        func attempt(_ name: String, _ slots: [AppSlot], _ act: (Int, inout Match) -> Void) {
            var match = Match([everyone[0], everyone[3]], loadouts: [Fighter.Loadout(slots: slots), Fighter.Loadout(slots: slots)], rules: Match.Rules(seconds: nil)), still = match
            match.stage(distance: 220)
            still.stage(distance: 220)
            var did = false
            for tick in 0..<1300 {
                act(tick, &match)
                match.tick([[], []])
                still.tick([[], []])
                if tick > 60 { did = did || !match.arena.zones.isEmpty || !match.arena.flyers.isEmpty || !match.arena.drops.isEmpty }
                if tick > 60, tick < 500 { for i in 0..<2 { did = did || abs(match.fighters[i].health - still.fighters[i].health) > 1 || simd_distance(match.fighters[i].root, still.fighters[i].root) > 12 || match.fighters[i].status != still.fighters[i].status } }
            }
            if !did { idle.append(name) }
            if !match.fighters.allSatisfy(\.isReady) { stuck.append(name) }
        }
        for power in AppPower.allCases {
            attempt(power.name, [AppSlot(bundleID: "app.\(power.rawValue)", name: power.name, power: power)]) { tick, match in
                if tick == 4 { match.order(0, .take(slot: 0)) }
                if tick == 58 { match.order(0, .cast(power)) }
            }
        }
        for power in MacPower.allCases { attempt(power.name, []) { tick, match in if tick == 70 { match.strike(0, .jab) }; if tick == 130 { match.order(0, .invoke(power)) } } }
        return [
            Line(isGood: idle.isEmpty, text: "all \(AppPower.allCases.count) app powers and \(MacPower.allCases.count) Mac powers do something" + (idle.isEmpty ? "" : ", but not \(idle.joined(separator: ", "))")),
            Line(isGood: stuck.isEmpty, text: "twenty seconds later everybody can move again" + (stuck.isEmpty ? "" : ", but not after \(stuck.joined(separator: ", "))")),
        ]
    }

    private static func bosses(_ everyone: [FighterKit], games: Int) async -> [Line] {
        func wins(_ boss: Boss, _ skill: Brain.Skill) async -> (won: Int, ended: Int) {
            let body = everyone.first { $0.figure.id == boss.figure } ?? everyone[3]
            return await withTaskGroup(of: (Int, Int).self) { group in
                for game in 0..<games { group.addTask { await RoomyThread.result {
                    var match = Match([everyone[game % 6], body], loadouts: [loadout(game), loadout(game + 4)], rules: Match.Rules(wins: 1, seconds: boss == .update ? 40 : boss == .meeting ? 90 : 75, width: 615, boss: boss)), me = Brain(skill, seed: UInt64(game + 1)), them = Brain(.hard, seed: UInt64(game + 31))
                    guard let winner = round(&match, &me, &them) else { return (0, 0) }
                    return (winner == 0 ? 1 : 0, 1)
                } } }
                return await group.reduce((0, 0)) { ($0.0 + $1.0, $0.1 + $1.1) }
            }
        }
        var lines: [Line] = []
        for boss in Boss.allCases {
            let expert = await wins(boss, .expert), normal = await wins(boss, .normal), share = (expert.won * 100 / games, normal.won * 100 / games)
            lines.append(Line(isGood: expert.ended + normal.ended >= games * 2 - 1 && (30...85).contains(share.0) && share.1 < 45, text: "\(boss.name) can be beaten, but not by everyone: Expert wins \(share.0)% and Normal \(share.1)%"))
        }
        return lines
    }

    private static func training(_ everyone: [FighterKit]) -> [Line] {
        var match = Match([everyone[0], everyone[3]], rules: Match.Rules(seconds: nil, isTraining: true)), brain = Brain(.expert, seed: 4), least: Float = 100
        for _ in 0..<6000 {
            match.tick([brain.buttons(for: 0, in: match), []])
            least = min(least, match.fighters[1].health)
        }
        return [Line(isGood: match.phase == .fighting && least >= 1 && least < 60, text: "training never ends, whatever is done to the other one (\(match.phase), \(least))")]
    }
}

private nonisolated extension SIMD4<Int> { var parts: (Int, Int, Int, Int) { (x, y, z, w) } }
#endif
