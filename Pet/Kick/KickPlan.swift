import CoreGraphics
import Foundation

/// A kick animation, with the moment and place the sole lands. Everything is measured from the clip
/// files, in model centimetres and clip seconds.
nonisolated struct KickClip: Equatable, Sendable {
    let id: String
    let file: String
    /// Where in the clip the run-up ends and the kick takes over.
    let start: CGFloat
    let contactTime: CGFloat
    /// When the leg has come down and the pet can stand up straight.
    let end: CGFloat
    /// The sole at contact: how far ahead of the hips, and how high above the ground.
    let soleForward: CGFloat
    let soleHeight: CGFloat
    let kicksWithRightFoot: Bool
    let travel: ClipTravel
    /// Where the stride has to be when the kick starts, counted from the left foot reaching furthest forward, so
    /// that the foot the kick stands on is the next one to come down. See `Footwork`.
    let stride: CGFloat
    /// How fast the body arrives, in centimetres per second.
    let entrySpeed: CGFloat
    /// How much of the body's movement is left after the hit.
    var followThrough: CGFloat = 1

    var windUp: CGFloat { contactTime - start }
    /// The few quick steps it takes to get up to speed, in centimetres.
    var shortestRun: CGFloat { entrySpeed * entrySpeed / 900 + 3 }

    /// A quick front kick with the body upright.
    static let front = KickClip(
        id: "kick_front", file: "dance/Capoeira Pack/pontera.dae",
        start: 0.25, contactTime: 0.60, end: 0.9, soleForward: 80.5, soleHeight: 112, kicksWithRightFoot: true,
        travel: .front, stride: -0.01, entrySpeed: 175
    )
    /// A stronger push kick, leaning back.
    static let push = KickClip(
        id: "kick_push", file: "dance/Capoeira Pack/bencao.dae",
        start: 0.2, contactTime: 0.547, end: 1.03, soleForward: 85, soleHeight: 122, kicksWithRightFoot: true,
        travel: .push, stride: -0.01, entrySpeed: 165
    )
    static let roundhouse = KickClip(
        id: "kick_roundhouse", file: "kick/roundhouse-kick.dae",
        start: 0.64, contactTime: 1.03, end: 1.5, soleForward: 92.5, soleHeight: 108, kicksWithRightFoot: false,
        travel: .roundhouse, stride: 0.09, entrySpeed: 170
    )
    /// A side kick from a run, with its own take-off and landing.
    static let flying = KickClip(
        id: "kick_flying", file: "kick/flying-kick.dae",
        start: 0, contactTime: 0.40, end: 1.28, soleForward: 93, soleHeight: 130, kicksWithRightFoot: false,
        travel: .flyingKick, stride: -0.17, entrySpeed: 240, followThrough: 0.6
    )

    static let grounded = [push, front, roundhouse]
}

/// How far a clip carries the hips forward while the foot it stands on stays put. The clips play on the
/// spot, and the pet is moved by this much instead, so it can go on from wherever the move ends.
nonisolated struct ClipTravel: Equatable, Sendable {
    /// Clip seconds of the first distance.
    let start: CGFloat
    /// Seconds from one distance to the next.
    let interval: CGFloat
    /// Centimetres.
    let distances: [CGFloat]

    /// Follows a smooth curve through the measured distances.
    func distance(at time: CGFloat) -> CGFloat {
        let position = min(max((time - start) / interval, 0), CGFloat(distances.count - 1))
        let index = min(Int(position), distances.count - 2), t = position - CGFloat(index)
        let a = distances[max(index - 1, 0)], b = distances[index]
        let c = distances[index + 1], d = distances[min(index + 2, distances.count - 1)]
        return b + t / 2 * ((c - a) + t * ((2 * a - 5 * b + 4 * c - d) + t * (3 * (b - c) + d - a)))
    }

    func speed(at time: CGFloat) -> CGFloat {
        (distance(at: time + 0.01) - distance(at: time)) / 0.01
    }

    static let push = ClipTravel(start: 0.2, interval: 1.0 / 30, distances: [
        0.0, 0.2, -0.3, -1.1, -1.1, 0.4, 3.4, 7.1, 10.4, 13.8, 17.5, 20.8, 22.7, 23.4,
        23.5, 22.8, 21.7, 20.2, 18.2, 16.0, 13.9, 11.1, 7.9, 5.4, 4.3, 4.3, 4.7, 4.6,
        3.6, 1.7, -0.5,
    ])
    static let front = ClipTravel(start: 0.25, interval: 1.0 / 30, distances: [
        0.0, 2.3, 4.3, 5.9, 6.8, 7.3, 7.8, 8.4, 10.2, 13.3, 15.7, 16.5, 15.9, 14.4,
        12.8, 11.3, 9.9, 8.7, 7.7, 6.7, 5.7, 4.8, 3.8, 2.4, 0.8,
    ])
    static let roundhouse = ClipTravel(start: 0.64, interval: 1.0 / 30, distances: [
        0.0, 2.6, 4.8, 5.9, 6.3, 5.9, 5.0, 3.8, 2.3, 0.9, 0.6, 1.6, 3.4, 4.5,
        5.0, 7.0, 9.9, 12.6, 15.0, 17.5, 19.7, 21.6, 23.5, 25.2, 26.6, 28.1, 29.3, 30.3,
        31.3, 32.4, 33.5, 34.5, 35.4, 36.2,
    ])
    static let flyingKick = ClipTravel(start: 0, interval: 1.0 / 30, distances: [
        0.0, 7.5, 12.4, 15.8, 19.9, 26.1, 31.8, 37.4, 41.9, 45.6, 50.8, 57.8, 64.9, 72.0,
        79.3, 86.2, 92.8, 99.0, 107.0, 115.9, 124.1, 130.7, 137.1, 143.0, 148.3, 153.2, 158.2, 163.3,
        168.0, 171.8, 174.8, 177.1, 178.5, 179.2, 179.7, 180.0, 180.3, 180.5, 180.9, 181.4,
    ])
}

