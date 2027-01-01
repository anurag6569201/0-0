import simd

/// Everything in the arena besides the two fighters. Places are on screen, see `Thing`.
nonisolated struct Arena: Sendable {
    /// Something that comes down from above, where somebody was standing.
    struct Drop: Sendable {
        enum Kind: Int, Codable, Sendable { case pin, meeting, window }
        let id: Int
        let kind: Kind
        let by: Int
        let x: Float
        let z: Float
        var time: Float = 0
        var hasLanded = false
        /// Whether it caught someone.
        var hasHit = false
        /// Seconds since it came down.
        var since: Float { time - lands }

        /// It shows for a moment, then falls like everything else.
        static let hangs: Float = 0.22
        static let height: Float = 330
        /// A window does not get as far as the floor: it breaks on a head.
        static let headHeight: Float = 138
        private static let floor: Float = hangs + (2 * height / 981).squareRoot(), head: Float = hangs + (2 * (height - headHeight) / 981).squareRoot()
        var lands: Float { kind == .window ? Self.head : Self.floor }
        var above: Float { time < Self.hangs ? Self.height : max(Self.height - 981 * (time - Self.hangs) * (time - Self.hangs) / 2, 0) }
    }

    /// A banner on its way.
    struct Flyer: Sendable {
        let id: Int
        let index: Int
        let by: Int
        var place: simd_float3
        var velocity: simd_float3
        var tip: Float = 0
        var time: Float = 0
        /// It has hit something, and only falls.
        var isSpent = false
    }

    /// A part of the floor that is not like the rest for a while.
    struct Zone: Sendable {
        enum Kind: Int, Codable, Sendable { case mail, notes, trash }
        let id: Int
        let kind: Kind
        let by: Int
        let x: Float
        let half: Float
        let lasts: Float
        var time: Float = 0
        var left: Float { lasts - time }
    }

    var things: [Thing] = []
    var drops: [Drop] = []
    var boards: [Board] = []
    var flyers: [Flyer] = []
    var zones: [Zone] = []
    /// Banners that have yet to come, with the time until they do.
    var waiting: [(by: Int, index: Int, time: Float)] = []
    /// Seconds of night that are left, and who wanted it.
    var night: (left: Float, by: Int)?
    private var lastID = 0

    mutating func newID() -> Int {
        lastID += 1
        return lastID
    }

    /// A tile is as big as a large icon in the Dock.
    static let tile = Thing.Shape.tile(side: 30)
}

