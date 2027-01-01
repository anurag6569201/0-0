import simd

/// Small changes to a finished pose, such as bringing a fist exactly on to its mark.
nonisolated enum Adjust {
    /// Moves the end of an arm or a leg by `way`, as far as it reaches. The elbow or knee keeps pointing where it did, and the
    /// hand or foot keeps its direction.
    static func move(_ pose: inout Pose, _ body: inout Body, _ rig: Rig, upper: Bone, lower: Bone, end: Bone, by way: simd_float3) {
        guard simd_length_squared(way) > 1e-4, let parent = upper.parent else { return }
        let a = body.place(upper), b = body.place(lower), c = body.place(end), first = simd_distance(a, b), second = simd_distance(b, c)
        let isLeg = upper == .leftUpLeg || upper == .rightUpLeg, front = (body.turn(upper) * rig.rest[upper.rawValue].inverse).act(isLeg ? .ahead : -.ahead)
        let (joint, tip) = BodyPlan.bend(from: a, to: c + way, first, second, pole: pole(a, b, c, front: front, along: c + way - a))
        let upperTurn = simd_quatf(from: simd_normalize(b - a), to: (joint - a).unit(or: simd_normalize(b - a)))
        let lowerNow = upperTurn.act(c - b).unit(or: -.up), lowerTurn = simd_quatf(from: lowerNow, to: (tip - joint).unit(or: lowerNow)) * upperTurn
        let newUpper = upperTurn * body.turn(upper), newLower = lowerTurn * body.turn(lower), endTurn = body.turn(end)
        pose[upper] = body.turn(parent).inverse * newUpper
        pose[lower] = newUpper.inverse * newLower
        pose[end] = newLower.inverse * endTurn
        body.update(rig, pose, from: upper.rawValue)
    }

    /// Which way the joint in the middle points, once the whole limb has swung round to another direction. A straight limb points where
    /// its hinge lets it bend: a knee ahead, and an elbow away from where the forearm folds to.
    private static func pole(_ a: simd_float3, _ b: simd_float3, _ c: simd_float3, front: simd_float3, along way: simd_float3) -> simd_float3 {
        let before = (c - a).unit(or: -.up), swing = simd_quatf(from: before, to: way.unit(or: before)), out = b - a - before * simd_dot(b - a, before)
        let swung = swing.act(out + (front - before * simd_dot(front, before)) * (1 - Ease.ramp(simd_length(out), 0.3, 3)))
        // Folded up, a small step of the end is a big turn of that direction. Then the upper half just stays the way it points.
        let long = Ease.ramp(min(simd_length(c - a), simd_length(way)) / max(simd_distance(a, b) + simd_distance(b, c), 1), 0.3, 0.62)
        return long < 1 ? simd_mix((b - a).unit(or: swung), swung.unit(or: b - a), simd_float3(repeating: long)) : swung
    }

    static func moveHand(_ side: Side, by way: simd_float3, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        move(&pose, &body, rig, upper: side.arm, lower: side.foreArm, end: side.hand, by: way)
    }

    static func moveFoot(_ side: Side, by way: simd_float3, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        move(&pose, &body, rig, upper: side.upLeg, lower: side.leg, end: side.foot, by: way)
    }

    /// Brings a hand to a place as far as the joints let it. The elbow goes round by as little as it takes, and when that is not enough the
    /// hand stays short of the place.
    static func reach(_ side: Side, hand goal: simd_float3, _ anatomy: Anatomy, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        moveHand(side, by: goal - body.place(side.hand), &pose, &body, rig)
        swivel(side.arm, side.foreArm, side.hand, &pose, &body, rig) { anatomy.strain(arm: side, $0) }
        anatomy.settle(arm: side, &pose)
        body.update(rig, pose, from: side.arm.rawValue)
    }

    /// The same for the ankle and the knee.
    static func reach(_ side: Side, foot goal: simd_float3, _ anatomy: Anatomy, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        moveFoot(side, by: goal - body.place(side.foot), &pose, &body, rig)
        swivel(side.upLeg, side.leg, side.foot, &pose, &body, rig) { anatomy.strain(leg: side, $0) }
        anatomy.settle(leg: side, &pose)
        body.update(rig, pose, from: side.upLeg.rawValue)
    }

    /// Takes the elbow or the knee round the line from one end of the limb to the other until no joint is at its end any more.
    private static func swivel(_ upper: Bone, _ lower: Bone, _ end: Bone, _ pose: inout Pose, _ body: inout Body, _ rig: Rig, strain: (Pose) -> Float) {
        let now = strain(pose)
        guard now > 0.97, let parent = upper.parent else { return }
        let axis = (body.place(end) - body.place(upper)).unit(or: .up), from = body.turn(parent).inverse, tip = body.turn(end)
        func turned(_ angle: Float) -> Pose {
            let turn = simd_quatf(angle: angle, axis: axis), newUpper = turn * body.turn(upper), newLower = turn * body.turn(lower)
            var new = pose
            new[upper] = from * newUpper
            new[lower] = newUpper.inverse * newLower
            new[end] = newLower.inverse * tip
            return new
        }
        // Going further round costs something as well, so that it never takes the long way for a little.
        var best: (cost: Float, pose: Pose) = (max(now - 0.97, 0), pose)
        for n in 1...5 {
            for sign in [Float(1), -1] {
                let angle = sign * Float(n) * 0.11, new = turned(angle), cost = max(strain(new) - 0.97, 0) + abs(angle) * 0.12
                if cost < best.cost { best = (cost, new) }
            }
        }
        pose = best.pose
        body.update(rig, pose, from: upper.rawValue)
    }

    /// Moves the hips up or down while the feet stay where they are, apart from one that is `free`.
    static func raise(by height: Float, except free: Side?, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        guard abs(height) > 0.05 else { return }
        let feet = Side.allCases.filter { $0 != free }.map { ($0, body.place($0.foot)) }
        pose.hips.y += height
        body = Body(rig, pose)
        for (side, foot) in feet { moveFoot(side, by: foot - body.place(side.foot), &pose, &body, rig) }
    }

    /// How far the hips have to come down for both legs to reach the floor. A raised heel helps first.
    static func sag(_ body: Body, _ rig: Rig, feet: inout (left: Footing.Goal, right: Footing.Goal)) -> Float {
        let most = (simd_length(rig.offsets[Bone.leftLeg.rawValue]) + simd_length(rig.offsets[Bone.leftFoot.rawValue])) * 0.992
        var drop: Float = 0
        for side in Side.allCases {
            var goal = side == .left ? feet.left : feet.right
            func excess(_ heel: Float) -> Float {
                let turn = simd_quatf(yaw: goal.yaw, pitch: heel) * rig.rest[side.foot.rawValue]
                let ankle = goal.ball + simd_float3(0, rig.ballHeight(side), 0) - turn.act(rig.offsets[side.toe.rawValue]), hip = body.place(side.upLeg)
                let flat = simd_length((ankle - hip).flat), reach = sqrt(max(most * most - flat * flat, 0))
                return hip.y - ankle.y - reach
            }
            while excess(goal.heel) > 0, goal.heel < 0.85 { goal.heel += 0.04 }
            drop = max(drop, excess(goal.heel))
            if side == .left { feet.left = goal } else { feet.right = goal }
        }
        return drop
    }

    /// How far the hips have to come up because no knee folds any further.
    static func rise(_ body: Body, _ rig: Rig, feet: (left: Footing.Goal, right: Footing.Goal), standing: simd_float2) -> Float {
        let upper = simd_length(rig.offsets[Bone.leftLeg.rawValue]), lower = simd_length(rig.offsets[Bone.leftFoot.rawValue]), least = (upper * upper + lower * lower - 2 * upper * lower * 0.84).squareRoot()
        var most: Float = 0
        for side in Side.allCases {
            let goal = side == .left ? feet.left : feet.right, turn = simd_quatf(yaw: goal.yaw, pitch: goal.heel) * rig.rest[side.foot.rawValue]
            let ankle = goal.ball + simd_float3(0, rig.ballHeight(side), 0) - turn.act(rig.offsets[side.toe.rawValue]), way = body.place(side.upLeg) - ankle, flat = simd_length_squared(way.flat)
            guard flat < least * least else { continue }
            most = max(most, ((least * least - flat).squareRoot() - way.y) * standing[side.rawValue])
        }
        return most
    }

    /// Puts a foot somewhere, turned like this, and bends the leg so that it gets there.
    static func place(_ side: Side, ball: simd_float3, foot: simd_quatf, toe: simd_quatf, _ pose: inout Pose, _ body: inout Body, _ rig: Rig) {
        moveFoot(side, by: ball - foot.act(rig.offsets[side.toe.rawValue]) - body.place(side.foot), &pose, &body, rig)
        pose[side.foot] = body.turn(side.leg).inverse * foot
        pose[side.toe] = foot.inverse * toe
        body.update(rig, pose, from: side.foot.rawValue)
    }
}
