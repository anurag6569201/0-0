import simd

/// The way through the edge of the screen on to the next desktop.
///
/// Hard blows crack the edge somebody is standing at. Once it is badly cracked, the next heavy kick sends them through it, and the other one
/// follows. Nobody decides anything while it lasts, so it always runs the same way: kick, wall, break, flight, landing, entrance.
nonisolated struct Breach: Sendable {
    enum Stage: Int, Sendable {
        /// The foot lands, and time nearly stops.
        case kick
        /// Off the feet and against the edge.
        case thrown
        /// Flat against it, for one beat.
        case wall
        /// The edge bursts.
        case burst
        /// The next desktop comes in.
        case pan
        /// Through the air, and down.
        case flight
        /// The other one comes through the hole.
        case entrance
    }
    enum Entrance: Sendable { case leap, flyingKick, walk }

    let by: Int
    /// 1 when it is the right edge, and -1 for the left one.
    let way: Float
    var stage = Stage.kick
    /// Seconds in this stage: as they pass for whoever watches, and in the fight.
    var clock: Float = 0
    var time: Float = 0
    /// How far the next desktop has come in, from 0 to 1.
    var pan: Float = 0
    /// Where a flight began and when it will be over.
    var from: Float = 0
    var lasts: Float = 1
    /// Seconds since the body hit the floor.
    var lying: Float?

    /// How fast time passes.
    var pace: Float? {
        switch stage {
        case .kick: 0.1
        case .wall: 0.025
        case .burst: 0.2
        case .thrown, .pan: 1
        case .flight: lying.map { $0 < 0.05 } == true ? 0.3 : nil
        case .entrance: nil
        }
    }
    /// Dark and quiet, until the glass goes.
    var isTense: Bool { stage == .kick || stage == .thrown || stage == .wall }

    static func entrance(of figure: String) -> Entrance {
        switch figure {
        case "copzombie": .walk
        case "jackie", "michelle": .flyingKick
        default: .leap
        }
    }
}

