import simd

/// A movement written by hand: how far everything is from the stance, at a few moments. It begins and ends in the stance,
/// so everyone does it in their own way.
///
/// Force comes from the floor. In every blow the hips turn first, then the chest, and the fist arrives last.
nonisolated struct Gesture: Sendable {
    /// Seconds.
    let length: Float
    /// When it lands, or does whatever it is for.
    let moment: Float
    var hips = Track.none, pelvis = Track.none, chest = Track.none, head = Track.none
    /// Where each hand goes. The third number says how much of the way there it is, and the rest is the stance.
    var left = Track.none, right = Track.none, leftShare = Track.none, rightShare = Track.none
    /// The elbow and the roll of the hand, while it is away from the stance.
    var leftTurn = Track.none, rightTurn = Track.none
    /// Forward and to the left, and turned.
    var leftFoot = Track.none, rightFoot = Track.none
    /// How far the heel comes up (x) and the whole foot (y), and how the foot is turned (z).
    var leftHeel = Track.none, rightHeel = Track.none
    /// How far the whole body travels, forward in z.
    var travel = Track.none
    /// How whatever is in the right hand is held: a right angle stands it up from the fist, 0 points it along the forearm.
    var tilt = Track.none
    /// The foot that leaves the floor by itself, and when.
    var lifted: (side: Side, from: Float, to: Float)?

    func applied(to plan: BodyPlan, at time: Float) -> BodyPlan {
        var plan = plan
        plan.hips += hips.at(time)
        plan.pelvis += pelvis.at(time)
        plan.chest += chest.at(time)
        plan.head += head.at(time)
        func move(_ side: Side, _ place: Track, _ share: Track, _ turn: Track) {
            let much = share.number(time), t = turn.at(time)
            plan[hand: side] = plan[hand: side].mixed(with: BodyPlan.Hand(place: place.at(time), elbow: t.x, roll: t.y, grip: t.z), much, side)
        }
        move(.left, left, leftShare, leftTurn)
        move(.right, right, rightShare, rightTurn)
        func step(_ foot: inout BodyPlan.Foot, _ place: Track, _ heel: Track) {
            let h = heel.at(time)
            foot.place += place.at(time) + simd_float3(0, h.y, 0)
            foot.heel = max(foot.heel + h.x, 0)
            foot.yaw += h.z
        }
        step(&plan.leftFoot, leftFoot, leftHeel)
        step(&plan.rightFoot, rightFoot, rightHeel)
        return plan
    }
}

private nonisolated func v(_ x: Float, _ y: Float, _ z: Float) -> simd_float3 { simd_float3(x, y, z) }

