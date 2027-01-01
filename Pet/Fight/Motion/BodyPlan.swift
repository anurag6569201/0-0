import simd

/// A pose described the way a trainer would: where the hips, hands and feet are, and how far the body is turned.
///
/// `Pose` says how every joint is bent, which nobody can write down by hand. A plan is turned into a pose by working out
/// how the arms and legs have to bend to get there. Lengths are centimetres at the first character's size, angles are
/// radians, and the body faces along z with its left along x.
nonisolated struct BodyPlan: Sendable {
    struct Hand: Sendable {
        /// The fist, measured from the middle between the shoulders, along the axes of the body rather than of the chest.
        var place: simd_float3
        /// How far the elbow points out to the side. 0 is straight down, a right angle is level with the shoulder.
        var elbow: Float
        /// 0 has the thumb on top, a right angle the palm down, and below zero the palm up.
        var roll: Float
        /// 0 is an open hand, 1 a fist.
        var grip: Float = 1

        /// Which way the elbow points when the fist is `along` from the shoulder.
        private static func elbowWay(_ along: simd_float3, _ elbow: Float, _ side: Side) -> simd_float3 {
            let (down, out) = axes(along, side)
            return down * cos(elbow) + out * sin(elbow)
        }
        private static func turn(_ from: simd_float3, _ to: simd_float3) -> simd_quatf { simd_quatf(from: from, to: to) }
        private static func axes(_ along: simd_float3, _ side: Side) -> (down: simd_float3, out: simd_float3) {
            let down = (-.up + along * along.y).unit(or: .ahead)
            return (down, simd_cross(along, down) * side.sign)
        }

        /// Part of the way to another one. A hand goes round the shoulder it hangs on and not through it, and the elbow takes the short way.
        /// From behind the back it comes forward along the side of the body.
        func mixed(with other: Hand, _ share: Float, _ side: Side) -> Hand {
            guard share > 0 else { return self }
            guard share < 1 else { return other }
            let shoulder = simd_float3(16.5 * side.sign, 0, 0), a = place - shoulder, b = other.place - shoulder, from = a.unit(or: .ahead), to = b.unit(or: .ahead)
            /// Behind the back, or next to it on the wrong side.
            func isBehind(_ hand: Hand) -> Bool { hand.place.z < 5 && hand.place.x * side.sign < 22 && hand.place.y > -66 }
            guard isBehind(self) != isBehind(other), max(place.z, other.place.z) > 9 else { return swung(to: other, share, side, a, b, shoulder) }
            // Hanging down, with the elbow to the back.
            let low = simd_normalize(simd_float3(0.42 * side.sign, -0.9, 0.02)), (down, out) = Self.axes(low, side), back = simd_float3(0, 0, -1)
            let first = acos(min(max(simd_dot(from, low), -1), 1)), second = acos(min(max(simd_dot(low, to), -1), 1)), part = first / max(first + second, 1e-3), c = low * (simd_length(a) * (1 - part) + simd_length(b) * part)
            let hanging = Hand(place: shoulder + c, elbow: atan2(simd_dot(back, out), simd_dot(back, down)), roll: roll + Ease.wrap(other.roll - roll) * part, grip: grip + (other.grip - grip) * part)
            return share < part ? swung(to: hanging, share / part, side, a, c, shoulder) : hanging.swung(to: other, (share - part) / (1 - part), side, c, b, shoulder)
        }

        /// Straight from one place round the shoulder to another. `a` and `b` are the two places seen from there.
        private func swung(to other: Hand, _ share: Float, _ side: Side, _ a: simd_float3, _ b: simd_float3, _ shoulder: simd_float3) -> Hand {
            let from = a.unit(or: .ahead), to = b.unit(or: .ahead), whole = simd_quatf(from: from, to: to).spin
            let there = simd_quatf(spin: whole * share), back = simd_quatf(spin: whole * (share - 1)), along = there.act(from)
            let p = there.act(Self.elbowWay(from, elbow, side)), q = back.act(Self.elbowWay(to, other.elbow, side))
            var turn = atan2(simd_dot(simd_cross(p, q), along), simd_dot(p, q))
            // When both ways are about as long, it goes round the outside, where there is no body.
            if abs(turn) > 2.4, simd_quatf(angle: turn / 2, axis: along).act(p).x * side.sign < 0 { turn -= 2 * .pi * (turn < 0 ? -1 : 1) }
            let way = simd_quatf(angle: turn * share, axis: along).act(p), (down, out) = Self.axes(along, side)
            return Hand(
                place: shoulder + along * (simd_length(a) + (simd_length(b) - simd_length(a)) * share), elbow: atan2(simd_dot(way, out), simd_dot(way, down)),
                roll: roll + Ease.wrap(other.roll - roll) * share, grip: grip + (other.grip - grip) * share
            )
        }
    }

    struct Foot: Sendable {
        /// Where the ball of the foot is on the floor, measured from the point below the hips. `y` is its height.
        var place: simd_float3
        /// Which way the toes point.
        var yaw: Float
        /// How far the heel is off the floor, as an angle.
        var heel: Float = 0
        /// How far the knee is turned away from where one would expect it, round the line from the hip to the ankle.
        var knee: Float = 0
    }

    /// Where one expects a knee to point: between the toes and the front of the hips.
    private static func kneeWay(_ yaw: Float, _ hipsAhead: simd_float3) -> simd_float3 {
        let front = atan2(hipsAhead.x, hipsAhead.z), way = front + 0.62 * sin(Ease.wrap(yaw - front))
        return simd_float3(sin(way), 0.1, cos(way))
    }

    /// How far the hips are from where they are when standing up straight.
    var hips = simd_float3.zero
    /// Turned to the left, leaning forward, and tipped to the right.
    var pelvis = simd_float3.zero
    var chest = simd_float3.zero
    var head = simd_float3.zero
    var left: Hand
    var right: Hand
    var leftFoot: Foot
    var rightFoot: Foot

    subscript(hand side: Side) -> Hand {
        get { side == .left ? left : right }
        set { if side == .left { left = newValue } else { right = newValue } }
    }

    subscript(foot side: Side) -> Foot {
        get { side == .left ? leftFoot : rightFoot }
        set { if side == .left { leftFoot = newValue } else { rightFoot = newValue } }
    }

    private static func turn(_ angles: simd_float3) -> simd_quatf { simd_quatf(yaw: angles.x, pitch: angles.y, roll: angles.z) }

    private static func angles(_ turn: simd_quatf) -> simd_float3 {
        let front = turn.act(.ahead), yaw = atan2(front.x, front.z), pitch = -asin(min(max(front.y, -1), 1))
        let rest = simd_quatf(yaw: yaw, pitch: pitch).inverse * turn, side = rest.act(simd_float3(1, 0, 0))
        return simd_float3(yaw, pitch, atan2(side.y, side.x))
    }

    // MARK: From a pose

    /// Describes a pose that exists already, such as one from a recording.
    init(_ pose: Pose, rig: Rig) {
        let body = Body(rig, pose)
        func moved(_ bone: Bone) -> simd_quatf { body.turn(bone) * rig.rest[bone.rawValue].inverse }
        hips = simd_float3(0, pose.hips.y - rig.hipHeight, 0)
        pelvis = Self.angles(moved(.hips))
        chest = Self.angles(moved(.spine2))
        head = Self.angles(moved(.head))
        let middle = (body.place(.leftArm) + body.place(.rightArm)) / 2
        func hand(_ side: Side) -> Hand {
            let fist = body.place(rig.fists[side.rawValue]), root = body.place(side.arm), elbow = body.place(side.foreArm), along = (body.place(side.hand) - root).unit(or: .ahead)
            let down = (-.up + along * along.y).unit(or: .ahead), out = simd_cross(along, down) * side.sign
            let bend = elbow - root - along * simd_dot(elbow - root, along)
            let palm = moved(side.hand).act(-.up), lower = (body.place(side.hand) - elbow).unit(or: along)
            let level = (-.up + lower * lower.y).unit(or: .ahead), inward = simd_cross(level, lower) * side.sign
            return Hand(
                place: fist - middle, elbow: atan2(simd_dot(bend, out), simd_dot(bend, down)), roll: atan2(simd_dot(palm, level), simd_dot(palm, inward))
            )
        }
        left = hand(.left)
        right = hand(.right)
        func foot(_ side: Side) -> Foot {
            let ball = body.place(side.toe), front = moved(side.foot).act(.ahead), yaw = atan2(front.x, front.z)
            let hip = body.place(side.upLeg), along = (body.place(side.foot) - hip).unit(or: -.up)
            func across(_ way: simd_float3) -> simd_float3 { way - along * simd_dot(way, along) }
            let usual = across(Self.kneeWay(yaw, moved(.hips).act(.ahead))), real = across(body.place(side.leg) - hip)
            return Foot(
                place: simd_float3(ball.x - pose.hips.x, max(ball.y - rig.ballHeight(side), 0), ball.z - pose.hips.z), yaw: yaw,
                heel: max(-asin(min(max(front.y, -1), 1)), 0), knee: atan2(simd_dot(simd_cross(usual, real), along), simd_dot(usual, real)) * Ease.ramp(simd_length(real), 0.5, 4)
            )
        }
        leftFoot = foot(.left)
        rightFoot = foot(.right)
    }

    // MARK: To a pose

    /// The pose of `rig` that fits the plan best. Arms and legs are as long as they are: what is out of reach stays so.
    func pose(_ rig: Rig) -> Pose {
        var pose = Pose(), body = Body(rig, pose)
        func set(_ bone: Bone, _ turn: simd_quatf) {
            pose[bone] = bone.parent.map { body.turn($0).inverse * turn } ?? turn
            body.update(rig, pose, from: bone.rawValue)
        }
        func rest(_ bone: Bone) -> simd_quatf { rig.rest[bone.rawValue] }

        let pelvisTurn = Self.turn(pelvis), chestTurn = Self.turn(chest), headTurn = Self.turn(head)
        pose.hips = simd_float3(hips.x * rig.legShare, rig.hipHeight + hips.y * rig.legShare, hips.z * rig.legShare)
        pose[.hips] = pelvisTurn * rest(.hips)
        body = Body(rig, pose)
        for (bone, share) in [(Bone.spine, Float(0.3)), (.spine1, 0.66), (.spine2, 1)] { set(bone, pelvisTurn.toward(chestTurn, share) * rest(bone)) }
        set(.neck, chestTurn.toward(headTurn, 0.5) * rest(.neck))
        set(.head, headTurn * rest(.head))

        for side in Side.allCases { set(side.shoulder, chestTurn * rest(side.shoulder)) }
        let middle = (body.place(.leftArm) + body.place(.rightArm)) / 2
        for side in Side.allCases {
            let hand = self[hand: side]
            Self.reach(&pose, &body, rig, side, fist: middle + hand.place * rig.armShare, elbow: hand.elbow, roll: hand.roll, chest: chestTurn)
        }
        for side in Side.allCases {
            let foot = self[foot: side]
            let place = simd_float3(foot.place.x * rig.legShare, foot.place.y + rig.ballHeight(side), foot.place.z * rig.legShare)
            Self.stand(&pose, &body, rig, side, ball: place, yaw: foot.yaw, heel: foot.heel, knee: foot.knee)
        }
        return pose
    }

    /// Bends an arm so that the fist is at a place.
    static func reach(
        _ pose: inout Pose, _ body: inout Body, _ rig: Rig, _ side: Side, fist: simd_float3, elbow: Float, roll: Float, chest: simd_quatf? = nil
    ) {
        let handLength = simd_length(rig.fists[side.rawValue].place)
        // The shoulder goes along with a long reach, and up with a raised arm.
        if let chest {
            let from = body.place(side.arm), way = fist - from, far = simd_length(way) / (rig.armLength + handLength)
            let give = Ease.ramp(far, 0.72, 1.06) * 0.34, along = (from - body.place(side.shoulder)).unit(or: simd_float3(side.sign, 0, 0))
            let pull = simd_quatf(from: along, to: simd_normalize(along + way.unit(or: along) * give))
            pose[side.shoulder] = body.turn(.spine2).inverse * (pull * chest * rig.rest[side.shoulder.rawValue])
            body.update(rig, pose, from: side.shoulder.rawValue)
        }
        let root = body.place(side.arm), toFist = fist - root, along = toFist.unit(or: .ahead)
        // The wrist is in line with the forearm, so aim for a point that leaves room for the hand.
        let down = (-.up + along * along.y).unit(or: chest?.act(.ahead) ?? .ahead), out = simd_cross(along, down) * side.sign
        let pole = down * cos(elbow) + out * sin(elbow)
        let upper = simd_length(rig.offsets[side.foreArm.rawValue]), lower = simd_length(rig.offsets[side.hand.rawValue]) + handLength
        let (joint, end) = Self.bend(from: root, to: fist, upper, lower, pole: pole)
        let upperWay = (joint - root).unit(or: along), lowerWay = (end - joint).unit(or: along)
        let hinge = Self.hinge(upperWay, lowerWay, or: simd_cross(pole, along).unit(or: .up))
        // Where the palm has to look.
        let level = (-.up + lowerWay * lowerWay.y).unit(or: .ahead), inward = simd_cross(level, lowerWay) * side.sign
        setArm(&pose, &body, rig, side, upperWay, lowerWay, hinge: hinge, palm: inward * cos(roll) + level * sin(roll))
    }

    /// The axis a joint bends about, or `other` when it is as good as straight.
    static func hinge(_ upper: simd_float3, _ lower: simd_float3, or other: simd_float3) -> simd_float3 {
        let hinge = simd_cross(upper, lower), size = simd_length(hinge)
        return size > 0.02 ? hinge / size : other
    }

    /// Turns the bones of an arm to point in the given directions. Without a `palm` the hand just goes along.
    static func setArm(
        _ pose: inout Pose, _ body: inout Body, _ rig: Rig, _ side: Side, _ upperWay: simd_float3, _ lowerWay: simd_float3, hinge: simd_float3, palm: simd_float3?
    ) {
        // At rest the arm points to the side and the elbow folds it forwards.
        let restWay = simd_float3(side.sign, 0, 0), restFrame = frame(restWay, simd_float3(0, -side.sign, 0)).inverse
        let upperTurn = frame(upperWay, hinge) * restFrame * straight(rig, side.arm, side.foreArm, along: restWay), plain = frame(lowerWay, hinge) * restFrame
        // The forearm does most of the turning of a hand.
        let now = plain.act(-.up), twist = palm.map { atan2(simd_dot(simd_cross(now, $0), lowerWay), simd_dot(now, $0)) } ?? 0
        let lowerTurn = simd_quatf(angle: twist * 0.6, axis: lowerWay) * plain * straight(rig, side.foreArm, side.hand, along: restWay)
        let handTurn = simd_quatf(angle: twist, axis: lowerWay) * plain * straight(rig, side.hand, side.hand, along: restWay)
        pose[side.arm] = body.turn(side.shoulder).inverse * upperTurn
        pose[side.foreArm] = upperTurn.inverse * lowerTurn
        pose[side.hand] = lowerTurn.inverse * handTurn
        body.update(rig, pose, from: side.arm.rawValue)
    }

    /// Bends a leg so that the ball of the foot is at a place, with the foot turned by `yaw` and the heel raised.
    static func stand(_ pose: inout Pose, _ body: inout Body, _ rig: Rig, _ side: Side, ball: simd_float3, yaw: Float, heel: Float, knee: Float) {
        let turn = simd_quatf(yaw: yaw, pitch: heel), footTurn = turn * rig.rest[side.foot.rawValue]
        let ankle = ball - footTurn.act(rig.offsets[side.toe.rawValue]), root = body.place(side.upLeg)
        let upper = simd_length(rig.offsets[side.leg.rawValue]), lower = simd_length(rig.offsets[side.foot.rawValue])
        let hipsAhead = (body.turn(.hips) * rig.rest[0].inverse).act(.ahead)
        let pole = simd_quatf(angle: knee, axis: (ankle - root).unit(or: -.up)).act(kneeWay(yaw, hipsAhead))
        let (joint, end) = bend(from: root, to: ankle, upper, lower, pole: pole)
        let along = (ankle - root).unit(or: -.up), upperWay = (joint - root).unit(or: along), lowerWay = (end - joint).unit(or: along)
        let hinge = hinge(upperWay, lowerWay, or: simd_cross(pole, along).unit(or: simd_float3(1, 0, 0)))
        // The toes stay flat on the floor while the heel comes up.
        let toeTurn = simd_quatf(yaw: yaw, pitch: heel * 0.15) * rig.rest[side.toe.rawValue]
        setLeg(&pose, &body, rig, side, upperWay, lowerWay, hinge: hinge, foot: footTurn, toe: toeTurn)
    }

    static func setLeg(
        _ pose: inout Pose, _ body: inout Body, _ rig: Rig, _ side: Side, _ upperWay: simd_float3, _ lowerWay: simd_float3, hinge: simd_float3,
        foot: simd_quatf, toe: simd_quatf
    ) {
        // At rest the leg hangs down and the knee folds it back.
        let restFrame = frame(-.up, simd_float3(1, 0, 0)).inverse
        let upperTurn = frame(upperWay, hinge) * restFrame * straight(rig, side.upLeg, side.leg, along: -.up)
        let lowerTurn = frame(lowerWay, hinge) * restFrame * straight(rig, side.leg, side.foot, along: -.up)
        pose[side.upLeg] = body.turn(.hips).inverse * upperTurn
        pose[side.leg] = upperTurn.inverse * lowerTurn
        pose[side.foot] = lowerTurn.inverse * foot
        pose[side.toe] = foot.inverse * toe
        body.update(rig, pose, from: side.upLeg.rawValue)
    }

    /// How a bone is turned at rest, if it pointed exactly `along`. Nobody is modelled with perfectly straight limbs.
    private static func straight(_ rig: Rig, _ bone: Bone, _ next: Bone, along: simd_float3) -> simd_quatf {
        let rest = rig.rest[bone.rawValue], step = bone == next ? rig.fists[bone == .leftHand ? 0 : 1].place : rig.offsets[next.rawValue]
        return simd_quatf(from: rest.act(step).unit(or: along), to: along) * rest
    }

    /// Takes the x axis to `way` and the y axis as near as it gets to `hinge`.
    static func frame(_ way: simd_float3, _ hinge: simd_float3) -> simd_quatf {
        let y = (hinge - way * simd_dot(hinge, way)).unit(or: .up)
        return simd_normalize(simd_quatf(simd_float3x3(columns: (way, y, simd_cross(way, y)))))
    }

    /// Where the elbow or the knee has to be for the end to get to `target`, or as near as it can.
    static func bend(from root: simd_float3, to target: simd_float3, _ upper: Float, _ lower: Float, pole: simd_float3) -> (joint: simd_float3, end: simd_float3) {
        let way = target - root, along = way.unit(or: -.up)
        let distance = min(max(simd_length(way), abs(upper - lower) * 1.04 + 0.5), (upper + lower) * 0.9985)
        let cosine = min(max((upper * upper + distance * distance - lower * lower) / (2 * upper * distance), -1), 1)
        let side = (pole - along * simd_dot(pole, along)).unit(or: simd_cross(along, simd_float3(1, 0, 0)).unit(or: .ahead))
        let joint = root + (along * cosine + side * sqrt(1 - cosine * cosine)) * upper
        return (joint, root + along * distance)
    }
}

nonisolated extension Rig {
    /// The ball of the foot is the joint the toes bend at. It is this high when the foot is flat on the floor.
    func ballHeight(_ side: Side) -> Float {
        let toe = soles[side.rawValue * 2 + 1]
        return -rest[toe.bone.rawValue].act(toe.place).y
    }

    /// How long the legs and arms are next to the first character's.
    var legShare: Float { legLength / 77.6 }
    var armShare: Float { (armLength + simd_length(fists[0].place)) / 51.5 }
}