nonisolated extension Match {
    private var halfWidth: Float { rules.width / 2 }
    private func x(_ i: Int) -> Float { fighters[i].onScreen(fighters[i].root).x }
    /// The edge behind somebody: 0 is the left one.
    private func edge(behind i: Int) -> Int { fighters[i].facing > 0 ? 0 : 1 }
    private func room(behind i: Int) -> Float { fighters[i].root.z + halfWidth }

    /// A blow has landed. Cracks the edge if they stand at it, and says whether this one goes through.
    mutating func strain(_ o: Int, by blow: Blow, force: Float) -> Bool {
        // Everybody can do it with the heaviest kicks they have.
        let own = fighters[1 - o].kit, heaviest = own.style.blows.compactMap { own.blows[$0] }.filter(\.limb.isLeg).map(\.force).max() ?? 1.5
        guard arena.breach == nil, !arena.hasBroken, rules.boss == nil, phase == .fighting else { return false }
        let side = edge(behind: o), near = room(behind: o)
        if arena.cracks[side] >= 2, blow.limb.isLeg, force >= min(1.5, heaviest) - 0.01, near < 140, !fighters[o].isDown { return true }
        if near < 150, force >= 1.1, arena.cracks[side] < 2 {
            arena.cracks[side] += 1
            tell(.edgeCracks(arena.cracks[side]), at: .zero, by: o, on: simd_float3(side == 0 ? -halfWidth : halfWidth, 125, 0))
        }
        return false
    }

    mutating func breakThrough(by i: Int) {
        let o = 1 - i
        arena.rings = []
        for n in 0..<2 { disarm(n) }
        arena.hasBroken = true
        arena.breach = Breach(by: i, way: edge(behind: o) == 1 ? 1 : -1, from: x(o))
    }

    /// Where somebody is during all this. The floor goes on behind the edge.
    private mutating func carry(_ i: Int, to place: Float) {
        fighters[i].root.z = fighters[i].facing * place
        fighters[i].root.x *= 0.9
    }

    mutating func runBreach(_ dt: Float) {
        guard var breach = arena.breach else { return }
        let i = breach.by, o = 1 - i, way = breach.way, wall = halfWidth - 58
        breach.clock += Self.step
        breach.time += dt
        func next(_ stage: Breach.Stage) { (breach.stage, breach.clock, breach.time) = (stage, 0, 0) }
        switch breach.stage {
        case .kick:
            if breach.clock > 0.32 { next(.thrown); breach.from = x(o) * way }
            arena.breach = breach
        case .thrown:
            let share = min(breach.time / 0.13, 1)
            carry(o, to: way * (breach.from + (max(wall, breach.from) - breach.from) * share))
            if share >= 1 {
                next(.wall)
                tell(.edgeHit, at: .zero, by: o, on: simd_float3(way * halfWidth, 125, 0))
            }
            arena.breach = breach
        case .wall:
            carry(o, to: way * max(wall, breach.from))
            if breach.clock > 0.5 {
                next(.burst)
                breach.from = x(o) * way
                breach.lasts = max(fighters[o].landsIn, 0.3)
                fighters[o].health = max(fighters[o].health - 9, 1)
                tell(.edgeBreaks, at: .zero, by: o, on: simd_float3(way * halfWidth, 125, 0))
                arena.cracks = [0, 0]
                (arena.things, arena.zones, arena.drops, arena.flyers, arena.boards, arena.waiting) = ([], [], [], [], [], [])
            }
            arena.breach = breach
        case .burst, .pan, .flight:
            breach.lasts -= dt
            let goal = breach.stage == .flight ? -30 : rules.width - 30
            if breach.lasts > 0 {
                // At an even pace, because nothing in the air holds anybody up.
                breach.from += (goal - breach.from) * min(dt / (breach.lasts + dt), 1)
            } else {
                let lying = (breach.lying ?? 0) + dt
                breach.lying = lying
                breach.from += 330 * exp(-lying * 5.5) * dt
            }
            carry(o, to: way * breach.from)
            if breach.stage == .burst, breach.clock > 0.17 { next(.pan) } else if breach.stage == .pan {
                breach.pan = Ease.soft(breach.clock / 0.27)
                if breach.clock >= 0.27 {
                    // From here on this is the desktop. Everybody is seen where they were.
                    next(.flight)
                    breach.pan = 0
                    breach.from -= rules.width
                    for n in 0..<2 { fighters[n].moveAlong(by: -way * rules.width) }
                    arena.hole = -way
                }
            } else if breach.stage == .flight, let lying = breach.lying, lying > 0.3, fighters[i].isReady { next(.entrance); enter(i, way) }
            arena.breach = breach
        case .entrance:
            if Breach.entrance(of: fighters[i].kit.figure.id) == .leap, breach.time < 1.43 {
                // As fast as the legs run, and a few steps to slow down.
                let share = min(breach.time / 1.43, 1)
                carry(i, to: -way * halfWidth + way * (-175 + 310 * (share < 0.7 ? share * 1.2 : 0.84 + 0.16 * (1 - pow(1 - (share - 0.7) / 0.3, 2)))))
            }
            arena.breach = breach
            if !fighters[o].isDown, fighters[i].isReady, breach.time > 1, abs(x(i)) < halfWidth - 40 { arena.breach = nil }
        }
    }

    private mutating func enter(_ i: Int, _ way: Float) {
        switch Breach.entrance(of: fighters[i].kit.figure.id) {
        case .leap:
            carry(i, to: -way * (halfWidth + 175))
            fighters[i].perform(.leap, from: 0, to: 1.43)
        case .flyingKick:
            carry(i, to: -way * (halfWidth + 35))
            fighters[i].perform(.flyingKick, from: 0, to: 1.05)
        case .walk: carry(i, to: -way * (halfWidth + 55))
        }
    }

    /// Where somebody walks by themselves while nobody fights.
    func mark(of i: Int) -> Float? {
        guard let breach = arena.breach else { return -Self.startMark }
        return breach.stage == .entrance && i == breach.by ? fighters[i].facing * -breach.way * (halfWidth - 110) : nil
    }

    /// How far everything on this desktop has moved out of the picture.
    var shift: Float { arena.breach.map { $0.way * $0.pan * rules.width } ?? 0 }

    #if DEBUG
    /// Puts both where a kick goes through the edge, for looking at it.
    mutating func rehearse(by i: Int) {
        let o = 1 - i, kit = fighters[i].kit, id = kit.style.blows.filter { $0 != .flyingKick && kit.blows[$0]?.limb.isLeg == true }.max { (kit.blows[$0]!.force, $0.rawValue) < (kit.blows[$1]!.force, $1.rawValue) } ?? .roundhouse
        arena.cracks = [2, 2]
        fighters[o].root.z = -halfWidth + 95
        let reach = fighters[i].kit.reaches[id].map { $0.spot.z + $0.travel } ?? 120
        fighters[i].root.z = halfWidth - 95 - reach - 4
        strike(i, id)
    }
    #endif
}
