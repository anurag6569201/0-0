import simd

/// What a stomp throws out of the Dock: the apps that are ready, in a spiral around whoever did it.
///
/// Nothing holds them up. They are thrown like anything else, and time slows down just before all of them reach their highest point. So
/// there is a moment to choose one, and then the rest fall back to where they came from.
nonisolated struct Ring: Sendable {
    let id: Int
    let by: Int
    /// The spot on the floor, on screen, and how big whoever stands there is.
    let x: Float
    let size: Float
    /// Which way they look: 1 is to the right.
    let facing: Float
    /// Which of their apps, by the number they are chosen with.
    let slots: [Int]
    var time: Float = 0
    /// How long somebody has been choosing, as it passes for whoever plays.
    var waited: Float = 0
    /// The one that would be taken right now.
    var cursor: Int
    /// Still to be chosen from.
    var isOpen = true
    /// The one that was chosen, and since when it has been on its way into the hand.
    var taken: Int?
    var flying: Float?
    /// Where that hand is.
    var hand = simd_float3.zero

    /// When they are as high as they get.
    static let top: Float = 0.66
    /// Time slows down around that moment. This is how long a player gets at most.
    static let patience: Float = 3.2
    static let pace: Float = 0.055
    /// How long a tile takes into the hand.
    static let reach: Float = 0.13
    private static let wide: Float = 56
    /// Below the lower edge of the screen, where the Dock is.
    private static let under: Float = -24

    init(id: Int, by: Int, x: Float, size: Float, facing: Float, slots: [Int]) {
        (self.id, self.by, self.x, self.size, self.facing, self.slots) = (id, by, x, size, facing, slots)
        cursor = slots.count / 2
    }

    var isChoosing: Bool { isOpen && time > Self.top - 0.13 }
    var isOver: Bool { time > Self.top * 2 + 0.15 }

    /// Where a tile belongs in the spiral: it winds up from the knees to above the head, a little less than a quarter round for each.
    private func step(_ n: Int) -> (angle: Float, height: Float) {
        let share = slots.count > 1 ? Float(n) / Float(slots.count - 1) : 0.5
        return ((188 - 76 * Float(n)) * .pi / 180, 45 + 134 * share)
    }

    /// The one that is being reached for, where it would be without a hand.
    var wanted: simd_float3? { taken.flatMap { flight($0)?.place } }

    /// Where a tile is, with no hand on it. Nil while it is still in the Dock.
    private func flight(_ n: Int) -> (place: simd_float3, turn: simd_quatf)? {
        let (angle, height) = step(n), since = time - Self.top, y = height * size - 490.5 * since * since
        guard y > Self.under else { return nil }
        // Outwards at an even pace. Nothing in the air pushes them.
        let far = Self.wide * size * (0.3 + 0.7 * time / Self.top), early = min(since, 0), at = angle + 0.9 * since + 5.5 * early * early, out = simd_float3(-facing * cos(at), 0, sin(at))
        let lean = simd_quatf(angle: 3 * since, axis: simd_float3(cos(angle * 3), 0.3, 0).unit(or: .ahead)), face = simd_quatf(angle: out.x * 0.35, axis: .up)
        return (simd_float3(x, y, 0) + out * far, face * lean)
    }

    /// Where a tile is right now, or nil when it cannot be seen.
    func place(_ n: Int) -> (place: simd_float3, turn: simd_quatf)? {
        guard slots.indices.contains(n), let free = flight(n) else { return nil }
        guard n == taken, let flying else { return free }
        let share = Ease.soft(flying / Self.reach)
        return flying < Self.reach ? (simd_mix(free.place, hand, simd_float3(repeating: share)), free.turn.toward(.still, share)) : nil
    }

    /// Part of the way from one step to the next.
    func mixed(after before: Ring, _ share: Float) -> Ring {
        var now = self
        now.time = before.time + (time - before.time) * share
        if let flying, let last = before.flying { now.flying = last + (flying - last) * share; now.hand = simd_mix(before.hand, hand, simd_float3(repeating: share)) }
        return now
    }
}

