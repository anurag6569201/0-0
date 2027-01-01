import simd

/// How someone stands when they are ready to fight, and how they move about in it. Everyone has their own.
nonisolated struct Stance: Sendable {
    /// Standing, with the left foot and the left hand in front.
    let plan: BodyPlan
    /// How lively: centimetres up and down, from side to side, and how many times a second.
    let bounce: Float
    let sway: Float
    let tempo: Float
    /// How much the hands and the chest move with every breath.
    let breath: Float

    static func of(_ figure: Figure) -> Stance {
        switch figure.id {
        case "jackie": dancer
        case "michelle": skater
        case "aj": boxer
        case "ninja": shadow
        case "kachujin": swordless
        default: undead
        }
    }

    private static func make(
        hips: Float, pelvis: simd_float3, chest: simd_float3, head: simd_float3, left: BodyPlan.Hand, right: BodyPlan.Hand, front: (Float, Float, Float), back: (Float, Float, Float),
        heel: Float = 0.12, bounce: Float, sway: Float, tempo: Float, breath: Float
    ) -> Stance {
        var plan = BodyPlan(
            left: left, right: right, leftFoot: BodyPlan.Foot(place: simd_float3(front.0, 0, front.1), yaw: front.2),
            rightFoot: BodyPlan.Foot(place: simd_float3(back.0, 0, back.1), yaw: back.2, heel: heel)
        )
        (plan.hips, plan.pelvis, plan.chest, plan.head) = (simd_float3(0, hips, 0), pelvis, chest, head)
        return Stance(plan: plan, bounce: bounce, sway: sway, tempo: tempo, breath: breath)
    }
    private typealias Hand = BodyPlan.Hand

    /// Loose and low, with open hands and a lot of sway.
    private static let dancer = make(
        hips: -15, pelvis: simd_float3(-0.72, -0.02, 0.04), chest: simd_float3(-0.58, 0.2, 0.02), head: simd_float3(-0.14, 0.1, 0.02),
        left: Hand(place: simd_float3(4, 3, 35), elbow: 0.5, roll: 0.5, grip: 0.45), right: Hand(place: simd_float3(-9, -2, 23), elbow: 0.55, roll: 0.4, grip: 0.45),
        front: (8, 28, -0.3), back: (-13, -25, -1.05), bounce: 1.6, sway: 4.2, tempo: 0.62, breath: 1
    )
    /// Upright and springy.
    private static let skater = make(
        hips: -11, pelvis: simd_float3(-0.66, -0.02, 0.03), chest: simd_float3(-0.55, 0.14, 0), head: simd_float3(-0.12, 0.08, 0.05),
        left: Hand(place: simd_float3(5, 1, 33), elbow: 0.42, roll: 0.7), right: Hand(place: simd_float3(-8, 1, 21), elbow: 0.5, roll: 0.6),
        front: (8, 24, -0.25), back: (-11, -21, -1.0), heel: 0.2, bounce: 2.2, sway: 1.8, tempo: 1.05, breath: 1
    )
    /// Hands high and tight, on the balls of the feet.
    private static let boxer = make(
        hips: -12, pelvis: simd_float3(-0.68, 0.02, 0.03), chest: simd_float3(-0.62, 0.22, 0.02), head: simd_float3(-0.16, 0.2, 0.02),
        left: Hand(place: simd_float3(3, 7, 30), elbow: 0.25, roll: 0.35), right: Hand(place: simd_float3(-8, 5, 18), elbow: 0.22, roll: 0.25),
        front: (9, 25, -0.3), back: (-12, -22, -0.95), heel: 0.3, bounce: 1.9, sway: 1.5, tempo: 1.2, breath: 1
    )
    /// Deep and still, one open hand out in front.
    private static let shadow = make(
        hips: -21, pelvis: simd_float3(-0.95, 0.02, 0.03), chest: simd_float3(-0.9, 0.16, 0), head: simd_float3(-0.1, 0.06, 0),
        left: Hand(place: simd_float3(5, -2, 41), elbow: 0.35, roll: 0.15, grip: 0.15), right: Hand(place: simd_float3(-8, -3, 16), elbow: 0.7, roll: 0.3, grip: 0.3),
        front: (6, 33, -0.15), back: (-13, -30, -1.25), heel: 0, bounce: 0.6, sway: 0.9, tempo: 0.5, breath: 0.7
    )
    /// Balanced and formal: the front hand guards, the back one waits at the ribs.
    private static let swordless = make(
        hips: -15, pelvis: simd_float3(-0.8, 0, 0.02), chest: simd_float3(-0.72, 0.08, 0), head: simd_float3(-0.1, 0.04, 0),
        left: Hand(place: simd_float3(4, -1, 38), elbow: 0.3, roll: 0.45, grip: 0.5), right: Hand(place: simd_float3(-12, -15, 17), elbow: 0.45, roll: -0.5),
        front: (7, 29, -0.2), back: (-13, -26, -1.1), heel: 0.03, bounce: 0.9, sway: 1.1, tempo: 0.72, breath: 0.9
    )
    /// Hunched, arms hanging, never quite still.
    private static let undead = make(
        hips: -13, pelvis: simd_float3(-0.5, 0.06, 0.05), chest: simd_float3(-0.4, 0.38, 0.06), head: simd_float3(-0.12, 0.05, 0.16),
        left: Hand(place: simd_float3(8, -14, 34), elbow: 0.75, roll: 0.9, grip: 0.35), right: Hand(place: simd_float3(-13, -18, 26), elbow: 0.8, roll: 0.9, grip: 0.35),
        front: (11, 21, -0.1), back: (-13, -20, -0.8), heel: 0.05, bounce: 0.7, sway: 3.4, tempo: 0.42, breath: 1.3
    )

    /// The stance at a moment, with the body breathing and shifting its weight.
    func plan(at time: Float) -> BodyPlan {
        var plan = plan
        let turn = time * tempo * 2 * .pi, in_ = sin(time * 1.9) * breath
        plan.hips += simd_float3(sin(turn * 0.5) * sway, -abs(sin(turn)) * bounce + bounce * 0.5, cos(turn * 0.5 + 0.6) * sway * 0.55)
        plan.chest += simd_float3(sin(turn * 0.5 + 0.4) * sway * 0.012, 0.012 * in_, -sin(turn * 0.5) * sway * 0.006)
        plan.head += simd_float3(-sin(turn * 0.5 + 0.2) * sway * 0.006, -0.008 * in_, 0)
        let lag = sin(turn - 0.7) * bounce * 0.45
        plan.left.place += simd_float3(sin(turn * 0.5 - 0.5) * sway * 0.35, lag + in_ * 0.5, cos(time * 1.3) * 0.8)
        plan.right.place += simd_float3(sin(turn * 0.5 - 0.8) * sway * 0.3, lag + in_ * 0.4, cos(time * 1.1 + 1) * 0.6)
        return plan
    }

    /// Ducked behind the arms. `share` runs from standing to all the way down.
    static func crouched(_ plan: BodyPlan, _ share: Float) -> BodyPlan {
        guard share > 0 else { return plan }
        var low = plan
        low.hips += simd_float3(0, -37 - plan.hips.y * 0.4, -4)
        low.pelvis.y += 0.12
        low.chest = simd_float3(plan.chest.x * 0.8, 0.5, plan.chest.z)
        low.head.y = 0.02
        low.leftFoot.place += simd_float3(3, 0, 2)
        low.rightFoot.place += simd_float3(-4, 0, 4)
        low.rightFoot.heel = 0.75
        low.left.place = simd_float3(5, 3, 31)
        low.right.place = simd_float3(-8, 2, 24)
        low.left.elbow = 0.3
        low.right.elbow = 0.35
        return plan.mixed(with: low, share)
    }

    /// Arms up in front of the head, or down in front of the legs when ducked.
    /// `cover` is how a recording does it.
    static func guarding(_ plan: BodyPlan, _ share: Float, crouch: Float, cover: BodyPlan? = nil) -> BodyPlan {
        guard share > 0 else { return plan }
        var held = plan
        held.hips += simd_float3(0, -3, -5)
        held.chest.y = plan.chest.y * 0.6 - 0.02 * (1 - crouch) + 0.14 * crouch
        held.head.y += 0.16
        let high: [(simd_float3, Float, Float)] = [(simd_float3(6.5, 13, 25), 0.16, 0.1), (simd_float3(-7.5, 11, 20), 0.18, 0.1)]
        let low: [(simd_float3, Float, Float)] = [(simd_float3(8, -17, 33), 0.55, 0.9), (simd_float3(-9, 4, 24), 0.3, 0.2)]
        for side in Side.allCases {
            let up = high[side.rawValue], down = low[side.rawValue]
            held[hand: side].place = simd_mix(up.0, down.0, simd_float3(repeating: crouch))
            held[hand: side].elbow = up.1 + (down.1 - up.1) * crouch
            held[hand: side].roll = up.2 + (down.2 - up.2) * crouch
            held[hand: side].grip = 1
        }
        if let cover, crouch < 1 {
            var upright = held
            (upright.left, upright.right, upright.chest, upright.head) = (cover.left, cover.right, cover.chest, cover.head)
            upright.pelvis = plan.pelvis.mixed(with: cover.pelvis, 0.5)
            held = upright.mixed(with: held, crouch)
        }
        return plan.mixed(with: held, share)
    }
}

