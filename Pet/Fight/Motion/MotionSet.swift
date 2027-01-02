import simd

/// Which recordings someone fights with. Where there is none, something made up takes its place.
nonisolated struct MotionSet: Sendable {
    /// On guard: where it stands, and how it gets about.
    enum Gait: Int, CaseIterable, Sendable { case idle, ahead, back, run, left, right }

    /// Done once, from beginning to end.
    enum Action: Hashable, Sendable {
        /// To one side, as seen from the fighter.
        case aside(Side)
        /// A quick way in, and a quick way out.
        case dash, hop
        /// Comes to a halt out of a run.
        case stop
        case jump(Course)
        /// Dips the head under a blow, going in or going back.
        case slip(isAhead: Bool)
        /// Takes a blow on the arms.
        case guarded(Weight)
        /// Takes a blow and stays up.
        case hurt(Spot, Weight, From)
        /// Goes down.
        case drop(Drop)
        /// Gets up, from lying on the back or face down.
        case rise(isOnBack: Bool)
        /// Down to the floor for something, and throwing it.
        case take, toss
        /// A heel into the floor.
        case stomp
    }
    enum Course: Sendable { case up, ahead, back }
    /// Ways of going down: flat on the back, sent flying, with the feet swept away, turning and on to the face, or folding up.
    enum Drop: CaseIterable, Sendable { case back, flying, swept, face, seat }
    enum Spot: Sendable { case head, belly, ribs, legs }
    enum Weight: Int, Sendable { case light, medium, heavy }
    /// Which side the blow came from, as seen from whoever takes it.
    enum From: Sendable { case ahead, left, right }

    /// One moment of a recording.
    struct Still: Sendable {
        let name: MotionLibrary.Name
        let time: Float
    }

    /// A way of doing a blow.
    struct Way: Sendable {
        let motion: Blow.Motion
        var limb: Blow.Limb?
        var startup: Float?
        var recovery: Float?
        /// 0 is an open hand.
        var grip: Float?
    }

    var gaits: [Gait: Passage] = [:]
    var actions: [Action: Passage] = [:]
    /// All the way down, under anything that comes high.
    var duck: Still?
    /// Arms up.
    var cover: Still?
    /// Blows this fighter does in a way of their own.
    var blows: [Blow.ID: Way] = [:]
    /// Has a walk of its own, arms included. Everybody else keeps the arms the way they hold them on guard.
    var hasOwnSteps = false

    static func of(_ figure: Figure) -> MotionSet {
        var set = all[figure.id] ?? MotionSet()
        set.gaits.merge(steps) { own, _ in own }
        set.actions.merge(common) { own, _ in own }
        set.blows.merge(strikes) { own, _ in own }
        set.cover = set.cover ?? Still(name: .blockHigh, time: 0.95)
        return set
    }

    // MARK: What everybody does unless they have a way of their own

    private static let steps: [Gait: Passage] = [.idle: Passage(name: .mmaIdle), .ahead: Passage(name: .longStepAhead), .back: Passage(name: .longStepBack),
        .run: Passage(name: .fightRun), .left: Passage(name: .strafeLeft), .right: Passage(name: .strafeRight)]

    private static let common: [Action: Passage] = [
        .aside(.left): Passage(name: .longStepLeft, from: 0.05, to: 0.62), .aside(.right): Passage(name: .longStepRight, from: 0.05, to: 0.66),
        .dash: Passage(name: .longStepAhead, from: 0.1, to: 0.92), .hop: Passage(name: .longStepBack, from: 0.1, to: 0.76),
        .stop: Passage(name: .runStop, from: 0, to: 0.52),
        .jump(.up): Passage(name: .jumpUp, from: 0.5, to: 1.42), .jump(.ahead): Passage(name: .jumpAhead, from: 0.56, to: 1.3, spread: simd_float2(0.3, 1.3)),
        .jump(.back): Passage(name: .jumpBack, from: 0.1, to: 0.92, spread: simd_float2(0.3, 1.1)),
        .slip(isAhead: true): Passage(name: .slipAhead, from: 0.04, to: 0.64, spread: simd_float2(0.8, 0.7)), .slip(isAhead: false): Passage(name: .slipBack, from: 0.02, to: 0.6),
        // The moment is when the body hits the floor.
        .drop(.back): Passage(name: .knockoutBack, from: 1.08, to: 2.5, spread: simd_float2(0.3, 1), moment: 2.14), .drop(.flying): Passage(name: .flyBack, from: 0.03, to: 1.55, moment: 0.8),
        .drop(.swept): Passage(name: .sweepFall, from: 0.74, to: 1.9, moment: 1.36), .drop(.face): Passage(name: .knockoutFront, from: 1.16, to: 3.9, moment: 2.92),
        .drop(.seat): Passage(name: .punchDown, from: 0.04, to: 1.55, moment: 0.98),
        .rise(isOnBack: true): Passage(name: .getUpFromBack, from: 3.25, to: 5.7), .rise(isOnBack: false): Passage(name: .getUpFromFront, from: 2.6, to: 5.75),
        .stomp: Passage(name: .stomp, from: 0.03, to: 0.9, moment: 0.455),
        .take: Passage(name: .pickUp, from: 0.42, to: 1.6, moment: 1.02), .toss: Passage(name: .throwObject, from: 0.42, to: 1.3, moment: 0.86),
        .guarded(.medium): Passage(name: .blockLow, from: 0.2, to: 1.1), .guarded(.heavy): Passage(name: .blockHigh, from: 0.16, to: 1.2),
        // A punch with the left hand comes from the right, for whoever it hits.
        .hurt(.head, .light, .ahead): Passage(name: .hitHeadLight, from: 0.03), .hurt(.head, .light, .right): Passage(name: .hitHeadLightLeft, from: 0.03),
        .hurt(.head, .light, .left): Passage(name: .hitHeadLightRight, from: 0.03),
        .hurt(.head, .medium, .ahead): Passage(name: .hitHeadMedium, from: 0.03), .hurt(.head, .medium, .right): Passage(name: .hitHeadMediumLeft, from: 0.03),
        .hurt(.head, .medium, .left): Passage(name: .hitHeadMediumRight, from: 0.03),
        .hurt(.head, .heavy, .ahead): Passage(name: .hitHeadHeavy, from: 0.02), .hurt(.head, .heavy, .right): Passage(name: .hitHeadHeavyLeft, from: 0.12),
        .hurt(.head, .heavy, .left): Passage(name: .hitHeadHeavyRight, from: 0.03),
        .hurt(.belly, .medium, .ahead): Passage(name: .hitBelly, from: 0.08), .hurt(.belly, .heavy, .ahead): Passage(name: .hitBellyHeavy, from: 0.1),
        .hurt(.ribs, .medium, .right): Passage(name: .hitRibs, from: 0.08), .hurt(.ribs, .heavy, .right): Passage(name: .hitRibsHeavy, from: 0.11),
        .hurt(.ribs, .medium, .left): Passage(name: .hitRibs, from: 0.08, isMirrored: true), .hurt(.ribs, .heavy, .left): Passage(name: .hitRibsHeavy, from: 0.11, isMirrored: true),
    ]

    private static let strikes: [Blow.ID: Way] = [
        .jab: Way(motion: .recorded(.jab, from: 0.14, lands: 0.385, to: 0.88)),
        .cross: Way(motion: .recorded(.crossPunch, from: 0.74, lands: 1.07, to: 1.56)),
        .hook: Way(motion: .recorded(.hook, from: 0.2, lands: 0.475, to: 1.1)),
        .bodyBlow: Way(motion: .recorded(.rearHook, from: 0.34, lands: 0.65, to: 1.3)),
        .elbow: Way(motion: .recorded(.elbow, from: 0.42, lands: 0.69, to: 1.25)),
        .palm: Way(motion: .recorded(.cross, from: 0.42, lands: 0.74, to: 1.3), limb: .fist(.right), grip: 0.1),
        .lowKick: Way(motion: .recorded(.lowKick, from: 0.24, lands: 0.575, to: 1.12)),
        .knee: Way(motion: .recorded(.knee, from: 0.36, lands: 0.73, to: 1.3)),
        .backfist: Way(motion: .recorded(.spinAcross, from: 0.36, lands: 1.02, to: 1.8), startup: 24),
    ]
    /// Back on the feet in one jump.
    private static let kipUp: [Action: Passage] = [.rise(isOnBack: true): Passage(name: .kipUp, from: 0.42, to: 1.68)]

    private static let kickboxing: [Blow.ID: Way] = [
        .roundhouse: Way(motion: .recorded(.midKick, from: 0.24, lands: 0.66, to: 1.2), limb: .foot(.right)),
        .highKick: Way(motion: .recorded(.mmaHighKick, from: 0.2, lands: 0.66, to: 1.45), limb: .foot(.right)),
        .stepHighKick: Way(motion: .recorded(.mmaRoundhouse, from: 0.28, lands: 0.735, to: 1.5), limb: .foot(.right)),
        .sideKick: Way(motion: .recorded(.mmaSideKick, from: 0.16, lands: 0.6, to: 1.15), limb: .foot(.left)),
        .spinningBackKick: Way(motion: .recorded(.mmaSpinningBackKick, from: 0.34, lands: 0.95, to: 1.55), limb: .foot(.right)),
        .pushKick: Way(motion: .recorded(.thrustKick, from: 0.46, lands: 0.97, to: 1.5), limb: .foot(.right)),
        .snapKick: Way(motion: .recorded(.thrustKick, from: 0.5, lands: 0.9, to: 1.4), limb: .foot(.right)),
    ]

    private static let all: [String: MotionSet] = [
        // The ginga: never still, and always one arm in front of the face.
        "jackie": MotionSet(
            gaits: [
                .idle: Passage(name: .gingaSway, spread: simd_float2(0.42, 0.8)), .ahead: Passage(name: .gingaAhead, spread: simd_float2(0.3, 1), isHalf: true),
                .back: Passage(name: .gingaBack, spread: simd_float2(0.5, 1), isHalf: true),
            ],
            actions: [
                .aside(.right): Passage(name: .dodgeUnder, from: 0.33, to: 0.8), .aside(.left): Passage(name: .dodgeUnder, from: 0.33, to: 0.8, isMirrored: true),
                .rise(isOnBack: true): kipUp[.rise(isOnBack: true)]!,
            ],
            duck: Still(name: .duckUnder, time: 0.58), hasOwnSteps: true
        ),
        "michelle": MotionSet(gaits: [.idle: Passage(name: .guardIdle)], actions: kipUp, blows: [.pushKick: kickboxing[.pushKick]!]),
        "aj": MotionSet(gaits: [.idle: Passage(name: .boxerIdle)], blows: kickboxing),
        "ninja": MotionSet(gaits: [.idle: Passage(name: .ninjaIdle, spread: simd_float2(1, 0.5), isMirrored: true)], actions: kipUp, blows: kickboxing.filter { $0.key != .spinningBackKick }),
        "kachujin": MotionSet(gaits: [.idle: Passage(name: .mmaIdle)], blows: kickboxing),
        "copzombie": MotionSet(
            gaits: [.idle: Passage(name: .zombieIdle)],
            actions: [
                .jump(.up): Passage(name: .jumpHeavy, from: 0.6, to: 1.66),
                .drop(.back): Passage(name: .zombieFallBack, from: 0.12, to: 2.4, moment: 1.84), .drop(.face): Passage(name: .zombieFallFront, from: 0.34, to: 2.9, moment: 2.3),
                .rise(isOnBack: true): Passage(name: .zombieGetUp, from: 0.3, to: 2.6), .hurt(.head, .light, .ahead): Passage(name: .zombieFlinch, from: 0.27), .hurt(.belly, .heavy, .ahead): Passage(name: .zombieStumble, from: 0.3),
            ],
            blows: [
                .swipe: Way(motion: .recorded(.zombieSwipe, from: 0.62, lands: 1.03, to: 1.8)), .slam: Way(motion: .recorded(.zombieSlam, from: 0.86, lands: 1.45, to: 2.5)),
                .pushKick: Way(motion: .recorded(.zombieKick, from: 0.56, lands: 1.06, to: 1.75), limb: .foot(.right)),
                .roundhouse: kickboxing[.roundhouse]!,
            ]
        ),
    ]
}

/// Part of a recording.
nonisolated struct Passage: Sendable {
    let name: MotionLibrary.Name
    var from: Float = 0
    /// Nil is the end.
    var to: Float?
    /// How much of the way over the floor is kept, sideways and ahead.
    var spread = simd_float2(1, 1)
    /// Plays to the end and back again, for something that does not end where it began.
    var isBackAndForth = false
    /// Ends the other way round, with the other foot in front. The second half of a round is the first one seen in a mirror.
    var isHalf = false
    /// Left and right swapped.
    var isMirrored = false
    /// When whatever it is for happens.
    var moment: Float?
}