nonisolated extension Match {
    /// Whether somebody is choosing an app right now.
    func isChoosing(_ i: Int) -> Bool { arena.rings.contains { $0.by == i && $0.isChoosing } }

    /// The foot has hit the floor. Everything that lies there jumps, and so do the apps in the Dock.
    mutating func stomp(by i: Int) {
        let o = 1 - i, here = fighters[i].onScreen(fighters[i].root).x, size = fighters[i].kit.rig.size
        let slots = fighters[i].waits.indices.filter { fighters[i].waits[$0] <= 0 }.prefix(9)
        tell(.stomp, at: fighters[i].onScreen(fighters[i].outside(fighters[i].body.place(Bone.rightFoot))), by: i)
        for n in arena.things.indices where arena.things[n].holder == nil && arena.things[n].thrower == nil && arena.things[n].place.y < 30 {
            let away = arena.things[n].place.x - here
            if abs(away) < 240 { arena.things[n].release(velocity: simd_float3(away < 0 ? -40 : 40, 250 - abs(away) * 0.6, 0), spin: simd_float3(2, 0.6, away < 0 ? 2 : -2)) }
        }
        if !slots.isEmpty { arena.rings.append(Ring(id: arena.newID(), by: i, x: here, size: size, facing: fighters[i].facing, slots: Array(slots))) }
        // It goes through the floor into whoever stands close by. Somebody who hops aside does not feel it.
        guard distance < 175, fighters[o].canBeHit, !fighters[o].isInAir else { return }
        if case .stepping = fighters[o].state { return }
        if fighters[o].cover > 0.4 { fighters[o].shove.z -= 160; return }
        fighters[o].recoil.hit(.legs, way: simd_float3(0, 0, -1), force: 0.7)
        fighters[o].reel(Fighter.Hurt(kind: .buckled, zone: .legs, force: 0.8), for: 0.42, push: simd_float3(0, 0, -45))
    }

    /// While somebody chooses, their keys choose and do nothing else. Returns what is left for the fighters.
    mutating func choose(_ buttons: [Buttons]) -> [Buttons] {
        var left = buttons
        for i in 0..<2 {
            guard let n = arena.rings.firstIndex(where: { $0.by == i && $0.isChoosing }) else {
                // What was held down for choosing has to be let go of first.
                muffled[i].formIntersection(buttons[i])
                left[i].subtract(muffled[i])
                continue
            }
            let fresh = buttons[i].subtracting(chosenWith[i])
            arena.rings[n].waited += Self.step
            let count = arena.rings[n].slots.count
            if fresh.contains(.left) { arena.rings[n].cursor = (arena.rings[n].cursor + count - 1) % count }
            if fresh.contains(.right) { arena.rings[n].cursor = (arena.rings[n].cursor + 1) % count }
            if let number = buttons[i].number, number != chosenWith[i].number, number <= count {
                arena.rings[n].cursor = number - 1
                take(n)
            } else if fresh.contains(.punch) || fresh.contains(.app) || arena.rings[n].waited > Ring.patience { take(n) } else if fresh.contains(.kick) {
                // Wants none of them.
                arena.rings[n].isOpen = false
            }
            muffled[i] = buttons[i]
            left[i] = []
        }
        chosenWith = buttons
        return left
    }

    private mutating func take(_ n: Int) { (arena.rings[n].taken, arena.rings[n].isOpen) = (arena.rings[n].cursor, false) }

    /// The hand goes to where the tile is, as far as the arm reaches, and comes back with it.
    mutating func reachOut() {
        for ring in arena.rings {
            guard case .handling(.take, _, _) = fighters[ring.by].state, let spot = ring.wanted else { continue }
            let one = fighters[ring.by], time = one.time, share = Ease.ramp(time, 0, 0.12) * (1 - Ease.ramp(time, 0.14, 0.34))
            guard share > 0.01 else { continue }
            let there = one.inside(simd_float3(-spot.z, spot.y, one.facing * spot.x))
            fighters[ring.by].adjust { pose, body, rig in
                let root = body.place(Bone.rightArm), hand = body.place(Bone.rightHand)
                // Nobody grabs something behind their own back.
                var way = there - root
                way.z = max(way.z, 14)
                let goal = root + way.limited(to: rig.armLength * 0.93)
                Adjust.moveHand(.right, by: (goal - hand) * share, &pose, &body, rig)
            }
        }
    }

    mutating func runRings(_ dt: Float) {
        for n in arena.rings.indices {
            arena.rings[n].time += dt
            let i = arena.rings[n].by
            // Whoever is hit has other things to think of.
            if fighters[i].isDown || fighters[i].isReeling { arena.rings[n].isOpen = false; if arena.rings[n].flying == nil { arena.rings[n].taken = nil } }
            guard let taken = arena.rings[n].taken else { continue }
            arena.rings[n].hand = fighters[i].onScreen(fighters[i].outside(fighters[i].body.place(fighters[i].kit.rig.fists[1])))
            if let flying = arena.rings[n].flying { arena.rings[n].flying = flying + dt } else if fighters[i].reachFor(arena.rings[n].slots[taken]) { arena.rings[n].flying = 0 }
        }
        arena.rings.removeAll(where: \.isOver)
    }
}