private nonisolated extension simd_float3 {
    func mixed(with other: simd_float3, _ share: Float) -> simd_float3 { simd_mix(self, other, simd_float3(repeating: share)) }
}

nonisolated extension BodyPlan {
    init(left: Hand, right: Hand, leftFoot: Foot, rightFoot: Foot) {
        (self.left, self.right, self.leftFoot, self.rightFoot) = (left, right, leftFoot, rightFoot)
    }

    func mixed(with other: BodyPlan, _ share: Float) -> BodyPlan {
        let t = simd_float3(repeating: share)
        func number(_ a: Float, _ b: Float) -> Float { a + (b - a) * share }
        // Takes the short way round.
        func angle(_ a: Float, _ b: Float) -> Float { abs(b - a) < .pi ? a + (b - a) * share : a + Ease.wrap(b - a) * share }
        func turn(_ a: simd_float3, _ b: simd_float3) -> simd_float3 { simd_float3(angle(a.x, b.x), number(a.y, b.y), number(a.z, b.z)) }
        func foot(_ a: Foot, _ b: Foot) -> Foot { Foot(place: simd_mix(a.place, b.place, t), yaw: angle(a.yaw, b.yaw), heel: number(a.heel, b.heel), knee: angle(a.knee, b.knee)) }
        var plan = BodyPlan(left: left.mixed(with: other.left, share, .left), right: right.mixed(with: other.right, share, .right), leftFoot: foot(leftFoot, other.leftFoot), rightFoot: foot(rightFoot, other.rightFoot))
        plan.hips = simd_mix(hips, other.hips, t)
        plan.pelvis = turn(pelvis, other.pelvis)
        plan.chest = turn(chest, other.chest)
        plan.head = turn(head, other.head)
        return plan
    }
}