/// A way of coming down from a height, with the moment the feet touch the ground.
nonisolated struct LandingMove: Equatable, Sendable {
    let id: String
    /// Clip seconds at which the feet touch the ground.
    let touchdown: CGFloat
    /// Height of the hips at that moment, and how fast the clip lowers them, in centimetres.
    let hips: CGFloat
    let sinkSpeed: CGFloat
    /// Clip seconds at which the pet is on its feet again.
    let end: CGFloat
    let travel: ClipTravel

    /// Rolls over one shoulder, for a big drop.
    static let roll = LandingMove(id: "landing_roll", touchdown: 0.467, hips: 91, sinkSpeed: 370, end: 1.52, travel: ClipTravel(
        start: 0.467, interval: 1.0 / 30, distances: [
            0.0, 3.2, 6.5, 10.8, 16.7, 24.7, 35.1, 47.8, 61.7, 75.4, 88.1, 99.1, 108.3, 116.7,
            124.6, 131.1, 135.6, 138.8, 142.1, 146.0, 150.4, 155.2, 160.2, 166.0, 172.8, 180.4, 187.9, 194.6,
            200.6, 205.5, 209.5, 212.7, 215.3, 217.7, 220.3, 223.3, 226.1, 228.3, 229.7, 230.8, 231.7,
        ]
    ))
    /// Lands on both feet with bent knees.
    static let crouch = LandingMove(id: "landing_jump", touchdown: 0.367, hips: 78.3, sinkSpeed: 195, end: 0.98, travel: ClipTravel(
        start: 0.367, interval: 1.0 / 15, distances: [0, 9, 14, 19, 23.5, 27.5, 30, 32, 33, 33.5, 33.5]
    ))

    /// Seconds until something thrown up at `speed` has come down by `drop`.
    static func fallTime(drop: CGFloat, upwardSpeed speed: CGFloat, gravity: CGFloat) -> CGFloat {
        (speed + sqrt(max(speed * speed + 2 * gravity * max(drop, 0), 0))) / gravity
    }
}

