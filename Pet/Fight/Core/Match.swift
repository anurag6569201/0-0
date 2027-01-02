import simd

/// Something that happened in a fight, for the eyes and ears. The fight itself does not depend on any of it.
nonisolated struct FightEvent: Sendable {
    enum Kind: Sendable {
        /// An arm or a leg going fast.
        case whoosh(force: Float)
        case hit(Recoil.Zone, force: Float, isLeg: Bool, isCounter: Bool)
        case blocked(force: Float, isLeg: Bool)
        case step(force: Float)
        case bodyFall(speed: Float)
        case wall(speed: Float)
        case knockout
        /// A hand closes round something, and lets go of it.
        case takes(thing: Int)
        /// A heel against the floor, with everything behind it.
        case stomp
        /// The edge of the screen gives way a little, somebody is thrown against it, and it bursts.
        case edgeCracks(Int), edgeHit, edgeBreaks
        case throwsThing(thing: Int)
        /// Something hard against the floor or against a body.
        case knock(speed: Float)
        case cracks(thing: Int)
        case breaks(Thing)
        case appPower(AppPower)
        case macPower(MacPower)
        case forceQuit
        case lands(Arena.Drop.Kind, isHit: Bool)
        /// Something large and flat on the floor.
        case flaps(force: Float)
        case call(Call)
    }
    enum Call: Equatable, Sendable { case round(Int), fight, knockout, timeUp, draw, wins(Int), takesMatch(Int) }

    let kind: Kind
    /// On screen: centimetres from the middle of the arena, x to the right and z towards the viewer.
    let place: simd_float3
    /// Whose doing it is.
    let who: Int
    var way = simd_float3.zero
}