nonisolated extension Gesture {
    /// Straight from the front hand: quick, with a small step.
    static let jab: Gesture = {
        var g = Gesture(length: 0.42, moment: 0.15)
        g.hips = Track([(0, v(0, 0, 0)), (0.05, v(0, -1.5, 1)), (0.15, v(0, -1, 8)), (0.2, v(0, -1, 8)), (0.42, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.12, v(-0.16, 0.02, 0)), (0.2, v(-0.16, 0.02, 0)), (0.4, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.05, v(0.04, 0, 0)), (0.15, v(-0.42, 0.04, 0.05)), (0.19, v(-0.42, 0.04, 0.05)), (0.4, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.15, v(-0.06, 0.1, 0)), (0.4, v(0, 0, 0))])
        g.left = Track([(0, v(4, 4, 32)), (0.06, v(4, 4, 40)), (0.15, v(0, 5, 69)), (0.18, v(0, 5, 69)), (0.3, v(4, 6, 40)), (0.42, v(4, 4, 32))])
        g.leftShare = Track([(0, 0), (0.05, 1), (0.28, 1), (0.42, 0)])
        g.leftTurn = Track([(0, v(0.3, 0.6, 1)), (0.15, v(0.55, 1.5, 1)), (0.3, v(0.25, 0.6, 1))])
        g.right = Track([(0, v(-8, 5, 17))])
        g.rightShare = Track([(0, 0), (0.1, 0.9), (0.26, 0.9), (0.42, 0)])
        g.rightTurn = Track([(0, v(0.2, 0.2, 1))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.13, v(0, 0, 9)), (0.24, v(0, 0, 9)), (0.42, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.14, v(0.25, 0, 0)), (0.4, v(0, 0, 0))])
        return g
    }()

    /// Straight from the back hand, with the whole body behind it.
    static let cross: Gesture = {
        var g = Gesture(length: 0.52, moment: 0.2)
        g.hips = Track([(0, v(0, 0, 0)), (0.06, v(-1, -2, -2)), (0.19, v(2, -3, 12)), (0.25, v(2, -3, 12)), (0.52, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.06, v(-0.08, 0, 0)), (0.17, v(0.72, 0.06, 0)), (0.25, v(0.74, 0.06, 0)), (0.5, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.08, v(-0.14, 0, 0)), (0.2, v(1.12, 0.1, -0.06)), (0.25, v(1.14, 0.1, -0.06)), (0.5, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.2, v(0.14, 0.1, -0.1)), (0.26, v(0.14, 0.1, -0.1)), (0.5, v(0, 0, 0))])
        g.right = Track([(0, v(-8, 3, 20)), (0.09, v(-9, 3, 21)), (0.2, v(0, 4, 71)), (0.235, v(0, 4, 71)), (0.36, v(-6, 5, 36)), (0.5, v(-8, 3, 20))])
        g.rightShare = Track([(0, 0), (0.07, 1), (0.36, 1), (0.52, 0)])
        g.rightTurn = Track([(0, v(0.3, 0.3, 1)), (0.1, v(0.4, 0.5, 1)), (0.2, v(0.65, 1.55, 1)), (0.38, v(0.3, 0.5, 1))])
        g.left = Track([(0, v(6, 5, 20))])
        g.leftShare = Track([(0, 0), (0.14, 0.95), (0.3, 0.95), (0.5, 0)])
        g.leftTurn = Track([(0, v(0.2, 0.2, 1))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.17, v(0.62, 0, 0.72)), (0.26, v(0.62, 0, 0.72)), (0.5, v(0, 0, 0))])
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.18, v(3, 0, 4)), (0.3, v(3, 0, 4)), (0.52, v(0, 0, 0))])
        return g
    }()

    /// Round from the side with the front hand, the elbow level with the fist.
    static let hook: Gesture = {
        var g = Gesture(length: 0.58, moment: 0.25)
        g.hips = Track([(0, v(0, 0, 0)), (0.1, v(4, -5, 2)), (0.24, v(-2, -3, 7)), (0.32, v(-2, -3, 7)), (0.58, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.1, v(0.3, 0, 0)), (0.23, v(-0.42, 0, 0)), (0.32, v(-0.48, 0, 0)), (0.56, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.12, v(0.42, 0.06, 0.04)), (0.25, v(-0.6, 0.04, -0.04)), (0.33, v(-0.78, 0.04, -0.04)), (0.56, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.12, v(0.1, 0.06, 0)), (0.27, v(-0.12, 0.06, 0)), (0.56, v(0, 0, 0))])
        g.left = Track([(0, v(6, 3, 30)), (0.12, v(27, 0, 24)), (0.19, v(27, 5, 38)), (0.25, v(2, 7, 51)), (0.32, v(-15, 6, 40)), (0.44, v(2, 5, 30)), (0.56, v(5, 3, 31))])
        g.leftShare = Track([(0, 0), (0.08, 1), (0.42, 1), (0.58, 0)])
        g.leftTurn = Track([(0, v(0.4, 0.5, 1)), (0.14, v(1.25, 0.9, 1)), (0.25, v(1.5, 1.3, 1)), (0.34, v(1.4, 1.2, 1)), (0.5, v(0.4, 0.5, 1))])
        g.right = Track([(0, v(-8, 6, 17))])
        g.rightShare = Track([(0, 0), (0.1, 0.95), (0.4, 0.95), (0.58, 0)])
        g.rightTurn = Track([(0, v(0.2, 0.2, 1))])
        g.leftHeel = Track([(0, v(0, 0, 0)), (0.13, v(0.1, 0, 0.1)), (0.25, v(0.5, 0, -0.8)), (0.34, v(0.5, 0, -0.85)), (0.56, v(0, 0, 0))])
        return g
    }()

    /// Up from below with the back hand, driven by the legs.
    static let uppercut: Gesture = {
        var g = Gesture(length: 0.66, moment: 0.27)
        g.hips = Track([(0, v(0, 0, 0)), (0.13, v(-3, -15, 2)), (0.27, v(2, 7, 13)), (0.35, v(2, 6, 13)), (0.64, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.12, v(-0.18, 0.06, 0.05)), (0.25, v(0.7, -0.05, 0)), (0.36, v(0.75, -0.05, 0)), (0.64, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.14, v(-0.28, 0.22, 0.12)), (0.27, v(0.98, -0.16, -0.14)), (0.36, v(1.05, -0.2, -0.14)), (0.64, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.14, v(0, 0.1, 0)), (0.28, v(0.12, -0.14, -0.06)), (0.6, v(0, 0, 0))])
        g.right = Track([(0, v(-9, 0, 20)), (0.13, v(-15, -31, 12)), (0.2, v(-9, -24, 29)), (0.27, v(0, 3, 38)), (0.34, v(3, 22, 31)), (0.48, v(-5, 9, 25)), (0.64, v(-8, 2, 21))])
        g.rightShare = Track([(0, 0), (0.07, 1), (0.48, 1), (0.66, 0)])
        g.rightTurn = Track([(0, v(0.4, 0.3, 1)), (0.13, v(0.45, -0.6, 1)), (0.27, v(0.25, -1.5, 1)), (0.36, v(0.4, -1.5, 1)), (0.55, v(0.35, 0.3, 1))])
        g.left = Track([(0, v(7, 6, 19))])
        g.leftShare = Track([(0, 0), (0.12, 0.95), (0.42, 0.95), (0.62, 0)])
        g.leftTurn = Track([(0, v(0.2, 0.2, 1))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.12, v(0.2, 0, 0.1)), (0.26, v(0.75, 0, 0.75)), (0.36, v(0.75, 0, 0.75)), (0.62, v(0, 0, 0))])
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.25, v(3, 0, 8)), (0.4, v(3, 0, 8)), (0.64, v(0, 0, 0))])
        return g
    }()

    /// Low and straight, into the stomach.
    static let bodyBlow: Gesture = {
        var g = Gesture(length: 0.6, moment: 0.24)
        g.hips = Track([(0, v(0, 0, 0)), (0.1, v(-1, -12, 0)), (0.24, v(3, -24, 17)), (0.31, v(3, -24, 17)), (0.58, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.08, v(-0.1, 0.05, 0)), (0.22, v(0.66, 0.16, 0)), (0.32, v(0.68, 0.16, 0)), (0.58, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.1, v(-0.15, 0.16, 0)), (0.24, v(1.06, 0.36, 0)), (0.31, v(1.08, 0.36, 0)), (0.58, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.24, v(0.1, 0.02, -0.08)), (0.58, v(0, 0, 0))])
        g.right = Track([(0, v(-9, 0, 20)), (0.12, v(-11, -6, 20)), (0.24, v(0, -9, 69)), (0.285, v(0, -9, 69)), (0.42, v(-6, 0, 34)), (0.58, v(-8, 2, 21))])
        g.rightShare = Track([(0, 0), (0.08, 1), (0.44, 1), (0.6, 0)])
        g.rightTurn = Track([(0, v(0.3, 0.3, 1)), (0.24, v(0.7, 1.5, 1)), (0.44, v(0.35, 0.4, 1))])
        g.left = Track([(0, v(7, 8, 20))])
        g.leftShare = Track([(0, 0), (0.14, 0.95), (0.36, 0.95), (0.56, 0)])
        g.leftTurn = Track([(0, v(0.2, 0.2, 1))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.2, v(0.8, 0, 0.7)), (0.32, v(0.8, 0, 0.7)), (0.56, v(0, 0, 0))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.18, v(1, 0, 10)), (0.36, v(1, 0, 10)), (0.6, v(0, 0, 0))])
        return g
    }()

    /// The back elbow, close in, across the jaw.
    static let elbow: Gesture = {
        var g = Gesture(length: 0.56, moment: 0.21)
        g.hips = Track([(0, v(0, 0, 0)), (0.07, v(-1, -4, 0)), (0.21, v(1, -2, 19)), (0.29, v(1, -2, 20)), (0.56, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.19, v(1.0, 0.05, 0)), (0.29, v(1.15, 0.05, 0)), (0.54, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.07, v(-0.2, 0, 0)), (0.21, v(1.72, 0.12, -0.05)), (0.29, v(2.0, 0.12, -0.05)), (0.54, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.21, v(0.12, 0.08, 0)), (0.54, v(0, 0, 0))])
        g.right = Track([(0, v(-8, 2, 20)), (0.1, v(-12, 4, 14)), (0.21, v(15, 5, 19)), (0.3, v(24, 3, 9)), (0.44, v(-2, 3, 20)), (0.56, v(-8, 2, 20))])
        g.rightShare = Track([(0, 0), (0.07, 1), (0.42, 1), (0.56, 0)])
        g.rightTurn = Track([(0, v(0.4, 0.4, 1)), (0.1, v(1.3, 1.2, 1)), (0.21, v(1.62, 1.5, 1)), (0.3, v(1.6, 1.5, 1)), (0.46, v(0.4, 0.4, 1))])
        g.left = Track([(0, v(8, 4, 19))])
        g.leftShare = Track([(0, 0), (0.12, 0.95), (0.34, 0.95), (0.54, 0)])
        g.leftTurn = Track([(0, v(0.2, 0.2, 0.4))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.19, v(0.7, 0, 0.8)), (0.3, v(0.7, 0, 0.8)), (0.54, v(0, 0, 0))])
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.2, v(3, 0, 10)), (0.34, v(3, 0, 10)), (0.56, v(0, 0, 0))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.16, v(0, 0, 13)), (0.34, v(0, 0, 13)), (0.56, v(0, 0, 0))])
        return g
    }()

    /// The back shin, low across the front leg.
    static let lowKick: Gesture = {
        var g = Gesture(length: 0.66, moment: 0.25)
        g.hips = Track([(0, v(0, 0, 0)), (0.1, v(3, -3, 4)), (0.25, v(5, -4, 14)), (0.32, v(5, -4, 14)), (0.64, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.1, v(0.3, 0, -0.05)), (0.25, v(1.3, -0.06, -0.16)), (0.32, v(1.45, -0.06, -0.16)), (0.62, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.1, v(0.1, 0, 0)), (0.25, v(0.55, -0.1, 0.14)), (0.32, v(0.6, -0.1, 0.14)), (0.62, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.25, v(0.1, 0.1, 0.06)), (0.6, v(0, 0, 0))])
        // The arm on that side swings back to balance the leg.
        g.right = Track([(0, v(-10, 0, 18)), (0.25, v(-30, -20, 2)), (0.34, v(-30, -18, 2)), (0.6, v(-9, 1, 20))])
        g.rightShare = Track([(0, 0), (0.1, 0.9), (0.4, 0.9), (0.62, 0)])
        g.rightTurn = Track([(0, v(0.5, 0.5, 0.7))])
        g.left = Track([(0, v(6, 8, 22))])
        g.leftShare = Track([(0, 0), (0.14, 0.95), (0.4, 0.95), (0.6, 0)])
        g.leftTurn = Track([(0, v(0.25, 0.3, 1))])
        // Measured from the stance: out to the side, then round and through.
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.1, v(-10, 14, 26)), (0.18, v(-12, 24, 74)), (0.25, v(8, 25, 109)), (0.32, v(30, 22, 103)), (0.45, v(6, 14, 46)), (0.58, v(0, 0, 2)), (0.66, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.12, v(0.7, 0, 0.3)), (0.25, v(0.62, 0, 1.6)), (0.34, v(0.62, 0, 1.8)), (0.56, v(0.1, 0, 0.1)), (0.64, v(0, 0, 0))])
        g.leftHeel = Track([(0, v(0, 0, 0)), (0.2, v(0.25, 0, 0.75)), (0.34, v(0.25, 0, 0.85)), (0.6, v(0, 0, 0))])
        g.lifted = (.right, 0.03, 0.58)
        return g
    }()

    /// The back knee, driven up and forward.
    static let knee: Gesture = {
        var g = Gesture(length: 0.62, moment: 0.24)
        g.hips = Track([(0, v(0, 0, 0)), (0.09, v(2, -4, 3)), (0.24, v(5, 7, 24)), (0.31, v(5, 7, 24)), (0.6, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.24, v(0.75, -0.3, 0)), (0.31, v(0.75, -0.3, 0)), (0.6, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.1, v(0, 0.1, 0)), (0.24, v(0.5, -0.22, 0)), (0.31, v(0.5, -0.22, 0)), (0.6, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.24, v(0.05, 0.16, 0)), (0.6, v(0, 0, 0))])
        // The hands pull down whoever is there.
        g.right = Track([(0, v(-8, 6, 30)), (0.12, v(-8, 8, 44)), (0.24, v(-9, -14, 26)), (0.34, v(-9, -12, 24)), (0.6, v(-8, 2, 21))])
        g.left = Track([(0, v(8, 6, 34)), (0.12, v(8, 8, 46)), (0.24, v(9, -14, 28)), (0.34, v(9, -12, 26)), (0.6, v(5, 3, 31))])
        g.rightShare = Track([(0, 0), (0.1, 1), (0.36, 1), (0.6, 0)])
        g.leftShare = g.rightShare
        g.rightTurn = Track([(0, v(0.5, 0.8, 0.6)), (0.24, v(0.6, 0.9, 1))])
        g.leftTurn = g.rightTurn
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.1, v(2, 20, 22)), (0.18, v(6, 36, 42)), (0.24, v(8, 40, 52)), (0.31, v(8, 40, 52)), (0.44, v(3, 20, 26)), (0.56, v(0, 0, 2)), (0.62, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.12, v(0.8, 0, 0.6)), (0.24, v(0.9, 0, 1.0)), (0.34, v(0.85, 0, 0.9)), (0.56, v(0, 0, 0))])
        g.leftHeel = Track([(0, v(0, 0, 0)), (0.22, v(0.35, 0, 0.1)), (0.32, v(0.35, 0, 0.1)), (0.55, v(0, 0, 0))])
        g.lifted = (.right, 0.03, 0.56)
        return g
    }()

    /// Round the long way: a turn on the front foot and the back of the fist.
    static let backfist: Gesture = {
        var g = Gesture(length: 0.84, moment: 0.38)
        let whole = 2 * Float.pi
        g.hips = Track([(0, v(0, 0, 0)), (0.14, v(0, -5, 6)), (0.38, v(0, -2, 22)), (0.5, v(0, -2, 22)), (0.82, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.1, v(-0.5, 0, 0)), (0.38, v(-whole + 1.05, 0.02, 0)), (0.48, v(-whole + 0.35, 0.02, 0)), (0.72, v(-whole, 0, 0)), (0.84, v(-whole, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.1, v(-0.35, 0.04, 0)), (0.38, v(-whole + 0.75, 0.04, 0)), (0.48, v(-whole - 0.1, 0.04, 0)), (0.72, v(-whole, 0, 0)), (0.84, v(-whole, 0, 0))])
        // The eyes find their mark before the fist does.
        g.head = Track([(0, v(0, 0, 0)), (0.08, v(0, 0.05, 0)), (0.16, v(-1.5, 0.05, 0)), (0.28, v(-whole + 0.5, 0.05, 0)), (0.38, v(-whole, 0.06, 0)), (0.84, v(-whole, 0, 0))])
        g.right = Track([(0, v(-8, 2, 20)), (0.14, v(-4, 0, 16)), (0.26, v(-30, 3, -8)), (0.38, v(-9, 5, 62)), (0.47, v(20, 3, 52)), (0.64, v(0, 2, 28)), (0.82, v(-8, 2, 21))])
        g.rightShare = Track([(0, 0), (0.08, 1), (0.6, 1), (0.84, 0)])
        g.rightTurn = Track([(0, v(0.5, 0.4, 1)), (0.26, v(1.1, 0.4, 1)), (0.38, v(1.2, 0.3, 1)), (0.5, v(1.1, 0.5, 1)), (0.7, v(0.4, 0.4, 1))])
        g.left = Track([(0, v(6, 5, 20)), (0.2, v(2, 2, 16)), (0.5, v(8, 4, 18))])
        g.leftShare = Track([(0, 0), (0.08, 0.95), (0.6, 0.95), (0.82, 0)])
        g.leftTurn = Track([(0, v(0.3, 0.3, 1))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.14, v(0, 0, 12)), (0.5, v(0, 0, 12)), (0.84, v(0, 0, 0))])
        g.leftHeel = Track([(0, v(0, 0, 0)), (0.14, v(0.35, 0, -0.8)), (0.38, v(0.4, 0, -whole + 0.6)), (0.6, v(0.1, 0, -whole)), (0.84, v(0, 0, -whole))])
        g.rightFoot = Track([(0, v(0, 0, 0)), (0.12, v(10, 9, 24)), (0.24, v(26, 12, 40)), (0.36, v(4, 2, 18)), (0.44, v(0, 0, 10)), (0.84, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.12, v(0.5, 0, -1.2)), (0.36, v(0.3, 0, -whole + 0.9)), (0.5, v(0.1, 0, -whole)), (0.84, v(0, 0, -whole))])
        g.lifted = (.right, 0.02, 0.42)
        return g
    }()

    /// A long arm swung round like a club.
    static let swipe: Gesture = {
        var g = Gesture(length: 0.74, moment: 0.31)
        g.hips = Track([(0, v(0, 0, 0)), (0.15, v(-4, -4, -3)), (0.31, v(4, -5, 16)), (0.42, v(5, -5, 17)), (0.72, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.15, v(-0.3, 0, 0)), (0.31, v(0.55, 0.06, 0)), (0.42, v(0.75, 0.06, 0)), (0.72, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.16, v(-0.55, -0.1, 0.08)), (0.31, v(0.75, 0.1, -0.1)), (0.42, v(1.15, 0.16, -0.1)), (0.72, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.16, v(-0.1, -0.05, 0.1)), (0.31, v(0.12, 0.1, -0.1)), (0.7, v(0, 0, 0))])
        g.right = Track([(0, v(-14, -10, 20)), (0.16, v(-42, 13, -10)), (0.24, v(-36, 11, 34)), (0.31, v(-4, 6, 61)), (0.41, v(30, -8, 40)), (0.56, v(8, -12, 30)), (0.74, v(-12, -14, 24))])
        g.rightShare = Track([(0, 0), (0.09, 1), (0.56, 1), (0.74, 0)])
        g.rightTurn = Track([(0, v(0.9, 0.8, 0.3)), (0.16, v(1.35, 0.9, 0.3)), (0.31, v(1.1, 0.6, 0.5)), (0.5, v(0.8, 0.8, 0.3))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.24, v(0, 0, 14)), (0.46, v(0, 0, 14)), (0.74, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.28, v(0.6, 0, 0.55)), (0.44, v(0.6, 0, 0.6)), (0.7, v(0, 0, 0))])
        return g
    }()

    /// The same with the other arm.
    static let swipeBack: Gesture = {
        var g = Gesture(length: 0.74, moment: 0.29)
        g.hips = Track([(0, v(0, 0, 0)), (0.12, v(4, -4, 0)), (0.29, v(-4, -5, 15)), (0.4, v(-5, -5, 15)), (0.72, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.13, v(0.5, 0, 0)), (0.29, v(-0.25, 0.05, 0)), (0.4, v(-0.4, 0.05, 0)), (0.72, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.13, v(0.8, -0.05, -0.08)), (0.29, v(-0.45, 0.1, 0.1)), (0.4, v(-0.8, 0.16, 0.1)), (0.72, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.29, v(-0.1, 0.1, 0.12)), (0.7, v(0, 0, 0))])
        g.left = Track([(0, v(10, -10, 30)), (0.14, v(42, 11, 2)), (0.22, v(36, 10, 40)), (0.29, v(5, 6, 62)), (0.39, v(-28, -6, 42)), (0.54, v(-4, -12, 34)), (0.74, v(8, -14, 32))])
        g.leftShare = Track([(0, 0), (0.08, 1), (0.54, 1), (0.74, 0)])
        g.leftTurn = Track([(0, v(0.9, 0.8, 0.3)), (0.14, v(1.35, 0.9, 0.3)), (0.29, v(1.1, 0.6, 0.5)), (0.5, v(0.8, 0.8, 0.3))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.22, v(0, 0, 10)), (0.44, v(0, 0, 10)), (0.74, v(0, 0, 0))])
        g.leftHeel = Track([(0, v(0, 0, 0)), (0.28, v(0.35, 0, -0.5)), (0.42, v(0.35, 0, -0.5)), (0.7, v(0, 0, 0))])
        return g
    }()

    /// Both fists together, down from above.
    static let slam: Gesture = {
        var g = Gesture(length: 0.98, moment: 0.46)
        g.hips = Track([(0, v(0, 0, 0)), (0.24, v(0, 8, -5)), (0.46, v(1, -13, 25)), (0.6, v(1, -14, 26)), (0.95, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.24, v(0.3, -0.12, 0)), (0.46, v(0.45, 0.22, 0)), (0.6, v(0.45, 0.22, 0)), (0.95, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.26, v(0.4, -0.42, 0)), (0.46, v(0.4, 0.42, 0)), (0.6, v(0.4, 0.55, 0)), (0.95, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.26, v(0, -0.2, 0)), (0.46, v(0, 0.2, 0)), (0.9, v(0, 0, 0))])
        let hands: [(Float, simd_float3)] = [(0, v(0, 4, 28)), (0.14, v(0, 28, 26)), (0.28, v(0, 47, -3)), (0.38, v(0, 42, 34)), (0.46, v(0, 4, 54)), (0.58, v(0, -26, 44)), (0.76, v(0, -12, 32)), (0.98, v(0, 0, 28))]
        g.right = Track(hands.map { ($0.0, $0.1 + v(-4.5, 0, 0)) })
        g.left = Track(hands.map { ($0.0, $0.1 + v(4.5, 0, 0)) })
        g.rightShare = Track([(0, 0), (0.1, 1), (0.72, 1), (0.98, 0)])
        g.leftShare = g.rightShare
        g.rightTurn = Track([(0, v(0.6, 0.2, 1)), (0.28, v(0.7, 0.1, 1)), (0.46, v(0.5, 0.1, 1))])
        g.leftTurn = g.rightTurn
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.38, v(1, 0, 21)), (0.66, v(1, 0, 21)), (0.98, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.24, v(0.4, 0, 0)), (0.46, v(0.85, 0, 0.4)), (0.64, v(0.85, 0, 0.4)), (0.94, v(0, 0, 0))])
        return g
    }()

    /// The open front hand, heel first, with a long step.
    static let palm: Gesture = {
        var g = Gesture(length: 0.58, moment: 0.23)
        g.hips = Track([(0, v(0, 0, 0)), (0.08, v(0, -4, 0)), (0.23, v(0, -6, 17)), (0.31, v(0, -6, 17)), (0.56, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.2, v(-0.24, 0.04, 0)), (0.31, v(-0.24, 0.04, 0)), (0.54, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.08, v(0.2, 0, 0)), (0.23, v(-0.45, 0.08, 0)), (0.31, v(-0.45, 0.08, 0)), (0.54, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.23, v(0, 0.08, 0)), (0.5, v(0, 0, 0))])
        g.left = Track([(0, v(5, -2, 34)), (0.09, v(8, -12, 24)), (0.23, v(0, -1, 66)), (0.3, v(0, -1, 66)), (0.44, v(4, 0, 40)), (0.58, v(5, -1, 36))])
        g.leftShare = Track([(0, 0), (0.07, 1), (0.42, 1), (0.58, 0)])
        g.leftTurn = Track([(0, v(0.3, 0.2, 0.1)), (0.23, v(0.3, -0.2, 0)), (0.44, v(0.3, 0.3, 0.2))])
        g.right = Track([(0, v(-10, -10, 16))])
        g.rightShare = Track([(0, 0), (0.12, 0.9), (0.36, 0.9), (0.56, 0)])
        g.rightTurn = Track([(0, v(0.5, -0.4, 1))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.18, v(0, 0, 18)), (0.36, v(0, 0, 18)), (0.58, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.21, v(0.55, 0, 0.2)), (0.34, v(0.55, 0, 0.2)), (0.55, v(0, 0, 0))])
        return g
    }()

    // MARK: With something in the hand

    /// Down to the Dock, and up again with a tile. It is heavy, so the legs do the work.
    static let lift: Gesture = {
        var g = Gesture(length: 0.5, moment: 0.24)
        g.hips = Track([(0, v(0, 0, 0)), (0.22, v(0, -42, 5)), (0.27, v(0, -42, 5)), (0.42, v(0, -4, 1)), (0.5, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.22, v(0.35, 0.72, 0)), (0.27, v(0.35, 0.72, 0)), (0.42, v(0.05, 0.02, 0)), (0.5, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.2, v(0, 0.2, 0)), (0.42, v(0, 0, 0))])
        g.right = Track([(0, v(-12, -8, 26)), (0.22, v(-12, -60, 34)), (0.27, v(-12, -60, 34)), (0.42, v(-13, -6, 27)), (0.5, v(-13, -12, 27))])
        g.rightShare = Track([(0, 0), (0.1, 1), (0.44, 1), (0.5, 0)])
        g.rightTurn = Track([(0, v(0.3, 0, 0.4)), (0.22, v(0.3, 0, 0.3)), (0.27, v(0.3, 0, 1))])
        g.left = Track([(0, v(10, -12, 24))])
        g.leftShare = Track([(0, 0), (0.18, 0.8), (0.34, 0.6), (0.5, 0)])
        g.leftTurn = Track([(0, v(0.5, 0.5, 0.5))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.2, v(0.6, 0, 0)), (0.44, v(0, 0, 0))])
        g.tilt = Track([(0, 1.9), (0.24, 2.1), (0.4, 1.5), (0.5, 1.5)])
        return g
    }()

    /// Up and out with one hand, round a tile in the air, and in with it. The weight of it pulls the arm down.
    static let snatch: Gesture = {
        var g = Gesture(length: 0.42, moment: 0.14)
        g.hips = Track([(0, v(0, 0, 0)), (0.12, v(0, 3, 3)), (0.26, v(0, -5, 0)), (0.42, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.12, v(0.38, -0.1, 0)), (0.26, v(0.08, 0.08, 0)), (0.42, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.1, v(0.05, -0.2, 0)), (0.3, v(0, 0, 0))])
        g.right = Track([(0, v(-10, 0, 26)), (0.13, v(-9, 20, 50)), (0.17, v(-9, 20, 50)), (0.3, v(-13, -14, 30)), (0.42, v(-13, -10, 27))])
        g.rightShare = Track([(0, 0), (0.1, 1), (0.34, 1), (0.42, 0)])
        g.rightTurn = Track([(0, v(0.4, 0.2, 0.3)), (0.11, v(0.3, 0.2, 0)), (0.15, v(0.3, 0.1, 1))])
        g.tilt = Track([(0, 1.5), (0.14, 1.5), (0.26, 1.2), (0.42, 1.5)])
        return g
    }()

    /// Over the shoulder and down, with the weight of the thing doing most of it.
    static let chop: Gesture = {
        var g = Gesture(length: 0.84, moment: 0.36)
        g.hips = Track([(0, v(0, 0, 0)), (0.18, v(-3, 1, -5)), (0.36, v(2, -12, 20)), (0.47, v(2, -14, 21)), (0.82, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.18, v(-0.2, -0.05, 0)), (0.36, v(0.6, 0.14, 0)), (0.48, v(0.65, 0.14, 0)), (0.82, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.2, v(-0.3, -0.34, 0.08)), (0.36, v(0.85, 0.26, -0.06)), (0.48, v(0.95, 0.42, -0.06)), (0.82, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.2, v(-0.05, -0.1, 0)), (0.36, v(0.1, 0.14, 0)), (0.8, v(0, 0, 0))])
        g.right = Track([(0, v(-13, -12, 27)), (0.19, v(-20, 31, -7)), (0.28, v(-16, 30, 26)), (0.36, v(-2, 9, 52)), (0.47, v(6, -20, 45)), (0.64, v(-6, -16, 32)), (0.84, v(-13, -12, 27))])
        g.rightShare = Track([(0, 0), (0.07, 1), (0.66, 1), (0.84, 0)])
        g.rightTurn = Track([(0, v(0.4, 0, 1)), (0.19, v(0.9, 0.1, 1)), (0.36, v(0.45, 0.1, 1)), (0.6, v(0.4, 0, 1))])
        g.left = Track([(0, v(7, 2, 24))])
        g.leftShare = Track([(0, 0), (0.16, 0.8), (0.6, 0.8), (0.82, 0)])
        g.leftTurn = Track([(0, v(0.3, 0.3, 0.8))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.3, v(0, 0, 17)), (0.56, v(0, 0, 17)), (0.84, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.34, v(0.7, 0, 0.45)), (0.52, v(0.7, 0, 0.45)), (0.8, v(0, 0, 0))])
        g.tilt = Track([(0, 1.5), (0.19, 2.35), (0.28, 2.0), (0.36, 0.95), (0.46, 0.4), (0.66, 1.1), (0.84, 1.5)])
        return g
    }()

    /// Round from the side, for anything long.
    static let wide: Gesture = {
        var g = Gesture(length: 0.9, moment: 0.38)
        g.hips = Track([(0, v(0, 0, 0)), (0.18, v(-5, -5, -4)), (0.38, v(3, -7, 15)), (0.52, v(5, -7, 15)), (0.88, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.18, v(-0.35, 0, 0)), (0.38, v(0.65, 0.05, 0)), (0.52, v(0.95, 0.05, 0)), (0.88, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.2, v(-0.75, -0.05, 0.06)), (0.38, v(0.8, 0.1, -0.06)), (0.52, v(1.4, 0.12, -0.06)), (0.88, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.2, v(-0.1, 0, 0)), (0.38, v(0.1, 0.08, 0)), (0.86, v(0, 0, 0))])
        g.right = Track([(0, v(-13, -12, 27)), (0.2, v(-40, 4, -12)), (0.3, v(-32, 2, 30)), (0.38, v(-6, 0, 50)), (0.52, v(28, -4, 32)), (0.7, v(4, -12, 28)), (0.9, v(-13, -12, 27))])
        g.rightShare = Track([(0, 0), (0.08, 1), (0.72, 1), (0.9, 0)])
        g.rightTurn = Track([(0, v(0.5, 0, 1)), (0.2, v(1.0, 1.3, 1)), (0.38, v(0.9, 1.5, 1)), (0.55, v(0.9, 1.5, 1)), (0.75, v(0.5, 0.3, 1))])
        g.left = Track([(0, v(10, 0, 22)), (0.38, v(18, -4, 8)), (0.6, v(14, -2, 14))])
        g.leftShare = Track([(0, 0), (0.16, 0.85), (0.66, 0.85), (0.88, 0)])
        g.leftTurn = Track([(0, v(0.5, 0.4, 0.8))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.3, v(0, 0, 14)), (0.6, v(0, 0, 14)), (0.9, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.36, v(0.65, 0, 0.6)), (0.56, v(0.65, 0, 0.6)), (0.86, v(0, 0, 0))])
        g.tilt = Track([(0, 1.5), (0.2, 1.7), (0.3, 1.15), (0.38, 0.35), (0.5, -0.2), (0.7, 0.9), (0.9, 1.5)])
        return g
    }()

    /// From behind the ear, with a step.
    static let toss: Gesture = {
        var g = Gesture(length: 0.62, moment: 0.27)
        g.hips = Track([(0, v(0, 0, 0)), (0.14, v(-3, -2, -8)), (0.28, v(2, -6, 16)), (0.38, v(2, -7, 17)), (0.6, v(0, 0, 0))])
        g.pelvis = Track([(0, v(0, 0, 0)), (0.14, v(-0.3, 0, 0)), (0.27, v(0.6, 0.06, 0)), (0.38, v(0.75, 0.06, 0)), (0.6, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.15, v(-0.6, -0.14, 0.08)), (0.27, v(0.9, 0.12, -0.05)), (0.38, v(1.2, 0.26, -0.05)), (0.6, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.15, v(-0.05, 0, 0)), (0.3, v(0.1, 0.08, 0)), (0.6, v(0, 0, 0))])
        g.right = Track([(0, v(-13, -12, 27)), (0.15, v(-30, 20, -22)), (0.22, v(-22, 26, 20)), (0.27, v(-8, 18, 52)), (0.37, v(8, -14, 46)), (0.62, v(-9, 1, 21))])
        g.rightShare = Track([(0, 0), (0.06, 1), (0.44, 1), (0.62, 0)])
        g.rightTurn = Track([(0, v(0.5, 0, 1)), (0.15, v(1.1, 0.6, 1)), (0.26, v(0.7, 0.9, 1)), (0.3, v(0.6, 1.2, 0.1)), (0.5, v(0.4, 0.5, 0.6))])
        g.left = Track([(0, v(10, 8, 42)), (0.27, v(16, -8, 10))])
        g.leftShare = Track([(0, 0), (0.12, 0.9), (0.4, 0.8), (0.6, 0)])
        g.leftTurn = Track([(0, v(0.5, 0.8, 0.5))])
        g.leftFoot = Track([(0, v(0, 0, 0)), (0.24, v(0, 0, 20)), (0.42, v(0, 0, 20)), (0.62, v(0, 0, 0))])
        g.rightHeel = Track([(0, v(0, 0, 0)), (0.26, v(0.75, 0, 0.5)), (0.42, v(0.75, 0, 0.5)), (0.6, v(0, 0, 0))])
        g.tilt = Track([(0, 1.5), (0.15, 2.0), (0.27, 1.1), (0.36, 0.6)])
        return g
    }()

    /// One hand up, and down hard: for anything that comes from above.
    static let call: Gesture = {
        var g = Gesture(length: 0.7, moment: 0.34)
        g.hips = Track([(0, v(0, 0, 0)), (0.2, v(0, 7, -2)), (0.36, v(0, -9, 4)), (0.46, v(0, -9, 4)), (0.68, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.2, v(0.25, -0.26, 0)), (0.36, v(0.45, 0.26, 0)), (0.46, v(0.45, 0.28, 0)), (0.68, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.18, v(0, -0.2, 0)), (0.36, v(0, 0.06, 0)), (0.66, v(0, 0, 0))])
        g.right = Track([(0, v(-10, 0, 22)), (0.2, v(-12, 46, 10)), (0.27, v(-11, 44, 20)), (0.36, v(-8, -18, 36)), (0.48, v(-8, -18, 35)), (0.7, v(-9, 1, 21))])
        g.rightShare = Track([(0, 0), (0.08, 1), (0.5, 1), (0.7, 0)])
        g.rightTurn = Track([(0, v(0.4, 0.3, 0.4)), (0.2, v(0.3, 0.2, 0.1)), (0.34, v(0.5, 0.4, 1))])
        g.left = Track([(0, v(12, -6, 22))])
        g.leftShare = Track([(0, 0), (0.18, 0.8), (0.48, 0.8), (0.68, 0)])
        g.leftTurn = Track([(0, v(0.6, 0.6, 0.8))])
        g.tilt = Track([(0, 1.5), (0.2, 1.5), (0.36, 0.5), (0.6, 1.3)])
        return g
    }()

    /// Arms across the eyes, turned away.
    static let shield: Gesture = {
        var g = Gesture(length: 1.3, moment: 0.1)
        g.hips = Track([(0, v(0, 0, 0)), (0.12, v(0, -7, -9)), (0.9, v(0, -7, -8)), (1.3, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.12, v(-0.35, 0.1, 0)), (0.9, v(-0.3, 0.16, 0)), (1.3, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.12, v(-0.5, 0.4, 0)), (0.9, v(-0.4, 0.4, 0)), (1.3, v(0, 0, 0))])
        g.right = Track([(0, v(-3, 20, 17))])
        g.left = Track([(0, v(4, 14, 21))])
        g.rightShare = Track([(0, 0), (0.1, 1), (0.95, 1), (1.3, 0)])
        g.leftShare = g.rightShare
        g.rightTurn = Track([(0, v(0.9, 0.5, 0.3))])
        g.leftTurn = Track([(0, v(0.8, 0.5, 0.3))])
        return g
    }()

    /// Hands against walls that were not there a moment ago.
    static let boxedIn: Gesture = {
        var g = Gesture(length: 1.2, moment: 0.5)
        g.hips = Track([(0, v(0, 0, 0)), (0.3, v(3, -2, 2)), (0.6, v(-3, -2, 1)), (0.9, v(3, -2, 2)), (1.2, v(0, 0, 0))])
        g.chest = Track([(0, v(0, 0, 0)), (0.3, v(0.5, 0.02, 0.05)), (0.6, v(0.15, 0.02, -0.05)), (0.9, v(0.5, 0.02, 0.05)), (1.2, v(0, 0, 0))])
        g.head = Track([(0, v(0, 0, 0)), (0.3, v(0.5, -0.1, 0)), (0.6, v(-0.6, -0.1, 0)), (0.9, v(0.5, -0.1, 0)), (1.2, v(0, 0, 0))])
        g.right = Track([(0, v(-16, 6, 32)), (0.3, v(-14, 12, 36)), (0.6, v(-22, 4, 30)), (0.9, v(-14, 12, 36))])
        g.left = Track([(0, v(14, 2, 34)), (0.3, v(20, 4, 32)), (0.6, v(13, 12, 37)), (0.9, v(20, 4, 32))])
        g.rightShare = Track([(0, 0), (0.15, 1), (1.05, 1), (1.2, 0)])
        g.leftShare = g.rightShare
        g.rightTurn = Track([(0, v(0.7, 0.1, 0))])
        g.leftTurn = Track([(0, v(0.7, 0.1, 0))])
        return g
    }()
}