/// The jump of a flying kick. The hips rise and fall exactly as gravity makes them, and the clip is played
/// faster or slower to fit, so a higher jump also hangs in the air for longer.
nonisolated struct KickJump: Equatable, Sendable {
    /// Clip seconds at which the foot leaves the floor and touches it again.
    static let takeOff: CGFloat = 0.1
    static let touchdown: CGFloat = 0.68
    /// Height of the hips at those moments and at contact, in centimetres.
    static let hipsStanding: CGFloat = 90
    static let hipsAtTakeOff: CGFloat = 107
    static let hipsAtContact: CGFloat = 132.5
    static let hipsAtTouchdown: CGFloat = 90
    private static let gravity: CGFloat = 981

    /// Highest point of the hips, reached when the foot meets the window.
    let peak: CGFloat
    /// Seconds from take-off to the highest point, and from there to the floor.
    let rise: CGFloat
    let fall: CGFloat

    /// `extra` is how much higher than the clip the jump goes, in centimetres.
    init(extra: CGFloat) {
        peak = Self.hipsAtContact + extra
        rise = sqrt(2 * (peak - Self.hipsAtTakeOff) / Self.gravity)
        fall = sqrt(2 * (peak - Self.hipsAtTouchdown) / Self.gravity)
    }

    var contact: CGFloat { Self.takeOff + rise }
    var landing: CGFloat { contact + fall }
    /// How fast the body comes down, in centimetres per second.
    var landingSpeed: CGFloat { Self.gravity * fall }

    /// Height of the hips above the floor `time` seconds after the start, until the landing.
    func hips(at time: CGFloat) -> CGFloat {
        if time < Self.takeOff {
            // Push off: from standing to the speed the jump needs.
            let t = max(time, 0) / Self.takeOff, push = Self.gravity * rise * Self.takeOff
            let a = Self.hipsStanding, b = Self.hipsAtTakeOff
            return a * (2 * t * t * t - 3 * t * t + 1) + b * (3 * t * t - 2 * t * t * t) + push * (t * t * t - t * t)
        }
        let fromPeak = time - contact
        return peak - Self.gravity * fromPeak * fromPeak / 2
    }

    func clipTime(at time: CGFloat, contactTime: CGFloat) -> CGFloat {
        if time < Self.takeOff { return time }
        if time < contact { return Self.takeOff + (time - Self.takeOff) / rise * (contactTime - Self.takeOff) }
        if time < landing { return contactTime + (time - contact) / fall * (Self.touchdown - contactTime) }
        return Self.touchdown + time - landing
    }
}

/// A jump on the spot that comes down on a window with both feet. Clip seconds and centimetres.
nonisolated struct Stomp: Sendable {
    static let clipID = "stomp"
    /// Down into a squat, off the ground, and down again.
    static let start: CGFloat = 0.2
    static let takeOff: CGFloat = 0.78
    static let touchdown: CGFloat = 1.33
    private static let gravity: CGFloat = 981

    let height: CGFloat
    /// As high as a strong jumper gets, if there is room below the top of the screen.
    init(room: CGFloat) { height = min(max(room, 25), 78) }

    var windUp: CGFloat { Self.takeOff - Self.start }
    var speed: CGFloat { sqrt(2 * Self.gravity * height) }
    var airTime: CGFloat { 2 * speed / Self.gravity }
    func rise(at time: CGFloat) -> CGFloat { speed * time - Self.gravity * time * time / 2 }
    func clipTime(at time: CGFloat) -> CGFloat { Self.takeOff + (Self.touchdown - Self.takeOff) * min(time / airTime, 1) }
}