/// Apps, powers, and everything that is thrown or falls.
nonisolated extension Match {
    private func x(of i: Int) -> Float { fighters[i].onScreen(fighters[i].root).x }

    /// What a thing can do when it is held.
    func power(of thing: Thing) -> AppPower? {
        guard case .tile(let owner, let slot) = thing.kind, fighters[owner].loadout.slots.indices.contains(slot) else { return nil }
        return fighters[owner].loadout.slots[slot].power
    }

    mutating func runArena(_ dt: Float) {
        for i in 0..<2 {
            fighters[i].canForceQuit = fighters[1 - i].health <= Self.nearlyDone && !fighters[1 - i].isBeaten
            for deed in fighters[i].takeDeeds() { carryOut(deed, by: i) }
            let here = x(of: i)
            fighters[i].nearby = arena.things.filter { $0.holder == nil && $0.thrower == nil && $0.age > 0.35 && abs($0.place.x - here) < 64 && $0.place.y < 40 }
                .min { abs($0.place.x - here) < abs($1.place.x - here) }?.id
            (fighters[i].status.isStuck, fighters[i].status.isWading, fighters[i].status.pull) = (false, false, 0)
        }
        moveThings(dt)
        moveDrops(dt)
        moveFlyers(dt)
        runZones(dt)
        if let night = arena.night { arena.night = night.left > dt ? (night.left - dt, night.by) : nil }
    }

    /// At this little health it takes one more thing to end it.
    static var nearlyDone: Float { 14 }

    // MARK: Deeds

    private mutating func carryOut(_ deed: Fighter.Deed, by i: Int) {
        let o = 1 - i, hand = fighters[i].onScreen(fighters[i].outside(fighters[i].body.place(fighters[i].kit.rig.fists[1])))
        switch deed {
        case .take(let slot):
            guard fighters[i].tool == nil, fighters[i].loadout.slots.indices.contains(slot) else { return }
            var thing = Thing(id: arena.newID(), kind: .tile(owner: i, slot: slot), shape: Arena.tile, place: hand, strength: 3)
            thing.holder = i
            arena.things.append(thing)
            fighters[i].waits[slot] = fighters[i].loadout.slots[slot].power.wait
            fighters[i].hold(thing, power: power(of: thing))
            tell(.takes(thing: thing.id), at: hand, by: i)
        case .pick(let id):
            guard fighters[i].tool == nil, let n = arena.things.firstIndex(where: { $0.id == id && $0.holder == nil }), abs(arena.things[n].place.x - x(of: i)) < 80 else { return }
            arena.things[n].holder = i
            arena.things[n].thrower = nil
            fighters[i].hold(arena.things[n], power: power(of: arena.things[n]))
            tell(.takes(thing: id), at: hand, by: i)
        case .toss: toss(by: i, hard: false)
        case .cast(let power): cast(power, by: i)
        case .invoke(let power):
            guard fighters[i].energy >= 100 else { return }
            fighters[i].energy = 0
            tell(.macPower(power), at: hand, by: i)
            invoke(power, by: i)
        case .forceQuit:
            guard fighters[i].energy >= 100, fighters[o].health <= Self.nearlyDone, !fighters[o].isBeaten else { return }
            fighters[i].energy = 0
            tell(.forceQuit, at: fighters[o].onScreen(fighters[o].root), by: i)
            fighters[o].health = rules.isTraining ? 100 : 0
            // Everything stops working in the middle of whatever it was doing.
            fighters[o].fall(velocity: .zero, hitAt: fighters[o].root, blow: .zero, tone: 0, fading: 0.01)
            if !rules.isTraining { end(o, by: i, at: fighters[i].root) }
        }
    }

    private mutating func toss(by i: Int, hard: Bool) {
        guard let id = fighters[i].tool?.id, let n = arena.things.firstIndex(where: { $0.id == id }) else { return }
        let o = 1 - i, from = arena.things[n].place, target = fighters[o].onScreen(fighters[o].root) + simd_float3(0, 132 * fighters[o].kit.rig.size, 0)
        let speed: Float = (hard ? 900 : 740) - arena.things[n].shape.mass * 22, time = max(abs(target.x - from.x) / speed, 0.08), way = target - from
        let velocity = simd_float3(way.x / time, way.y / time + 981 * time / 2, way.z / time), turn = fighters[i].facing * (arena.things[n].shape.reach > 62 ? -4 : -8)
        arena.things[n].release(velocity: velocity, spin: simd_float3(0, 0, turn), thrower: i)
        arena.things[n].isHeavy = hard
        fighters[i].letGo()
        tell(.throwsThing(thing: id), at: fighters[i].outside(fighters[i].body.place(.rightHand)), by: i, isSeenByFighter: true)
    }

    private mutating func cast(_ power: AppPower, by i: Int) {
        let o = 1 - i, them = fighters[o], far = distance, there = them.onScreen(them.root)
        if power == .heavy { toss(by: i, hard: true); return }
        // The app has done its work, and the tile comes apart.
        if let id = fighters[i].tool?.id { shatter(id) }
        tell(.appPower(power), at: fighters[i].root + simd_float3(0, 110, 30), by: i, isSeenByFighter: true)
        let isHidden = them.cover > 0.4 || them.isDucked, isOpen = them.canBeHit
        switch power {
        case .meeting: callMeeting(by: i, at: there)
        case .pin: arena.drops.append(Arena.Drop(id: arena.newID(), kind: .pin, by: i, x: there.x, z: there.z))
        case .inbox: arena.zones.append(Arena.Zone(id: arena.newID(), kind: .mail, by: i, x: there.x, half: 72, lasts: 8))
        case .sticky: arena.zones.append(Arena.Zone(id: arena.newID(), kind: .notes, by: i, x: there.x, half: 58, lasts: 6))
        case .trash: arena.zones.append(Arena.Zone(id: arena.newID(), kind: .trash, by: i, x: x(of: i) + fighters[i].facing * 62, half: 24, lasts: 2.1))
        case .notifications: for n in 0..<5 { arena.waiting.append((i, n, 0.05 + 0.3 * Float(n))) }
        case .mute: fighters[o].status.muted = 8
        case .tabs: fighters[o].status.loaded = 4.5
        case .flash: if isOpen, !isHidden, far < 460 { fighters[o].dazzle(for: 1.35) }
        case .bass:
            for n in arena.things.indices where arena.things[n].holder == nil {
                let away = arena.things[n].place.x - x(of: i)
                if abs(away) < 260 { arena.things[n].release(velocity: simd_float3(away < 0 ? -260 : 260, 210, 0), spin: simd_float3(3, 1, 5)) }
            }
            guard far < 270, isOpen else { return }
            if them.cover > 0.4 { fighters[o].shove.z -= 300; return }
            hurt(o, 7, by: i)
            guard !fighters[o].isBeaten else { return }
            fighters[o].recoil.hit(.chest, way: simd_float3(0, 0.1, -1), force: 1.3)
            fighters[o].reel(.rocked, for: 0.55, push: simd_float3(0, 0, -max(150 - far * 0.35, 40)))
        case .build: fighters[i].status.building = 2.2
        case .sudo: fighters[i].status.sudo = 7
        case .vault: fighters[i].status.vault = 1.8
        case .backup: fighters[i].status.healing = 3.5
        case .heavy: break
        }
    }

    /// Mail on the other one's feet, and pages around them.
    mutating func pour(by i: Int) { arena.zones.append(Arena.Zone(id: arena.newID(), kind: .mail, by: i, x: x(of: 1 - i), half: 72, lasts: 6)) }
    mutating func callMeeting(by i: Int) {
        let there = fighters[1 - i].onScreen(fighters[1 - i].root)
        callMeeting(by: i, at: there)
    }

    private mutating func invoke(_ power: MacPower, by i: Int) {
        let o = 1 - i, there = fighters[o].onScreen(fighters[o].root)
        switch power {
        case .undo: fighters[i].undo()
        case .windowDrop: arena.drops.append(Arena.Drop(id: arena.newID(), kind: .window, by: i, x: there.x, z: there.z))
        case .beachBall: if fighters[o].canBeHit, fighters[o].cover < 0.4, distance < 460 { fighters[o].status.frozen = 1.6 }
        case .darkMode:
            arena.night = (7, i)
            fighters[i].status.night = 7
        }
    }

    // MARK: Things

    /// Takes health for something other than a blow. Enough of it ends the round.
    private mutating func hurt(_ o: Int, _ damage: Float, by i: Int) {
        let taken = damage / fighters[o].style.toughness
        fighters[o].health = max(fighters[o].health - taken, rules.isTraining ? 1 : 0)
        fighters[o].status.building = 0
        fighters[o].status.healing = 0
        fighters[i].energy = min(fighters[i].energy + taken * 0.5, 100)
        fighters[o].energy = min(fighters[o].energy + taken * 0.7, 100)
        guard fighters[o].health <= 0 else { return }
        if bossComesBack(o) {
            putDown(o, .back, push: 90, tone: 0.7)
            return
        }
        putDown(o, .back, push: 90, tone: 0.16)
        end(o, by: i, at: fighters[o].root)
    }

    /// Off their feet, and if they are in the middle of falling already, a little further.
    private mutating func putDown(_ o: Int, _ kind: MotionSet.Drop, push: Float, tone: Float) {
        guard !fighters[o].drop(kind, push: push, isMirrored: false) else { return }
        fighters[o].fall(velocity: simd_float3(0, 60, -push * 1.2), hitAt: fighters[o].outside(fighters[o].body.place(.spine2)), blow: simd_float3(0, 60, -160), tone: tone, fading: tone + 0.06)
    }

    /// Hands somebody what they have drawn: it drops to the floor next to them.
    mutating func give(_ drawing: Drawing, to i: Int) {
        guard drawing.isUsable else { return }
        let line = drawing.samples, (shape, spot) = Drawing.shape(of: line), lowest = line.map(\.y).min() ?? 0, middle = line.map(\.y).reduce(0, +) / Float(line.count)
        var thing = Thing(
            id: arena.newID(), kind: .drawing(owner: i, line: line, isPiece: false), shape: shape,
            place: drawing.isOnStage ? simd_float3(min(max(spot.x, x(of: i) - 130), x(of: i) + 130), spot.y, 12) : simd_float3(x(of: i) + fighters[i].facing * 34, middle - lowest + 70, 12),
            strength: shape.reach > 120 ? 3 : 4
        )
        thing.release(velocity: .zero, spin: simd_float3(0, 0, -0.4 * fighters[i].facing))
        // What is left over from earlier rounds stays, as long as there is still room to walk.
        if arena.things.count > 7, let old = arena.things.firstIndex(where: { $0.holder == nil }) { arena.things.remove(at: old) }
        arena.things.append(thing)
    }

    /// Breaks a thing for good. A drawn one snaps in two where it bends the most, and both halves can be used again.
    mutating func shatter(_ id: Int) {
        guard let n = arena.things.firstIndex(where: { $0.id == id }) else { return }
        let thing = arena.things.remove(at: n)
        for i in 0..<2 where fighters[i].tool?.id == id { fighters[i].letGo() }
        if case .drawing(let owner, let line, false) = thing.kind, line.count >= 10 {
            let cut = line.count / 2, whole = Drawing.shape(of: line).middle
            for (part, side) in [(Array(line[...cut]), Float(-1)), (Array(line[cut...]), 1)] {
                let (shape, middle) = Drawing.shape(of: part), off = middle - whole
                var piece = Thing(id: arena.newID(), kind: .drawing(owner: owner, line: part, isPiece: true), shape: shape, place: thing.point(simd_float3(off.x, off.y, 0)), turn: thing.turn, strength: 2)
                piece.release(velocity: thing.velocity.limited(to: 220) * 0.4 + simd_float3(side * 50, 130, 20), spin: simd_float3(1, 0.6, side * 5))
                arena.things.append(piece)
            }
        }
        tell(.breaks(thing), at: .zero, by: 0, on: thing.place)
    }

    /// Takes one from what is left of a thing in someone's hand.
    mutating func wear(_ i: Int) {
        guard let id = fighters[i].tool?.id, let n = arena.things.firstIndex(where: { $0.id == id }) else { return }
        arena.things[n].strength -= 1
        if arena.things[n].strength <= 0 { shatter(id) } else { tell(.cracks(thing: id), at: .zero, by: i, on: arena.things[n].place) }
    }

    /// Knocks a thing out of someone's hand.
    mutating func disarm(_ i: Int) {
        guard let id = fighters[i].tool?.id else { return }
        fighters[i].letGo()
        guard let n = arena.things.firstIndex(where: { $0.id == id }) else { return }
        arena.things[n].release(velocity: simd_float3(-fighters[i].facing * 70, 130, 20), spin: simd_float3(2, fighters[i].facing, fighters[i].facing * 4))
    }

    private mutating func moveThings(_ dt: Float) {
        // One of them may break on the way.
        for id in arena.things.map(\.id) {
            guard let n = arena.things.firstIndex(where: { $0.id == id }) else { continue }
            if let holder = arena.things[n].holder {
                guard let held = fighters[holder].toolPlace, fighters[holder].tool?.id == arena.things[n].id else { arena.things[n].release(velocity: .zero, spin: .zero); continue }
                let shape = arena.things[n].shape, me = fighters[holder], along = me.onScreen(held.along), face = me.onScreen(held.face)
                // Turns what points along and ahead in the thing to where the hand has it.
                let x = simd_cross(along, face).unit(or: simd_float3(1, 0, 0)), now = simd_quatf(simd_float3x3(columns: (x, along, simd_cross(x, along))))
                let rest = simd_quatf(simd_float3x3(columns: (simd_cross(shape.along, shape.face).unit(or: simd_float3(1, 0, 0)), shape.along, simd_cross(simd_cross(shape.along, shape.face), shape.along).unit(or: .ahead))))
                let turn = simd_normalize(now * rest.inverse), place = me.onScreen(held.grip) - turn.act(shape.grip)
                arena.things[n].velocity = dt > 1e-4 ? (place - arena.things[n].place) / dt : .zero
                (arena.things[n].turn, arena.things[n].place) = (turn, place)
                continue
            }
            let thrower = arena.things[n].thrower
            let bump = arena.things[n].fly(half: rules.width / 2 - 8, deltaTime: dt)
            if bump > 90 { tell(.knock(speed: bump), at: .zero, by: thrower ?? 0, on: arena.things[n].place) }
            guard let i = thrower else { continue }
            if bump > 60 { arena.things[n].thrower = nil; continue }
            strikeWithThrown(n, by: i)
        }
    }

    private mutating func strikeWithThrown(_ n: Int, by i: Int) {
        let o = 1 - i, them = fighters[o], thing = arena.things[n], size = them.kit.rig.size
        guard them.canBeHit else { return }
        let spots: [(Bone, Recoil.Zone, Float)] = [(.head, .head, 15), (.spine2, .chest, 19), (.hips, .belly, 17)]
        guard let hit = spots.first(where: { bone, _, radius in simd_distance(them.onScreen(them.outside(them.body.place(bone))), thing.place) < (radius + 13) * size }) else { return }
        let way = them.facing * simd_normalize(thing.velocity).x
        arena.things[n].thrower = nil
        arena.things[n].velocity = simd_float3(thing.velocity.x * -0.22, 150, 30)
        arena.things[n].strength -= 1
        let blow = 5 + thing.shape.mass * 1.7, damage = thing.isHeavy ? blow * 2 : blow, place = Fighter.across(them.outside(them.body.place(hit.0)))
        if them.cover > 0.35 || them.status.vault > 0 {
            fighters[o].cover(for: 0.26, push: 20, way: simd_float3(0, 0, way), force: 0.8)
            tell(.blocked(force: 1.2, isLeg: false), at: place, by: i, isSeenByFighter: true)
        } else {
            tell(.hit(hit.1, force: 1.3, isLeg: false, isCounter: false), at: place, by: i, isSeenByFighter: true)
            tell(.knock(speed: 400), at: .zero, by: i, on: thing.place)
            pause(0.12, for: 0.07)
            hurt(o, damage, by: i)
            if !fighters[o].isBeaten {
                disarm(o)
                fighters[o].recoil.hit(hit.1, way: simd_float3(0, 0, way), force: 1.35)
                if thing.isHeavy {
                    putDown(o, .flying, push: 130, tone: 0.75)
                } else { fighters[o].reel(Fighter.Hurt(kind: hit.1 == .belly ? .folded : .rocked, zone: hit.1, force: 1.3), for: 0.52, push: simd_float3(0, 0, -48)) }
            }
        }
        if arena.things[n].strength <= 0 { shatter(thing.id) }
    }

    // MARK: From above

    private mutating func callMeeting(by i: Int, at there: simd_float3) {
        let drop = Arena.Drop(id: arena.newID(), kind: .meeting, by: i, x: there.x, z: there.z)
        arena.drops.append(drop)
        arena.boards += Board.pages(round: there.x, drop: drop.id) { arena.newID() }
    }

    /// The pages stand until the meeting is over, or until somebody runs into them.
    mutating func moveBoards(_ dt: Float) {
        guard !arena.boards.isEmpty else { return }
        let bodies = [seenHull(0), seenHull(1)]
        for n in arena.boards.indices {
            let drop = arena.drops.first { $0.id == arena.boards[n].drop }
            if drop == nil { arena.boards[n].letGo(from: arena.boards.filter { $0.drop == arena.boards[n].drop && $0.index == 0 }.first?.foot.x ?? 0) }
            arena.boards[n].move(above: drop?.above ?? 0, past: bodies, deltaTime: dt)
            if let slap = arena.boards[n].slap { tell(.flaps(force: min(slap / 4, 1)), at: .zero, by: drop?.by ?? 0, on: arena.boards[n].foot + arena.boards[n].front * (arena.boards[n].tilt < 0 ? -90 : 90)) }
        }
        arena.boards.removeAll { $0.rest > 1.6 || $0.age > 11 }
    }

    private mutating func moveDrops(_ dt: Float) {
        for n in arena.drops.indices {
            arena.drops[n].time += dt
            let drop = arena.drops[n]
            guard !drop.hasLanded, drop.time >= drop.lands else { continue }
            arena.drops[n].hasLanded = true
            let o = 1 - drop.by, them = fighters[o], off = abs(x(of: o) - drop.x), isThere = them.canBeHit && off < (drop.kind == .window ? 82 : drop.kind == .meeting ? 40 : 30)
            arena.drops[n].hasHit = isThere
            tell(.lands(drop.kind, isHit: isThere), at: .zero, by: drop.by, on: simd_float3(drop.x, 0, drop.z))
            guard isThere else { continue }
            switch drop.kind {
            case .meeting: fighters[o].status.trapped = 3
            case .pin, .window:
                if them.status.vault > 0 { continue }
                pause(0.15, for: 0.1)
                disarm(o)
                hurt(o, drop.kind == .window ? 17 : 14, by: drop.by)
                if !fighters[o].isBeaten {
                    // From above, so the legs give way.
                    putDown(o, .seat, push: 55, tone: 0.6)
                }
            }
        }
        // The pages of a meeting stand until it is over. If nobody came, that is soon.
        let trapped = [fighters[0].status.trapped > 0, fighters[1].status.trapped > 0]
        arena.drops.removeAll { $0.hasLanded && ($0.kind == .meeting ? ($0.hasHit ? !trapped[1 - $0.by] && $0.since > 0.2 : $0.since > 0.9) : $0.since > 5) }
    }

    private mutating func moveFlyers(_ dt: Float) {
        for n in arena.waiting.indices { arena.waiting[n].time -= dt }
        for one in arena.waiting where one.time <= 0 {
            // Out of the corner above whoever sent them, straight at the face.
            let me = fighters[one.by], them = fighters[1 - one.by], from = me.onScreen(me.root) + simd_float3(-me.facing * 50, 236 + Float(one.index % 2) * 16, 0)
            let to = them.onScreen(them.root) + simd_float3(0, 142 * them.kit.rig.size, 0)
            arena.flyers.append(Arena.Flyer(id: arena.newID(), index: one.index, by: one.by, place: from, velocity: (to - from).unit(or: simd_float3(me.facing, 0, 0)) * 640))
            tell(.whoosh(force: 0.6), at: .zero, by: one.by, on: from)
        }
        arena.waiting.removeAll { $0.time <= 0 }
        for n in arena.flyers.indices {
            arena.flyers[n].time += dt
            if arena.flyers[n].isSpent {
                arena.flyers[n].velocity.y -= 981 * dt * 0.55
                arena.flyers[n].tip += 4 * dt
            }
            arena.flyers[n].place += arena.flyers[n].velocity * dt
            let flyer = arena.flyers[n], o = 1 - flyer.by, them = fighters[o]
            guard !flyer.isSpent, them.canBeHit else { continue }
            let head = them.onScreen(them.outside(them.body.place(.head))), chest = them.onScreen(them.outside(them.body.place(.spine2)))
            guard min(simd_distance(head, flyer.place), simd_distance(chest, flyer.place)) < 26 * them.kit.rig.size else { continue }
            arena.flyers[n].isSpent = true
            arena.flyers[n].velocity = simd_float3(-flyer.velocity.x * 0.16, 90, 20)
            let place = Fighter.across(them.outside(them.body.place(.head)))
            if them.cover > 0.35 || them.status.vault > 0 {
                fighters[o].recoil.hit(.guarded, way: simd_float3(0, 0, -1), force: 0.3)
                tell(.blocked(force: 0.4, isLeg: false), at: place, by: flyer.by, isSeenByFighter: true)
            } else {
                hurt(o, 2.4, by: flyer.by)
                tell(.hit(.head, force: 0.5, isLeg: false, isCounter: false), at: place, by: flyer.by, isSeenByFighter: true)
                if !fighters[o].isBeaten {
                    fighters[o].recoil.hit(.head, way: simd_float3(0, 0, -1), force: 0.6)
                    if !fighters[o].isDown { fighters[o].reel(.flinch, for: 0.24, push: simd_float3(0, 0, -9)) }
                }
            }
        }
        arena.flyers.removeAll { $0.place.y < -20 || $0.time > 4 || abs($0.place.x) > rules.width / 2 + 60 }
    }

    // MARK: On the floor

    private mutating func runZones(_ dt: Float) {
        for n in arena.zones.indices {
            arena.zones[n].time += dt
            let zone = arena.zones[n]
            for i in 0..<2 where !fighters[i].isDown {
                let away = zone.x - x(of: i), isIn = abs(away) < zone.half
                switch zone.kind {
                case .mail:
                    if isIn, zone.time > 0.5 { fighters[i].status.isWading = true }
                    // It hurts a little as long as it is pouring.
                    if isIn, i != zone.by, zone.time > 0.4, zone.time < 1.9, fighters[i].canBeHit, fighters[i].status.vault <= 0 {
                        let before = Int((zone.time - dt) / 0.25), now = Int(zone.time / 0.25)
                        if before != now { hurt(i, fighters[i].cover > 0.4 ? 0.5 : 1.5, by: zone.by); fighters[i].recoil.hit(.head, way: simd_float3(0, -0.2, -1), force: 0.3) }
                    }
                case .notes:
                    guard isIn, zone.time > 0.25, i != zone.by else { continue }
                    fighters[i].status.isStuck = true
                    // One good hop and they come off.
                    if case .stepping = fighters[i].state { arena.zones[n].time = zone.lasts }
                case .trash:
                    guard i != zone.by, zone.time > 0.25, abs(away) < 380, abs(away) > 26 else { continue }
                    var pull: Float = fighters[i].cover > 0.4 ? 110 : 250
                    if case .dashing = fighters[i].state { pull = 60 }
                    fighters[i].status.pull = pull * (away * fighters[i].facing > 0 ? 1 : -1)
                }
            }
        }
        arena.zones.removeAll { $0.left <= 0 }
    }
}