/// Two fighters, the rules, and what happens when their bodies meet.
///
/// It only depends on the buttons and its own state, so the same buttons always lead to the same fight. That makes it
/// possible to replay one, to test one without showing it, and to play on two Macs at once.
nonisolated struct Match: Sendable {
    struct Rules: Codable, Hashable, Sendable {
        /// Rounds it takes to win.
        var wins = 2
        /// Seconds in a round. Nil goes on until someone is down.
        var seconds: Float? = 60
        /// How wide the arena is, in centimetres.
        var width: Float = 840
        /// Nobody loses health.
        var isTraining = false
        /// The one on the right is a boss.
        var boss: Boss?
    }

    enum Phase: Equatable, Sendable {
        /// Nothing has begun yet.
        case waiting
        /// The fighters get ready and the round is called.
        case ready
        case fighting
        /// The round is decided. Nil is a draw.
        case decided(winner: Int?)
        case over(winner: Int)
    }

    static let step: Float = 1.0 / 60
    /// How much of its damage a blow does. Less makes for longer rounds.
    private static let harm: Float = 0.98

    let rules: Rules
    var fighters: [Fighter]
    var arena = Arena()
    /// What each side held down when they last chose an app, and what of it does not count as a blow yet.
    var chosenWith: [Buttons] = [[], []]
    var muffled: [Buttons] = [[], []]
    private(set) var phase = Phase.ready
    /// Seconds in this phase, as they pass for whoever is watching.
    private(set) var clock: Float = 0
    private(set) var timeLeft: Float
    private(set) var round = 1
    private(set) var wins = [0, 0]
    private(set) var ticks = 0
    private(set) var events: [FightEvent] = []
    /// How many blows in a row have landed on each side.
    private(set) var combo = [0, 0]
    /// How much health each side has lost to the blows in a row.
    private(set) var comboDamage: [Float] = [0, 0]
    /// How fast time passes. A heavy blow holds it up for a moment.
    private(set) var pace: Float = 1
    private var slow: (pace: Float, left: Float)?
    /// What a boss keeps track of.
    var bossClock: Float = 0
    var bossHealth: Float = 100
    var sinceBossWasHurt: Float = 0
    var bossLives = 2
    /// Who has shown already what they think of the result.
    private var hasReacted = [false, false]

    private var half: Float { rules.width / 2 }
    /// As far as a body can fall. What is nearer to the viewer looks bigger, so this is a little short of the edge.
    private var walls: ClosedRange<Float> { (-half + 24)...(half - 24) }
    private static let startDistance: Float = 105
    static var startMark: Float { startDistance }
    /// Nobody stands nearer to the edge of the screen than this, so that the leg behind is still to be seen.
    private static let margin: Float = 54

    /// `sway` is how many seconds the one on the right is ahead in their stance, so that two of them do not move in step.
    init(_ kits: [FighterKit], loadouts: [Fighter.Loadout] = [Fighter.Loadout(), Fighter.Loadout()], rules: Rules = Rules(), sway: Float = 1.7) {
        self.rules = rules
        timeLeft = rules.seconds ?? 99
        fighters = [Fighter(kits[0], facing: 1, at: Self.startDistance, loadout: loadouts[0]), Fighter(kits[1], facing: -1, at: Self.startDistance, loadout: loadouts[1], sway: sway)]
        say(.round(1))
    }

    private mutating func say(_ call: FightEvent.Call) { events.append(FightEvent(kind: .call(call), place: .zero, who: 0)) }
    private mutating func note(_ kind: FightEvent.Kind, at place: simd_float3, by who: Int, way: simd_float3 = .zero) {
        events.append(FightEvent(kind: kind, place: fighters[who].onScreen(place) - simd_float3(shift, 0, 0), who: who, way: fighters[who].onScreen(way)))
    }

    /// The same for what is not seen from a fighter's side: `on` is a place on screen.
    mutating func tell(_ kind: FightEvent.Kind, at place: simd_float3, by who: Int, isSeenByFighter: Bool = false, on spot: simd_float3? = nil) {
        events.append(FightEvent(kind: kind, place: spot ?? (isSeenByFighter ? fighters[who].onScreen(place) : place), who: who))
    }
    mutating func pause(_ pace: Float, for time: Float) { hold(pace, for: time) }

    /// The round is over for `loser`.
    mutating func end(_ loser: Int, by winner: Int, at place: simd_float3) {
        disarm(loser)
        fighters[loser].lose()
        hold(0.2, for: 1.15)
        note(.knockout, at: place, by: winner)
        finish(winner: winner, by: .knockout)
    }

    /// The body of fighter `i`, where it is on the stage.
    func hull(_ i: Int) -> Hull {
        let one = fighters[i]
        return Hull(one.body, one.kit.rig, chest: one.kit.chestDepth, belly: one.kit.bellyDepth) { one.onScreen(one.outside($0)) }
    }

    /// The same where it is drawn.
    func seenHull(_ i: Int) -> Hull {
        let one = fighters[i], off = simd_float3(0, 0, one.depth)
        return Hull(one.body, one.kit.rig, chest: one.kit.chestDepth, belly: one.kit.bellyDepth) { one.onScreen(one.outside($0)) + off }
    }

    /// The opponent's root, as fighter `i` sees it from where it stands.
    func away(from i: Int) -> simd_float3 { Fighter.across(fighters[1 - i].root) - fighters[i].root }
    var distance: Float { away(from: 0).z }

    // MARK: One sixtieth of a second

    mutating func tick(_ buttons: [Buttons]) {
        if ticks > 0 { events.removeAll(keepingCapacity: true) }
        ticks += 1
        if let wish = arena.breach?.pace {
            pace += (wish - pace) * 0.55
        } else if arena.rings.contains(where: \.isChoosing) {
            pace += (Ring.pace - pace) * 0.4
        } else if let now = slow {
            pace += (now.pace - pace) * 0.6
            slow = now.left > Self.step ? (now.pace, now.left - Self.step) : nil
        } else {
            pace += (1 - pace) * 0.3
            if pace > 0.995 { pace = 1 }
        }
        let dt = Self.step * pace
        clock += Self.step
        advancePhase(dt)

        let isFighting = phase == .fighting && arena.breach == nil
        let buttons = choose(isFighting ? buttons : [[], []])
        for i in 0..<2 {
            if !isFighting { fighters[i].forgetTaps() }
            fighters[i].listen(buttons[i], deltaTime: Self.step)
        }
        let ways = [away(from: 0), away(from: 1)], threats = [isThreatened(0), isThreatened(1)]
        for i in 0..<2 { aim(i) }
        for i in 0..<2 {
            let had = fighters[i].attack?.hasWhooshed ?? true
            fighters[i].act(towards: ways[i], threat: threats[i], isFighting: isFighting, mark: isFighting ? nil : mark(of: i), deltaTime: dt)
            if !had, let attack = fighters[i].attack, fighters[i].time > fighters[i].startup(attack.blow) - 0.1 {
                fighters[i].update { $0.hasWhooshed = true }
                note(.whoosh(force: attack.blow.force), at: fighters[i].root + simd_float3(0, 110, 40), by: i)
            }
        }
        runBreach(dt)
        runArena(dt)
        runBoss(dt)
        keepApart(dt)
        for i in 0..<2 {
            fighters[i].settle(walls: walls, deltaTime: dt)
            if let landed = fighters[i].footing.landed { note(.step(force: landed.force), at: fighters[i].footing[landed.side].now.ball, by: i) }
            if let place = fighters[i].thud { note(.bodyFall(speed: 420), at: place, by: i) }
            if let impact = fighters[i].ragdoll?.impact { note(.bodyFall(speed: impact.speed), at: impact.place, by: i) }
        }
        sortLegs(dt)
        reachOut()
        // Everything in three steps for both at once. So each one acts on the other as they both were, and nobody is first.
        let isOut = arena.breach.map { $0.stage != .kick } ?? false, intents = isOut ? [nil, nil] : [intent(0), intent(1)]
        for i in 0..<2 { if let intent = intents[i] { correct(i, by: intent.wish, limb: intent.blow.limb, deltaTime: dt) } }
        var landed: [(i: Int, contact: Contact, attack: Fighter.Attack)] = []
        for i in 0..<2 { if let intent = intents[i], let attack = fighters[i].attack, let contact = contact(i, intent) { landed.append((i, contact, attack)) } }
        if let first = landed.first {
            let before = fighters
            // Should both go down in the same moment, it is whoever had more left that stands.
            if landed.count == 2, before[1].health > before[0].health { landed.swapAt(0, 1) }
            land(landed.count == 2 ? landed[0].i : first.i, landed[0].contact, landed[0].attack, before)
            if landed.count == 2, phase == .fighting { land(landed[1].i, landed[1].contact, landed[1].attack, before) }
        }
        moveBoards(dt)
        for i in 0..<2 where !fighters[i].isReeling && !fighters[i].isDown { combo[i] = 0; comboDamage[i] = 0 }
    }

    private func isThreatened(_ i: Int) -> Bool {
        guard let attack = fighters[1 - i].attack, !attack.hasTouched else { return false }
        let other = fighters[1 - i], reach = (other.kit.reach(of: attack.blow, with: other.tool?.shape)?.spot.z ?? 80) + other.travelLeft + attack.blow.lunge
        return other.time < other.startup(attack.blow) + attack.blow.active / 60 && distance < reach + 62
    }

    /// Bodies do not pass through each other, and nobody leaves the arena.
    private mutating func keepApart(_ dt: Float) {
        guard arena.breach == nil else { return }
        let isLow = [fighters[0].isDown, fighters[1].isDown]
        let size = (fighters[0].kit.rig.size + fighters[1].kit.rig.size) / 2
        // Whoever lies on the floor takes up as much room as their legs do.
        let room = isLow[0] != isLow[1] ? max(fighters[isLow[0] ? 0 : 1].stretch + 26, 47) : 47 * size, least = room, gap = distance
        if !isLow[0], !isLow[1] { untangle(dt) }
        if gap < least, !(isLow[0] && isLow[1]) {
            // Someone on the floor stays there, and the other one steps back.
            let give: [Float] = isLow[0] ? [0, 1] : isLow[1] ? [1, 0] : [0.5, 0.5], most = (isLow[0] || isLow[1] ? 190 : 330) * dt
            for i in 0..<2 { fighters[i].root.z -= min(least - gap, most) * give[i] }
        }
        // Getting up takes some room. At the edge of the screen that can only be on the inner side.
        // And nobody falls so far that they cannot be seen.
        for i in 0..<2 where fighters[i].isDropping {
            let least = -half + 112, last = fighters[i].rootBefore.z
            if fighters[i].root.z < least { fighters[i].root.z = max(fighters[i].root.z, min(last, least)) }
        }
        for i in 0..<2 where fighters[i].isRising {
            let edge = half - 95, place = fighters[i].root.z, last = abs(fighters[i].rootBefore.z)
            if abs(place) > edge { fighters[i].root.z = min(abs(place), max(last - 38 * dt, edge)) * (place < 0 ? -1 : 1) }
        }
        for i in 0..<2 where !fighters[i].isDown {
            let edge = -half + Self.margin, most = 420 * dt, last = fighters[i].rootBefore.z
            if fighters[i].root.z < edge {
                let speed = -fighters[i].shove.z
                // Nobody gets past the edge. Whoever has just got up out there comes back in little by little.
                fighters[i].root.z = last >= edge - 0.1 ? edge : max(fighters[i].root.z, min(last + min(max((edge - last) * 5, 30), 170) * dt, edge))
                if speed > 120, fighters[i].isReeling {
                    note(.wall(speed: speed), at: fighters[i].root + simd_float3(0, 110, -20), by: i)
                    fighters[i].recoil.hit(.chest, way: .ahead, force: min(speed / 260, 1.2))
                    fighters[i].shove.z = speed * 0.18
                }
            }
            // With the back to the wall there is nowhere to go, so the other one has to give way.
            let short = 47 * size - distance
            if short > 0, fighters[i].root.z <= edge + 0.5, !isLow[1 - i] { fighters[1 - i].root.z -= min(short, most) }
            if fighters[i].root.z > half - Self.margin { fighters[i].root.z = max(half - Self.margin, min(fighters[i].root.z, last) - 170 * dt) }
        }
    }

    /// Where the limb that hits is in the other body, if it is.
    private func meets(_ i: Int, _ limb: Blow.Limb) -> (place: simd_float3, zone: Recoil.Zone, bone: Bone)? {
        let mine = hull(i).rods.filter { rod in
            switch limb {
            case .foot(let side), .shin(let side): rod.part == .shin(side) || rod.part == .foot(side)
            case .knee(let side): rod.part == .thigh(side)
            case .fist(let side), .elbow(let side): rod.part == .foreArm(side)
            case .bothFists: rod.part == .foreArm(.left) || rod.part == .foreArm(.right)
            case .tool: false
            }
        }
        var best: (depth: Float, place: simd_float3, zone: Recoil.Zone, bone: Bone)?
        for (n, theirs) in hull(1 - i).rods.prefix(3).enumerated() { for rod in mine {
            guard let overlap = Hull.overlap(rod, theirs), overlap.depth > max(best?.depth ?? 0, 1.5) else { continue }
            // On the surface of the other body, and seen from the one who hits.
            let spot = theirs.nearest(to: (rod.a + rod.b) / 2) + overlap.out * theirs.radius
            best = (overlap.depth, simd_float3(-spot.z, spot.y, fighters[i].facing * spot.x), n == 2 ? .head : n == 1 ? .chest : .belly, n == 2 ? .head : n == 1 ? .spine2 : .spine)
        } }
        return best.map { ($0.place, $0.zone, $0.bone) }
    }

    /// Whether this part of a body is on its way to hit, or has just done so. Then it goes by its own rules.
    private func isHitting(_ i: Int, _ part: Hull.Part) -> Bool {
        guard let attack = fighters[i].attack else { return false }
        let limb = attack.blow.limb, lands = fighters[i].startup(attack.blow)
        guard limb.isLeg ? part.leg == limb.side : part.isArm else { return false }
        return fighters[i].time < lands + (attack.hasTouched ? 0.22 : attack.blow.active / 60)
    }

    /// In close, the legs of the one who is nearer to the viewer stay in front of those of the other one. So they never have to pass
    /// through each other to change places.
    private mutating func sortLegs(_ dt: Float) {
        guard distance < 190, !fighters[0].isDown, !fighters[1].isDown else { return }
        let hulls = [seenHull(0), seenHull(1)]
        // Whoever has stepped round the other one is on the other side for now, and far enough away.
        guard hulls[0].rods[0].a.z > hulls[1].rods[0].a.z - 7 else { return }
        var need: Float = 0
        for a in hulls[0].rods where a.part.leg != nil && !isHitting(0, a.part) { for b in hulls[1].rods where b.part.leg != nil && !isHitting(1, b.part) {
            guard let (one, two, far) = Hull.nearestOnScreen(a, b), far < a.radius + b.radius else { continue }
            let thick = a.radius + b.radius + 2.5, deep = (thick * thick - far * far).squareRoot()
            need = max(need, deep - (one - two))
        } }
        guard need > 0.1 else { return }
        for i in 0..<2 { fighters[i].makeRoom(min(need / 2, 110 * dt)) }
    }

    /// Moves the two apart as far as their bodies need it, arms and legs included.
    private mutating func untangle(_ dt: Float) {
        let one = hull(0), two = hull(1), apart = simd_float3(0, 0, 2 * Fighter.leastAside)
        var deepest: Float = 0
        // Arms go past each other, and legs are kept apart by `sortLegs`. They are drawn at least this far to the side of each other. Which
        // one is nearer to the viewer, and how far apart they really are drawn, must not matter here.
        for a in one.rods where !isHitting(0, a.part) { for b in two.rods where !isHitting(1, b.part) && !(a.part.isArm && b.part.isArm) && !(a.part.leg != nil && b.part.leg != nil) {
            func depth(_ off: simd_float3) -> Float { Hull.overlap(Hull.Rod(part: a.part, a: a.a + off, b: a.b + off, radius: a.radius), b)?.depth ?? 0 }
            // Arms give a little.
            deepest = max(deepest, (depth(apart) + depth(-apart)) / 2 - (a.part.isArm || b.part.isArm ? 3 : 0))
        } }
        guard deepest > 0.2 else { return }
        // Whoever has just been hit gives way, and whoever is hitting stands firm.
        func firmness(_ i: Int) -> Float { fighters[i].isReeling ? 0.1 : fighters[i].attack != nil ? 1 : 0.55 }
        let firm = [firmness(0), firmness(1)], share = firm[1] / (firm[0] + firm[1]), step = min(deepest, 300 * dt)
        // Straight back, each one the way they came.
        fighters[0].root.z -= step * share
        fighters[1].root.z -= step * (1 - share)
    }

    // MARK: Blows

    private struct Contact {
        let place: simd_float3
        let zone: Recoil.Zone
        let bone: Bone
        let way: simd_float3
        let isBlocked: Bool
    }

    /// Measures up the distance while the blow is still on its way.
    private mutating func aim(_ i: Int) {
        guard let attack = fighters[i].attack, !attack.hasTouched, let reach = fighters[i].kit.reach(of: attack.blow, with: fighters[i].tool?.shape) else { return }
        let me = fighters[i], lands = me.startup(attack.blow)
        guard me.time < lands * 0.6 else { return }
        let facing = simd_quatf(angle: me.yaw, axis: .up), end = me.root + facing.act(simd_float3(0, 0, me.travelLeft)) + facing.act(reach.spot)
        guard let mark = mark(for: attack.blow, by: i, near: end, way: facing.act(reach.way)) else { return }
        // Reaching up or down takes some of the reach, so it has to be from nearer by.
        let length = (attack.blow.limb.isLeg ? me.kit.rig.legLength + 12 : me.kit.rig.armLength + 3) * me.kit.rig.size, rise = min(abs(mark.place.y - end.y), length * 0.8)
        let nearer = (length - sqrt(length * length - rise * rise)) * 1.25, short = mark.place.z - end.z + attack.covered + nearer + (attack.blow.isRound ? 11 : 4)
        fighters[i].update { $0.gap = min(max(short, -30), attack.blow.lunge * me.kit.rig.size + nearer + 4) }
    }

    /// The nearest place on the other body that this blow is meant for.
    private func mark(for blow: Blow, by i: Int, near spot: simd_float3, way: simd_float3) -> (place: simd_float3, zone: Recoil.Zone, bone: Bone, middle: simd_float3, radius: Float)? {
        let other = fighters[1 - i], rig = other.kit.rig, size = rig.size
        func seen(_ place: simd_float3) -> simd_float3 { Fighter.across(other.outside(place)) }
        let from = -way.flat.unit(or: .ahead), thick = FighterKit.thickness(of: blow.limb)
        switch blow.level {
        case .high:
            let middle = seen(simd_mix(other.body.place(.head), other.body.place(rig.crown), simd_float3(repeating: 0.36))), radius = 8.6 * size
            return (middle + from * (radius + thick * 0.55), .head, .head, middle, radius)
        case .mid:
            let low = seen(other.body.place(.hips)), high = seen(other.body.place(.spine2)), share = Ease.clamp((spot.y - low.y) / max(high.y - low.y, 1))
            let middle = simd_mix(low, high, simd_float3(repeating: share)), depth = other.kit.bellyDepth + (other.kit.chestDepth - other.kit.bellyDepth) * share
            // Broader than deep.
            let across = from.x / 1.35, radius = depth * size / max(sqrt(across * across + from.z * from.z), 0.3)
            return (middle + from * (radius + thick * 0.55), share > 0.55 ? .chest : .belly, share > 0.55 ? .spine2 : share > 0.2 ? .spine : .hips, middle, radius)
        case .low:
            // The leg that is nearer.
            let legs = Side.allCases.map { side -> (simd_float3, Side) in
                let knee = seen(other.body.place(side.leg)), ankle = seen(other.body.place(side.foot))
                return (simd_mix(ankle, knee, simd_float3(repeating: Ease.clamp((spot.y - ankle.y) / max(knee.y - ankle.y, 1)) * 0.8 + 0.1)), side)
            }
            guard let leg = legs.min(by: { $0.0.z < $1.0.z }) else { return nil }
            let radius = rig.radius(of: leg.1.leg, 0.6) * size
            return (leg.0 + from * (radius + thick * 0.55), .legs, leg.1.leg, leg.0, radius)
        }
    }

    /// What a blow is up to in this step: how far the limb should be from where its movement has it, and what it is meant for.
    private struct Intent {
        let blow: Blow
        var wish = simd_float3.zero
        var target: (mark: (place: simd_float3, zone: Recoil.Zone, bone: Bone, middle: simd_float3, radius: Float), way: simd_float3, isBlocked: Bool, isWithin: Bool)?
    }

    /// Works out how to bring a blow on to its mark.
    private func intent(_ i: Int) -> Intent? {
        guard let attack = fighters[i].attack, let reach = fighters[i].kit.reach(of: attack.blow, with: fighters[i].tool?.shape) else { return nil }
        let me = fighters[i], blow = attack.blow, lands = me.startup(blow), ends = lands + blow.active / 60 / me.style.quickness
        let facing = simd_quatf(angle: me.yaw, axis: .up), way = facing.act(reach.way)
        guard me.time > lands - 0.12, let natural = me.strikingPoint else { return nil }
        var intent = Intent(blow: blow)

        if attack.hasTouched {
            // Stays where it hit for a moment, then lets go.
            guard let touch = attack.touch else { return nil }
            let other = fighters[1 - i], held = 1 - Ease.ramp(me.time, lands + 0.05, lands + 0.18)
            let place = Fighter.across(other.outside(other.body.place(touch.bone) + other.body.turn(touch.bone).act(touch.place)))
            // What it has touched may have come right up to the one who hits. Nobody folds an arm up for that.
            let way = place - natural
            intent.wish = way * (held * (1 - Ease.ramp(simd_length(way), 22, 40)))
            return intent
        }
        guard fighters[1 - i].canBeHit, me.time < ends else { return intent }
        let isOnTime = me.time >= lands
        let expected = isOnTime ? natural : me.root + facing.act(simd_float3(0, 0, me.travelLeft + attack.gap - attack.covered)) + facing.act(reach.spot)
        guard var mark = mark(for: blow, by: i, near: expected, way: way) else { return nil }
        // Nothing stops a blow that has been given every right.
        let isBlocked = fighters[1 - i].status.vault > 0 || fighters[1 - i].blocks(blow.level) && me.status.sudo <= 0
        // The arms are in front of what they protect.
        if isBlocked { mark.place += -way.flat.unit(or: .ahead) * 8 }
        let error = mark.place - expected, size = me.kit.rig.size
        // Anyone aims higher at someone tall and lower at someone short. A head that ducks away is another matter.
        let isLevel = blow.level == .high ? error.y > (fighters[1 - i].isDucked ? -12 : -40) * size && error.y < 62 * size : abs(error.y) < 52 * size
        let isWithin = abs(error.x) < (blow.isRound ? 46 : 23) * size && isLevel && error.z < 15 * size && error.z > -52 && !(blow.level == .low && fighters[1 - i].isJumping)
        // Nobody folds up an arm or a leg all the way because the other one is too near. It hits with whatever part of it gets there first.
        let near: (Float, Float) = blow.limb.isLeg ? (30, 50) : blow.isRound ? (16, 34) : (26, 42)
        var share = isWithin ? Ease.ramp(me.time, lands - 0.11, lands) * (1 - Ease.ramp(-error.z, near.0 * size, near.1 * size)) * (1 - Ease.ramp(simd_length(error), 34 * size, 56 * size)) : 0
        if blow.isRound, !blow.limb.isLeg { share *= 1 - Ease.ramp(abs(error.x), 16 * size, 34 * size) }
        intent.wish = (mark.place - (isOnTime ? natural : expected)).limited(to: 44) * share
        if isOnTime { intent.target = (mark, way, isBlocked, isWithin) }
        return intent
    }

    /// Whether the blow has got there, now that both are where they are in this step.
    private func contact(_ i: Int, _ intent: Intent) -> Contact? {
        guard let (mark, way, isBlocked, isWithin) = intent.target, let now = fighters[i].strikingPoint else { return nil }
        let me = fighters[i], blow = intent.blow, thick = FighterKit.thickness(of: blow.limb)
        // Without help it still hits whatever it goes through on the way.
        let before = me.outside(FighterKit.point(of: blow.limb, me.bodyBefore, me.kit.rig, tool: me.tool.map { ($0.shape, me.tilt) })), path = now - before, t = Ease.clamp(simd_dot(mark.middle - before, path) / max(simd_length_squared(path), 1e-3))
        let nearest = min(simd_distance(before + path * t, mark.middle), simd_distance(now, mark.middle))
        // Whatever part of the limb meets the trunk or the head has hit, also where nobody aimed.
        if nearest >= mark.radius + thick + 1.5, !(isWithin && simd_distance(now, mark.place) < 9), blow.level != .low, !blow.limb.isTool, let met = meets(i, blow.limb) {
            return Contact(place: met.place, zone: met.zone, bone: met.bone, way: (way + simd_float3(0, 0, 0.55)).unit(or: .ahead), isBlocked: isBlocked)
        }
        // An elbow or a knee cannot be guided, so being near is good enough.
        let isShort: Bool = switch blow.limb { case .elbow, .knee: true; default: false }
        guard (isWithin && simd_distance(now, mark.place) < (isShort ? 24 : 9)) || nearest < mark.radius + thick + 1.5 else { return nil }
        return Contact(place: now, zone: mark.zone, bone: mark.bone, way: (way + simd_float3(0, 0, 0.55)).unit(or: .ahead), isBlocked: isBlocked)
    }

    private mutating func correct(_ i: Int, by wish: simd_float3, limb: Blow.Limb, deltaTime dt: Float) {
        // No faster than an arm or a leg can change its mind.
        let last = fighters[i].attack?.aim ?? .zero, before = fighters[i].attack?.aimSpeed ?? .zero, time = max(dt, 1.0 / 240) * 60, left = wish - last
        // In centimetres for every sixtieth of a second: how fast it may go to still stop in time, and how much faster than before.
        let wanted = (left / time).limited(to: min(20, (2 * 6.5 * simd_length(left)).squareRoot() + 0.3)), speed = before + (wanted - before).limited(to: 6.5 * time), way = last + speed * time
        fighters[i].update { $0.aim = way; $0.aimSpeed = speed }
        guard simd_length_squared(way) > 0.01 else { return }
        let change = simd_quatf(angle: -fighters[i].yaw, axis: .up).act(way) / fighters[i].kit.rig.size
        fighters[i].adjust { pose, body, rig in
            switch limb {
            case .fist, .bothFists, .tool:
                // Up on the toes, or down in the knees.
                let lift = min(max(change.y * 0.25, -6), 8)
                Adjust.raise(by: lift, except: nil, &pose, &body, rig)
                let left = change - simd_float3(0, lift, 0)
                /// Not nearer to the shoulder than it can hit from.
                func move(_ side: Side) {
                    let root = body.place(side.arm), hand = body.place(side.hand), way = hand + left - root, least = min(rig.armLength * 0.58, simd_distance(hand, root))
                    Adjust.moveHand(side, by: simd_length(way) < least ? root + way.unit(or: .ahead) * least - hand : left, &pose, &body, rig)
                }
                if limb.isTool { move(.right) } else if case .fist(let side) = limb { move(side) } else { Side.allCases.forEach(move) }
            case .foot(let side), .shin(let side):
                // The hips help with the height, as far as the other leg lets them.
                let lift = min(max(change.y * 0.3, -9), 5)
                Adjust.raise(by: lift, except: side, &pose, &body, rig)
                // Not nearer to the hip than the leg can kick from.
                let root = body.place(side.upLeg), foot = body.place(side.foot), goal = foot + change - simd_float3(0, lift, 0), least = min(rig.legLength * 0.52, simd_distance(foot, root))
                Adjust.moveFoot(side, by: (simd_distance(goal, root) < least ? root + (goal - root).unit(or: .ahead) * least : goal) - foot, &pose, &body, rig)
                // A leg that is swept away goes to the floor, and the foot behind it only as far as that.
                let low = rig.soles[(side.rawValue * 2)...(side.rawValue * 2 + 1)].map { body.place($0).y }.min() ?? 0
                if low < 0 { Adjust.moveFoot(side, by: simd_float3(0, -low, 0), &pose, &body, rig) }
            case .elbow, .knee: break
            }
        }
    }

    /// `before` are the two as they were when it landed.
    private mutating func land(_ i: Int, _ contact: Contact, _ attack: Fighter.Attack, _ before: [Fighter]) {
        let o = 1 - i, blow = attack.blow, me = before[i], them = before[o]
        // What the other one feels, in their own view.
        let way = Fighter.across(contact.way), spot = Fighter.across(contact.place)
        let joint = them.body.place(contact.bone), local = them.body.turn(contact.bone).inverse.act(them.inside(spot) - joint)
        fighters[i].update { $0.hasTouched = true; $0.touch = (contact.bone, local) }

        if contact.isBlocked {
            if blow.limb.isTool { wear(i) }
            if them.tool != nil, blow.force > 0.9 { wear(o) }
            fighters[i].status.sudo = 0
            if them.status.vault <= 0 { fighters[o].cover(for: blow.blockStun / 60, push: blow.push * 0.55, way: way, force: blow.force * 0.7) }
            // Kicking a wall of arms also moves the one who kicks.
            fighters[i].shove.z -= blow.push * 0.2 / Fighter.shortShove
            fighters[i].energy = min(fighters[i].energy + 1.5, 100)
            fighters[o].energy = min(fighters[o].energy + 2.5, 100)
            hold(0.35, for: 0.02 + 0.02 * blow.force)
            note(.blocked(force: blow.force, isLeg: blow.limb.isLeg), at: contact.place, by: i, way: contact.way)
            return
        }

        let isCounter = them.attack.map { !$0.hasTouched && them.time < them.startup($0.blow) + $0.blow.active / 60 } ?? false
        let isInAir = them.isDown, count = combo[o]
        combo[o] += 1
        // What was built goes into this one blow.
        let isBuilt = me.status.built > 0, fade = pow(0.84, Float(count)) * (isInAir ? 0.6 : 1)
        var damage = blow.damage * Self.harm * me.style.power / them.style.toughness * (isCounter ? 1.2 : 1) * fade
        if isBuilt { damage = damage * 2 + 4 }
        damage *= bossShare(attacker: i)
        if me.status.night > 0 { damage *= 1.15 }
        (fighters[i].status.built, fighters[i].status.sudo) = (0, 0)
        (fighters[o].status.building, fighters[o].status.healing, fighters[o].status.trapped, fighters[o].status.frozen) = (0, 0, 0, 0)
        if blow.limb.isTool { wear(i) }
        comboDamage[o] += damage
        fighters[o].health = max(fighters[o].health - damage, rules.isTraining ? 1 : 0)
        if rules.isTraining, fighters[o].health <= 1 { fighters[o].health = 100 }
        fighters[i].energy = min(fighters[i].energy + damage * 0.9, 100)
        fighters[o].energy = min(fighters[o].energy + damage * 0.7, 100)
        note(.hit(contact.zone, force: blow.force, isLeg: blow.limb.isLeg, isCounter: isCounter), at: contact.place, by: i, way: contact.way)

        let force = min(blow.force * (isCounter ? 1.15 : 1) * (isBuilt ? 1.5 : 1), 2.4)
        if fighters[o].health <= 0, bossComesBack(o) {
            knockDown(o, by: blow, way: way, spot: spot, zone: contact.zone, force: force, isFinal: false)
            hold(0.2, for: 0.5)
            return
        }
        if fighters[o].health <= 0 {
            knockDown(o, by: blow, way: way, spot: spot, zone: contact.zone, force: force, isFinal: true)
            end(o, by: i, at: contact.place)
            return
        }
        if strain(o, by: blow, force: force) {
            _ = fighters[o].drop(.flying, push: 120, isMirrored: way.x > 0)
            breakThrough(by: i)
            return
        }
        hold(0.1, for: 0.03 + 0.035 * force)
        var effect = blow.effect
        // Running into it is as bad as swinging into it.
        if isCounter || them.isRunning, effect == .flinch { effect = .stagger }
        // Nobody lands on their feet after being hit in the middle of a jump.
        if isInAir || isBuilt || them.isInAir { effect = .floor }
        // A long string of blows ends on the floor.
        if count >= 4, effect != .trip { effect = .floor }
        if effect != .flinch { disarm(o) }
        switch effect {
        case .floor, .trip:
            knockDown(o, by: blow, way: way, spot: spot, zone: contact.zone, force: force, isFinal: false)
        case .flinch, .stagger:
            let isHeavy = effect == .stagger
            let kind: Fighter.Hurt.Kind = switch contact.zone {
            case .belly: isHeavy ? .folded : .flinch
            case .legs: .buckled
            default: isHeavy ? .rocked : .flinch
            }
            let hurt = Fighter.Hurt(kind: kind, zone: contact.zone, force: isHeavy ? max(force, 1.2) : force, aside: blow.isRound ? way.x : 0)
            // A recorded body already gives way by itself. This only adds the direction of this one blow.
            fighters[o].recoil.hit(contact.zone, way: way, force: them.kit.part(for: hurt) == nil ? force : force * 0.4)
            fighters[o].reel(hurt, for: (blow.stun + (isCounter ? 5 : 0) + (isHeavy ? 4 : 0)) / 60, push: simd_float3(way.x * blow.push * 0.25, 0, -blow.push))
        }
    }

    private mutating func knockDown(_ o: Int, by blow: Blow, way: simd_float3, spot: simd_float3, zone: Recoil.Zone, force: Float, isFinal: Bool) {
        let kind: MotionSet.Drop = switch blow.id {
        case .sweep, .longSweep: .swept
        case .slam, .smash: .seat
        case .uppercut: .flying
        // A long kick sends them off, a blow to the head takes the lights out, and everything else folds them up.
        default: blow.push >= 90 || force > 1.95 && zone != .head ? .flying : zone != .head ? .seat : isFinal && blow.isRound ? .face : .back
        }
        // A body that is falling already is left to gravity.
        if fighters[o].drop(kind, push: 45 + blow.push * 0.9, isMirrored: way.x > 0) { return }
        var velocity = simd_float3(way.x * blow.push * 0.8, 45 + 35 * force, -(85 + blow.push * 1.5)), extra = way * (210 * force)
        switch blow.effect {
        case .trip:
            // The legs go forward, the rest comes down behind them.
            velocity = simd_float3(way.x * 25, 35, -70)
            extra = simd_float3(way.x * 220, 210, 560)
        case .floor:
            if blow.id == .uppercut { velocity.y += 90; velocity.z *= 0.75; extra = simd_float3(0, 200, -150) }
            // Hammered down rather than sent flying.
            if blow.id == .slam || blow.id == .smash { velocity = simd_float3(way.x * 20, -70, -60); extra = simd_float3(way.x * 60, -210, -90) * force }
        default: break
        }
        if zone == .belly { extra.z *= 0.8 }
        fighters[o].fall(velocity: velocity, hitAt: spot, blow: extra, tone: isFinal ? 0.16 : 0.75, fading: isFinal ? 0.22 : 0.7)
    }

    /// Holds time up for a moment, so that a heavy blow can be seen landing.
    private mutating func hold(_ pace: Float, for time: Float) {
        if let slow, slow.left > time, slow.pace < pace { return }
        slow = (pace, time)
    }

    // MARK: Rounds

    private mutating func advancePhase(_ dt: Float) {
        switch phase {
        case .waiting: break
        case .ready:
            guard clock > 1.5 else { return }
            change(to: .fighting)
            say(.fight)
        case .fighting:
            guard rules.seconds != nil, !rules.isTraining, arena.breach == nil else { return }
            timeLeft = max(timeLeft - dt, 0)
            guard timeLeft <= 0 else { return }
            // An update does not care who was ahead.
            if rules.boss == .update { finish(winner: 1, by: .timeUp); return }
            let a = fighters[0].health / 100, b = fighters[1].health / 100
            finish(winner: abs(a - b) < 0.005 ? nil : a > b ? 0 : 1, by: .timeUp)
        case .decided(let winner):
            if let winner, clock > 1.1, !hasReacted[winner], fighters[winner].isReady, let cheer = fighters[winner].kit.cheer(wins[winner] >= rules.wins) {
                hasReacted[winner] = true
                fighters[winner].perform(cheer.name, from: cheer.from, to: cheer.to, rate: cheer.rate)
            }
            // Lost on time and still standing.
            if let winner, clock > 0.8, !hasReacted[1 - winner], fighters[1 - winner].isReady, clock < 1.6, fighters[1 - winner].kit.mindsLosing {
                hasReacted[1 - winner] = true
                fighters[1 - winner].perform(.defeat, from: 0, to: 3.2)
            }
            if let winner, wins[winner] >= rules.wins {
                guard clock > 3 else { return }
                change(to: .over(winner: winner))
                say(.takesMatch(winner))
                return
            }
            // Whoever lost gets up, and both go back to their marks.
            if clock > 2.2 { for i in 0..<2 where fighters[i].isBeaten { fighters[i].comeRound() } }
            guard clock > 4.8, !fighters.contains(where: \.isDown) else { return }
            round += 1
            timeLeft = rules.seconds ?? 99
            for i in 0..<2 {
                fighters[i].health = 100
                fighters[i].status = Fighter.Status()
                for n in fighters[i].waits.indices { fighters[i].waits[n] = 0 }
            }
            arena.zones = []
            arena.rings = []
            (arena.cracks, arena.hole, arena.hasBroken) = ([0, 0], nil, false)
            arena.night = nil
            change(to: .ready)
            say(.round(round))
        case .over: break
        }
    }

    /// Calls the first round.
    mutating func begin() {
        guard phase == .waiting else { return }
        change(to: .ready)
        say(.round(round))
    }

    /// Waits for `begin`.
    mutating func wait() {
        change(to: .waiting)
        events.removeAll()
    }

    private mutating func change(to next: Phase) {
        hasReacted = [false, false]
        phase = next
        clock = 0
    }

    private mutating func finish(winner: Int?, by call: FightEvent.Call) {
        guard phase == .fighting else {
            // Both went down at once.
            if case .decided(let first) = phase, clock < 0.02, let first, first != winner { wins[first] -= 1; phase = .decided(winner: nil); say(.draw) }
            return
        }
        if let winner { wins[winner] += 1 }
        change(to: .decided(winner: winner))
        say(winner == nil ? .draw : call)
    }

    mutating func perform(_ i: Int, _ name: MotionLibrary.Name, from: Float = 0, to: Float? = nil, rate: Float = 1) { fighters[i].perform(name, from: from, to: to, rate: rate) }
}