/// Works out how a person would reach a window and kick it. Units are points and y points up.
nonisolated struct KickPlan: Sendable {
    /// Real gravity, at the size the pet is drawn: one model centimetre is `scale` points.
    static func gravity(scale: CGFloat) -> CGFloat { 981 * scale }
    /// About as high as a very good athlete can raise their hips with a running jump, in centimetres.
    static let highestJump: CGFloat = 90
    /// How much of that the flying kick already does by itself.
    static let flyingKickRise: CGFloat = 42

    enum Style: Equatable, Sendable {
        /// One foot stays on the ground.
        case planted
        /// A flying kick from a run.
        case flying(KickJump)
        /// A leap from the top of another window.
        case leap
    }

    struct Arena: Sendable {
        let minX: CGFloat
        let maxX: CGFloat
    }

    let clip: KickClip
    /// 1 when kicking towards the right, -1 towards the left.
    let direction: CGFloat
    /// Where the sole meets the window.
    let contact: CGPoint
    /// The pet's origin when the kick starts and when the sole hits.
    let launch: CGPoint
    let arrival: CGPoint
    let launchVelocity: CGVector
    /// Seconds from the start of the kick to contact.
    let timeToContact: CGFloat
    let style: Style
    /// How fast to arrive at `launch`, in points per second.
    let approachSpeed: CGFloat
    /// Where to go first, when the window cannot be kicked from this side of it. Nil when the pet can just go.
    let runUpStart: CGFloat?

    private static let edgeMargin: CGFloat = 60
    /// The run-up does not stop dead when the kick starts. This is how long its speed takes to fade.
    private static let glideTime: CGFloat = 0.07

    /// Returns nil when no person could reach the window from where the pet stands.
    /// `variation` picks one of the kicks that fit, so they are not always the same. `facing` is the way the pet
    /// already looks, 1 for right, or 0 for the camera.
    static func make(
        window: CGRect, pet: CGPoint, isOnFloor: Bool, arena: Arena, scale: CGFloat, variation: Int = 0, facing: CGFloat = 0
    ) -> KickPlan? {
        guard let height = height(for: window, from: pet.y, isOnFloor: isOnFloor, scale: scale, variation: variation) else { return nil }
        let sides = [CGFloat(1), -1].map {
            side(direction: $0, height: height, window: window, pet: pet, isOnFloor: isOnFloor, arena: arena, scale: scale)
        }
        // Take whatever needs the least walking and turning. Walking round to the other side comes last.
        func cost(_ plan: KickPlan) -> CGFloat {
            let edge = plan.direction > 0 ? window.minX : window.maxX
            let isOffScreen = plan.arrival.x < arena.minX + edgeMargin - 1 || plan.arrival.x > arena.maxX - edgeMargin + 1
            let start = plan.runUpStart ?? pet.x
            return abs(start - pet.x) + abs(plan.launch.x - start) + abs(plan.contact.x - edge) * 0.25
                + (plan.runUpStart != nil ? 700 : 0) + (plan.direction * facing < -0.3 ? 220 : 0) + (isOffScreen ? 100_000 : 0)
        }
        let best = cost(sides[0]) <= cost(sides[1]) ? sides[0] : sides[1]
        // From a window top the pet can only leap as far as its legs allow.
        return isOnFloor || abs(best.launchVelocity.dx) <= 320 * scale ? best : nil
    }

    /// Picks the kick and how far the pet has to rise for it.
    private static func height(
        for window: CGRect, from ground: CGFloat, isOnFloor: Bool, scale: CGFloat, variation: Int
    ) -> (clip: KickClip, contact: CGFloat, rise: CGFloat)? {
        let top = window.maxY - 6, bottom = window.minY + 6
        // Stay on the ground if any kick reaches.
        let grounded = KickClip.grounded.filter { ground + $0.soleHeight * scale >= bottom && ground + $0.soleHeight * scale <= top }
        if !grounded.isEmpty {
            let clip = grounded[abs(variation) % grounded.count]
            return (clip, ground + clip.soleHeight * scale, 0)
        }

        let push = KickClip.push, standing = ground + push.soleHeight * scale
        if standing > top {
            // A small window near the ground: the foot comes over its top edge. A window well below
            // the pet needs a drop onto it.
            let low = ground + KickClip.front.soleHeight * scale
            return isOnFloor ? (.front, min(low, top), 0) : (push, top, top - standing)
        }
        // Aim a little inside the lower edge, or right at it when that is all the pet can reach.
        let clip = isOnFloor ? KickClip.flying : push
        let lowest = ground + clip.soleHeight * scale
        let highest = lowest + (highestJump - (isOnFloor ? flyingKickRise : 0)) * scale
        guard bottom <= highest else { return nil }
        let contact = max(min(window.minY + min(60, window.height * 0.2), highest, top), min(lowest, top))
        return (clip, contact, contact - lowest)
    }

    private static func side(
        direction: CGFloat, height: (clip: KickClip, contact: CGFloat, rise: CGFloat),
        window: CGRect, pet: CGPoint, isOnFloor: Bool, arena: Arena, scale: CGFloat
    ) -> KickPlan {
        let clip = height.clip
        let reach = clip.soleForward * scale
        let gravity = gravity(scale: scale)
        let edge = direction > 0 ? window.minX : window.maxX
        // Stay on screen: beside a screen edge, the pet kicks from in front of the window instead.
        var contactX = direction > 0
            ? min(max(edge, arena.minX + edgeMargin + reach), max(edge, window.midX))
            : max(min(edge, arena.maxX - edgeMargin - reach), min(edge, window.midX))
        var runUpStart: CGFloat?
        if isOnFloor {
            let time = clip == .flying ? KickJump(extra: height.rise / scale).contact : clip.windUp
            let wayIn = carry(of: clip, at: clip.contactTime, after: time) * scale + reach, steps = clip.shortestRun * scale
            let far = direction > 0 ? window.maxX - 14 : window.minX + 14
            // The kick begins a few steps from here at the earliest. When that is already in front of the window, the
            // foot goes through the glass there. Nobody backs away from a window first to kick its edge.
            let nearest = pet.x + direction * (steps + wayIn)
            let end = nearest - direction * reach
            if (nearest - contactX) * direction <= 0 {
                // Far enough away for the edge.
            } else if (far - nearest) * direction >= 0, end > arena.minX + edgeMargin, end < arena.maxX - edgeMargin {
                contactX = nearest
            } else {
                // Not enough window left on this side, so it has to be approached from beside it.
                let start = contactX - direction * (wayIn + steps)
                runUpStart = min(max(start, arena.minX + edgeMargin), arena.maxX - edgeMargin)
            }
        }
        let contact = CGPoint(x: contactX, y: height.contact)
        let ground = isOnFloor ? 0 : pet.y
        // On the floor the pet stays put and only its hips rise, see `KickJump`.
        let arrival = CGPoint(x: contactX - direction * reach, y: ground + (isOnFloor ? 0 : height.rise))

        let style: Style, time: CGFloat, approach: CGFloat
        var launch = CGPoint(x: arrival.x, y: ground), velocity = CGVector.zero
        if !isOnFloor {
            // The sole lands at the top of the leap, where the body is steadiest.
            style = .leap
            time = max(sqrt(2 * max(height.rise, 0) / gravity), 0.34)
            approach = 0
            launch = pet
            velocity = CGVector(dx: (arrival.x - pet.x) / time, dy: (arrival.y - pet.y) / time + gravity * time / 2)
        } else if clip == .flying {
            let jump = KickJump(extra: height.rise / scale)
            style = .flying(jump)
            time = jump.contact
            approach = clip.entrySpeed * scale
            launch.x -= direction * carry(of: clip, at: clip.contactTime, after: time) * scale
        } else {
            style = .planted
            time = clip.windUp
            approach = clip.entrySpeed * scale
            launch.x -= direction * carry(of: clip, at: clip.contactTime, after: time) * scale
        }
        if isOnFloor { launch.x = min(max(launch.x, arena.minX + edgeMargin), arena.maxX - edgeMargin) }

        // Already past the spot, with nowhere to go back to: kick from right here.
        if isOnFloor, runUpStart == nil, (launch.x - pet.x) * direction < 0 { launch.x = pet.x }
        return KickPlan(
            clip: clip, direction: direction, contact: contact, launch: launch, arrival: arrival,
            launchVelocity: velocity, timeToContact: time, style: style, approachSpeed: approach, runUpStart: runUpStart
        )
    }

    /// The pet's origin `time` seconds into the kick. The hips of a flying kick are given by its `KickJump`.
    func position(at time: CGFloat, scale: CGFloat) -> CGPoint {
        switch style {
        case .planted, .flying:
            return CGPoint(x: carried(at: time, scale: scale), y: launch.y)
        case .leap:
            return CGPoint(
                x: launch.x + launchVelocity.dx * time,
                y: launch.y + launchVelocity.dy * time - Self.gravity(scale: scale) * time * time / 2
            )
        }
    }

    /// Where the clip is `time` seconds after the kick started.
    func clipTime(at time: CGFloat) -> CGFloat {
        switch style {
        case .planted: clip.start + time
        case .flying(let jump): jump.clipTime(at: time, contactTime: clip.contactTime)
        case .leap: clip.contactTime + (time - timeToContact) * min(1, clip.contactTime / timeToContact)
        }
    }

    /// How far the kick has moved the body when its clip is at `clipTime`, in centimetres.
    private static func carry(of clip: KickClip, at clipTime: CGFloat, after time: CGFloat) -> CGFloat {
        let glide = max(clip.entrySpeed - clip.travel.speed(at: clip.start), 0)
        return clip.travel.distance(at: clipTime) - clip.travel.distance(at: clip.start)
            + glide * glideTime * (1 - exp(-time / glideTime))
    }

    /// Follows the clip's own movement. It is stretched or shortened a little when there was no room for
    /// the whole run-up, so the pet is always at `arrival` on contact.
    private func carried(at time: CGFloat, scale: CGFloat) -> CGFloat {
        let done = Self.carry(of: clip, at: clipTime(at: time), after: time)
        let toContact = Self.carry(of: clip, at: clip.contactTime, after: timeToContact)
        if time >= timeToContact || toContact < 1 {
            return arrival.x + direction * (done - toContact) * clip.followThrough * scale
        }
        return launch.x + (arrival.x - launch.x) * done / toContact
    }

    /// How far the hips rise above standing height, in centimetres.
    func hipRise(scale: CGFloat) -> CGFloat {
        switch style {
        case .planted: 0
        case .flying(let jump): jump.peak - KickJump.hipsStanding
        case .leap: max(arrival.y - launch.y, 0) / scale
        }
    }
}
