import simd

/// Where a blow is aimed, and so how it has to be blocked.
nonisolated enum Level: Int, Codable, Sendable {
    /// At the head. Goes over anyone who ducks.
    case high
    /// At the body. Has to be blocked standing up.
    case mid
    /// At the legs. Has to be blocked ducked down.
    case low
}

/// One way of hitting someone. Times are in sixtieths of a second, lengths in centimetres.
nonisolated struct Blow: Sendable {
    enum ID: String, CaseIterable, Codable, Sendable {
        case jab, cross, hook, uppercut, bodyBlow, elbow, backfist, palm, swipe, swipeBack, slam
        case snapKick, pushKick, sideKick, highKick, stepHighKick, roundhouse, lowKick, knee, sweep, longSweep
        case crescent, spinningCrescent, heelWheel, spinningBackKick, flyingKick
        /// With something in the hand.
        case smash
    }

    enum Motion: Sendable {
        case gesture(Gesture)
        /// From one second of a recording to another, with the moment it lands.
        case recorded(MotionLibrary.Name, from: Float, lands: Float, to: Float)
    }

    /// The part of the body that hits.
    enum Limb: Equatable, Sendable {
        case fist(Side), elbow(Side), foot(Side), shin(Side), knee(Side)
        case bothFists
        /// Whatever the right hand holds.
        case tool

        var side: Side {
            switch self {
            case .fist(let side), .elbow(let side), .foot(let side), .shin(let side), .knee(let side): side
            case .bothFists, .tool: .right
            }
        }
        var isTool: Bool { if case .tool = self { true } else { false } }
        var isLeg: Bool {
            switch self {
            case .foot, .shin, .knee: true
            default: false
            }
        }
    }

    /// What it does to someone who does not block it.
    enum Effect: Int, Codable, Sendable {
        /// A flinch, and it is over.
        case flinch
        /// Loses their balance and has to catch it again.
        case stagger
        /// Goes down.
        case floor
        /// Has the legs taken away.
        case trip
    }

    let id: ID
    let name: String
    var motion: Motion
    var limb: Limb
    let level: Level
    /// Until it can land, how long it can, and until the next thing can be done.
    var startup: Float
    let active: Float
    var recovery: Float
    let damage: Float
    /// 1 is a hard punch.
    let force: Float
    let effect: Effect
    /// How long the other one is busy after being hit, and after blocking it.
    let stun: Float
    let blockStun: Float
    /// How far it drives the other one back, in centimetres.
    let push: Float
    /// How much further than usual it can step to get there.
    let lunge: Float
    /// Comes round from the side, so stepping aside does not help.
    var isRound = false
    /// Passes below anything aimed at the head.
    var isDucking = false
    /// 0 is an open hand, 1 a fist.
    var grip: Float = 1

    var total: Float { startup + active + recovery }

    /// How a thing is held during a recorded swing, see `Gesture.tilt`. -1 is the beginning, 0 the moment it lands, 1 the end.
    static func tilt(at share: Float) -> Float { swingTilt.number(share) }
    private static let swingTilt = Track([(-1, 1.5), (-0.55, 2.2), (-0.2, 1.45), (0, 0.7), (0.2, 0.3), (0.65, 1.0), (1, 1.5)])

    /// A blow with whatever is in the hand. Its shape and weight decide everything: what is heavy far from the hand is slow and
    /// hits hard, and what is long reaches far.
    static func smash(with shape: Thing.Shape) -> Blow {
        // How hard it is to swing round the hand.
        let swing = shape.mass * (shape.balance * shape.balance + shape.inertia.z) / 1800, slow = min(max(pow(max(swing, 0.02), 0.42), 0.4), 2.1), isLong = shape.reach > 62
        let damage = min(6 + 6.5 * slow + shape.mass * 0.9, 21), startup = (isLong ? 14 : 13) + 7.5 * slow
        return Blow(
            id: .smash, name: "Smash", motion: isLong ? .recorded(.swingAcross, from: 0.42, lands: 0.735, to: 1.5) : .recorded(.swingDown, from: 0.3, lands: 0.81, to: 1.55), limb: .tool, level: .mid, startup: startup, active: 5, recovery: 13 + 9 * slow,
            damage: damage, force: min(0.85 + 0.45 * slow, 1.9), effect: slow > 1.25 ? .floor : .stagger, stun: 27, blockStun: 14 + 5 * slow, push: 34 + 26 * slow, lunge: 36, isRound: isLong
        )
    }

    static let all: [ID: Blow] = Dictionary(uniqueKeysWithValues: [
        Blow(id: .jab, name: "Jab", motion: .gesture(.jab), limb: .fist(.left), level: .high, startup: 10, active: 3, recovery: 13,
             damage: 4, force: 0.55, effect: .flinch, stun: 18, blockStun: 12, push: 16, lunge: 40),
        Blow(id: .cross, name: "Cross", motion: .gesture(.cross), limb: .fist(.right), level: .high, startup: 13, active: 3, recovery: 17,
             damage: 7, force: 0.95, effect: .flinch, stun: 22, blockStun: 15, push: 28, lunge: 46),
        Blow(id: .hook, name: "Hook", motion: .gesture(.hook), limb: .fist(.left), level: .high, startup: 16, active: 4, recovery: 18,
             damage: 9, force: 1.15, effect: .stagger, stun: 27, blockStun: 15, push: 42, lunge: 42, isRound: true),
        Blow(id: .uppercut, name: "Uppercut", motion: .recorded(.flipAndUppercut, from: 3.7, lands: 3.975, to: 4.87), limb: .fist(.right), level: .mid, startup: 17, active: 4, recovery: 33,
             damage: 13, force: 1.5, effect: .floor, stun: 30, blockStun: 12, push: 40, lunge: 34),
        Blow(id: .bodyBlow, name: "Body Blow", motion: .gesture(.bodyBlow), limb: .fist(.right), level: .mid, startup: 15, active: 3, recovery: 18,
             damage: 8, force: 1.0, effect: .flinch, stun: 23, blockStun: 15, push: 34, lunge: 46, isDucking: true),
        Blow(id: .elbow, name: "Elbow", motion: .gesture(.elbow), limb: .elbow(.right), level: .mid, startup: 14, active: 3, recovery: 19,
             damage: 10, force: 1.25, effect: .stagger, stun: 26, blockStun: 16, push: 46, lunge: 42),
        Blow(id: .backfist, name: "Spinning Backfist", motion: .gesture(.backfist), limb: .fist(.right), level: .high, startup: 22, active: 4, recovery: 24,
             damage: 14, force: 1.5, effect: .floor, stun: 32, blockStun: 19, push: 60, lunge: 38, isRound: true),
        Blow(id: .palm, name: "Palm Strike", motion: .gesture(.palm), limb: .fist(.left), level: .mid, startup: 14, active: 3, recovery: 18,
             damage: 8, force: 1.0, effect: .flinch, stun: 22, blockStun: 17, push: 60, lunge: 38),
        Blow(id: .swipe, name: "Claw", motion: .gesture(.swipe), limb: .fist(.right), level: .high, startup: 17, active: 5, recovery: 20,
             damage: 9, force: 1.15, effect: .flinch, stun: 25, blockStun: 18, push: 40, lunge: 34, isRound: true),
        Blow(id: .swipeBack, name: "Back Claw", motion: .gesture(.swipeBack), limb: .fist(.left), level: .mid, startup: 16, active: 5, recovery: 20,
             damage: 9, force: 1.15, effect: .flinch, stun: 25, blockStun: 18, push: 40, lunge: 34, isRound: true),
        Blow(id: .slam, name: "Slam", motion: .gesture(.slam), limb: .bothFists, level: .mid, startup: 24, active: 5, recovery: 26,
             damage: 18, force: 1.8, effect: .floor, stun: 34, blockStun: 22, push: 45, lunge: 46),

        Blow(id: .snapKick, name: "Snap Kick", motion: .recorded(.snapKick, from: 0.25, lands: 0.6, to: 1.02), limb: .foot(.right), level: .mid, startup: 16, active: 4, recovery: 20,
             damage: 9, force: 1.1, effect: .flinch, stun: 24, blockStun: 15, push: 52, lunge: 38),
        Blow(id: .pushKick, name: "Push Kick", motion: .recorded(.pushKick, from: 0.2, lands: 0.56, to: 1.06), limb: .foot(.right), level: .mid, startup: 18, active: 4, recovery: 24,
             damage: 11, force: 1.3, effect: .stagger, stun: 27, blockStun: 17, push: 100, lunge: 42),
        Blow(id: .sideKick, name: "Side Kick", motion: .recorded(.sideKick, from: 0.14, lands: 0.55, to: 1.1), limb: .foot(.right), level: .mid, startup: 20, active: 4, recovery: 25,
             damage: 13, force: 1.45, effect: .stagger, stun: 29, blockStun: 18, push: 105, lunge: 46),
        Blow(id: .highKick, name: "High Kick", motion: .recorded(.highKick, from: 0.1, lands: 0.44, to: 1.1), limb: .foot(.left), level: .high, startup: 17, active: 4, recovery: 27,
             damage: 14, force: 1.55, effect: .floor, stun: 32, blockStun: 16, push: 55, lunge: 40, isRound: true),
        Blow(id: .stepHighKick, name: "Stepping High Kick", motion: .recorded(.stepHighKick, from: 0.34, lands: 0.87, to: 1.66), limb: .foot(.left), level: .high, startup: 26, active: 4,
             recovery: 29, damage: 16, force: 1.65, effect: .floor, stun: 34, blockStun: 20, push: 65, lunge: 52, isRound: true),
        Blow(id: .roundhouse, name: "Roundhouse", motion: .recorded(.roundhouse, from: 0.62, lands: 0.99, to: 1.5), limb: .foot(.left), level: .mid, startup: 19, active: 4, recovery: 24,
             damage: 13, force: 1.45, effect: .stagger, stun: 29, blockStun: 18, push: 62, lunge: 38, isRound: true),
        Blow(id: .lowKick, name: "Low Kick", motion: .gesture(.lowKick), limb: .shin(.right), level: .low, startup: 16, active: 4, recovery: 20,
             damage: 6, force: 1.0, effect: .flinch, stun: 20, blockStun: 11, push: 14, lunge: 30, isRound: true),
        Blow(id: .knee, name: "Knee", motion: .gesture(.knee), limb: .knee(.right), level: .mid, startup: 15, active: 3, recovery: 20,
             damage: 11, force: 1.35, effect: .stagger, stun: 27, blockStun: 15, push: 44, lunge: 40),
        Blow(id: .sweep, name: "Sweep", motion: .recorded(.sweep, from: 0.24, lands: 0.6, to: 1.15), limb: .foot(.left), level: .low, startup: 21, active: 6, recovery: 27,
             damage: 8, force: 1.1, effect: .trip, stun: 30, blockStun: 9, push: 12, lunge: 40, isRound: true),
        Blow(id: .longSweep, name: "Long Sweep", motion: .recorded(.longSweep, from: 0.36, lands: 0.84, to: 1.52), limb: .foot(.right), level: .low, startup: 25, active: 6, recovery: 30,
             damage: 11, force: 1.25, effect: .trip, stun: 32, blockStun: 8, push: 12, lunge: 54, isRound: true, isDucking: true),
        Blow(id: .crescent, name: "Crescent Kick", motion: .recorded(.crescent, from: 0.5, lands: 0.9, to: 1.5), limb: .foot(.left), level: .mid, startup: 21, active: 6, recovery: 26,
             damage: 12, force: 1.35, effect: .stagger, stun: 28, blockStun: 19, push: 52, lunge: 42, isRound: true),
        Blow(id: .spinningCrescent, name: "Spinning Crescent", motion: .recorded(.spinningCrescent, from: 0.55, lands: 1.25, to: 1.63), limb: .foot(.left), level: .high, startup: 31, active: 5,
             recovery: 27, damage: 19, force: 1.85, effect: .floor, stun: 36, blockStun: 24, push: 75, lunge: 50, isRound: true),
        Blow(id: .heelWheel, name: "Heel Wheel", motion: .recorded(.heelWheel, from: 0.66, lands: 1.19, to: 1.73), limb: .foot(.right), level: .mid, startup: 27, active: 5, recovery: 30,
             damage: 18, force: 1.8, effect: .floor, stun: 36, blockStun: 17, push: 70, lunge: 46, isRound: true, isDucking: true),
        Blow(id: .spinningBackKick, name: "Spinning Back Kick", motion: .recorded(.spinningBackKick, from: 1.28, lands: 1.8, to: 2.3), limb: .foot(.right), level: .mid, startup: 25, active: 4,
             recovery: 28, damage: 18, force: 1.85, effect: .floor, stun: 36, blockStun: 22, push: 115, lunge: 46),
        Blow(id: .flyingKick, name: "Flying Kick", motion: .recorded(.flyingKick, from: 0.0, lands: 0.42, to: 1.05), limb: .foot(.left), level: .mid, startup: 26, active: 6, recovery: 30,
             damage: 18, force: 1.9, effect: .floor, stun: 36, blockStun: 24, push: 110, lunge: 60),
    ].map { ($0.id, $0) })
}