#if DEBUG
nonisolated extension Match {
    /// How deep the two are in each other. A limb that is hitting, and arms against arms, do not count.
    var entanglement: (depth: Float, who: String) {
        let hulls = [seenHull(0), seenHull(1)]
        func isHitting(_ i: Int, _ part: Hull.Part) -> Bool {
            guard let attack = fighters[i].attack, attack.hasTouched else { return false }
            return attack.blow.limb.isLeg ? part.leg == attack.blow.limb.side : part.isArm
        }
        var most: (depth: Float, who: String) = (0, "")
        for one in hulls[0].rods where !isHitting(0, one.part) { for two in hulls[1].rods where !isHitting(1, two.part) && !(one.part.isArm && two.part.isArm) {
            if let overlap = Hull.overlap(one, two), overlap.depth > most.depth { most = (overlap.depth, "\(one.part) in \(two.part)") }
        } }
        return most
    }

    /// Puts both this far apart and starts at once, to try something out.
    mutating func stage(distance: Float) {
        for i in 0..<2 {
            fighters[i] = Fighter(fighters[i].kit, facing: fighters[i].facing, at: distance / 2, loadout: fighters[i].loadout)
        }
        phase = .fighting
    }

    mutating func strike(_ i: Int, _ blow: Blow.ID) { fighters[i].strike(blow) }
    /// Sends someone down at once.
    mutating func putDown(_ i: Int, _ kind: MotionSet.Drop) { fighters[i].drop(kind, push: 90, isMirrored: false) }
    /// Makes someone do something by hand at once.
    mutating func order(_ i: Int, _ deed: Fighter.Deed) { fighters[i].energy = 100; fighters[i].begin(deed) }
}
#endif
