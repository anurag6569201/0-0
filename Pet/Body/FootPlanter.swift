import SceneKit
import simd

/// Keeps the feet where they are put down.
///
/// The animation decides when a foot lifts. While it is down it stays on one spot, and the leg bends to make
/// up for any difference between how far the animation steps and how far the body moves. When the body moves
/// too far for that, the foot takes a step instead of sliding along the floor.
final class FootPlanter {
    private final class Foot {
        struct Hold {
            var spot: simd_float2
            /// Which way the body faced when the foot came down.
            var yaw: Float
        }
        struct Step {
            let from: Hold
            let duration: Float
            let height: Float
            var time: Float = 0
        }

        let leg: Limb
        let ball: SCNNode
        /// The heel and the toe, each with the point on the sole below it.
        let soles: [(bone: SCNNode, point: SCNVector3)]
        var hold: Hold?
        var step: Step?
        /// What is left of the last correction after the foot came up.
        var leftover = simd_float2.zero
        var leftoverTurn: Float = 0
        var lastBall: simd_float2?
        /// How far the foot goes out of its way to get past the other one.
        var aside: Float = 0
        /// Brings the sole of a kick exactly onto its mark, and fades afterwards.
        var aim = simd_float3.zero

        init(leg: Limb, ball: SCNNode, soles: [(bone: SCNNode, point: SCNVector3)]) {
            self.leg = leg
            self.ball = ball
            self.soles = soles
        }

        func release(_ offset: simd_float2, turn: Float) {
            hold = nil
            step = nil
            leftover = offset
            leftoverTurn = turn
        }
    }

    private let feet: [Foot]
    private let hips: SCNNode
    private var strength = Spring()
    private var stride = Spring(value: 1)

    /// `soles` lists the left heel and toe, then the right heel and toe.
    init?(body: SCNNode, soles: [(bone: SCNNode, localSolePoint: SCNVector3)]) {
        guard soles.count == 4, let hips = body.childNode(withName: "mixamorig_Hips", recursively: true) else { return nil }
        self.hips = hips
        feet = ["Left", "Right"].enumerated().compactMap { index, side in
            guard let leg = Limb(in: body, upper: "mixamorig_\(side)UpLeg", lower: "mixamorig_\(side)Leg", end: "mixamorig_\(side)Foot"),
                  let ball = body.childNode(withName: "mixamorig_\(side)ToeBase", recursively: true) else { return nil }
            return Foot(leg: leg, ball: ball, soles: soles[(index * 2)..<(index * 2 + 2)].map { ($0.bone, $0.localSolePoint) })
        }
        guard feet.count == 2 else { return nil }
    }

    struct Situation {
        /// Height of whatever the pet stands on.
        var surface: CGFloat
        /// Which way the body faces.
        var yaw: CGFloat
        /// How fast the body moves over the ground, in points per second. Positive is to the right.
        var velocity: CGFloat
        /// Moves the left foot forward and the right one back by half of this, for a firm stand.
        var spread: CGFloat = 0
        /// Shortens or lengthens the steps of the animation to match the speed. 1 leaves them alone.
        var stride: CGFloat = 1
        /// True while the animation walks, runs or kicks, and lifts each foot when it has to. Otherwise a foot that
        /// is in the wrong place takes a step of its own.
        var isLiftingFeet = false
        /// Keeps the legs from crossing.
        var keepsFeetApart = true
        /// Bends the knees in the air when the feet would go below the surface. The jumps are worked out for the
        /// first character, and longer legs reach the ground sooner.
        var foldsLegs = false
        /// Where the sole of a kicking foot has to be, and how much of the way there it is, from 0 to 1.
        var mark: (point: CGPoint, isRightFoot: Bool, share: CGFloat)?
        /// Points per model centimetre.
        var scale: CGFloat
        /// False in the air, or when the feet have nothing to do with the ground.
        var isGrounded: Bool
    }

    /// Call once per frame, after the animation and the body's position have been applied.
    func apply(_ situation: Situation, deltaTime: CGFloat) {
        // The legs have to be ready the moment the feet touch the ground, but let go gently.
        if situation.isGrounded { strength = Spring(value: 1) } else { strength.settle(on: 0, stiffness: 26, deltaTime: deltaTime) }
        stride.settle(on: situation.stride, stiffness: 18, deltaTime: deltaTime)
        guard strength.value > 0.01 || situation.foldsLegs || situation.mark != nil || feet.contains(where: { simd_length($0.aim) > 0.1 }), deltaTime > 0 else {
            feet.forEach { $0.release(.zero, turn: 0); $0.lastBall = nil }
            return
        }
        let cm = Float(situation.scale), dt = Float(deltaTime), surface = Float(situation.surface)
        let velocity = Float(situation.velocity), speed = abs(velocity)
        let yaw = Float(situation.yaw), stride = Float(max(self.stride.value, 0))
        let middle = hips.presentation.simdWorldPosition

        for (index, foot) in feet.enumerated() {
            let ankle = foot.leg.endPosition
            var ball = simd_float2(foot.ball.presentation.simdWorldPosition.x, foot.ball.presentation.simdWorldPosition.z)
            // Only forwards and backwards. Steps that also got narrower would put one foot in front of the other.
            let forward = simd_float2(sin(yaw), cos(yaw)), outward = simd_float2(cos(yaw), -sin(yaw)) * (index == 0 ? 1 : -1)
            let fromHips = ball - simd_float2(middle.x, middle.z)
            var shortened = forward * (-simd_dot(fromHips, forward) * (1 - stride) + Float(situation.spread) * (index == 0 ? 0.5 : -0.5))
            // Each foot stays on its own side, except in the middle of a kick.
            if situation.keepsFeetApart { shortened += outward * max(4.5 * cm - simd_dot(fromHips, outward), 0) }
            ball += shortened
            // Shorter steps are also lower ones.
            var sole = (foot.soles.map { Float($0.bone.presentation.convertPosition($0.point, to: nil).y) }.min() ?? surface) - surface
            let lowered = -max(sole, 0) * (1 - min(stride, 1)) * 0.6
            sole += lowered

            let movement = foot.lastBall.map { (ball - $0) / dt } ?? .zero
            foot.lastBall = ball
            let isSwinging = simd_length(movement) > max(70 * cm, speed * 0.8)
            // The body may have turned over the foot it stands on. Then the other one has to go round that.
            var around: Float = 0
            if situation.keepsFeetApart, situation.isGrounded, foot.hold == nil, let standing = feet[1 - index].hold {
                around = min(max(7 * cm - simd_dot(ball - standing.spot, outward), 0), 18 * cm)
            }
            foot.aside += (around - foot.aside) * (1 - exp(-dt / 0.05))
            shortened += outward * foot.aside
            ball += outward * foot.aside

            if situation.isGrounded {
                update(
                    foot, other: feet[1 - index], ball: ball, sole: sole, yaw: yaw, isLeft: index == 0, isSwinging: isSwinging,
                    isLiftingFeet: situation.isLiftingFeet, isSlow: speed < (situation.isLiftingFeet ? 90 : 230) * cm, cm: cm, dt: dt
                )
            } else if let hold = foot.hold {
                foot.release(hold.spot - ball, turn: Self.wrap(hold.yaw - yaw))
            }

            var offset = foot.leftover, turn = foot.leftoverTurn, lift: Float = 0
            if let hold = foot.hold {
                offset = hold.spot - ball
                turn = Self.wrap(hold.yaw - yaw)
            } else if let step = foot.step {
                let t = min(step.time / step.duration, 1), eased = t * t * (3 - 2 * t)
                // Aim for where the body is going to be when the foot comes down.
                let lead = simd_float2(velocity, 0) * max(step.duration - step.time, 0) * 0.8
                offset = (step.from.spot - ball) * (1 - eased) + lead * eased
                turn = Self.wrap(step.from.yaw - yaw) * (1 - eased)
                lift = sin(t * .pi) * step.height
            }
            if let mark = situation.mark, mark.isRightFoot == (index == 1) {
                let sole = (ankle + foot.soles[1].bone.presentation.simdWorldPosition) / 2
                foot.aim = simd_float3(Float(mark.point.x) - sole.x, Float(mark.point.y) - sole.y, 0) * Float(mark.share)
            } else {
                foot.aim *= exp(-dt / 0.07)
            }
            let share = Float(strength.value)
            // Never let a sole sink into the floor, and pick a foot up to move it while standing.
            let clearance = foot.hold == nil && !situation.isLiftingFeet ? min(simd_length(movement) * 0.018, 4.5 * cm) : 0
            let rise = max(clearance - sole, 0) + lift
            var change = simd_float3(shortened.x + offset.x, lowered + rise, shortened.y + offset.y) * share + foot.aim
            if situation.foldsLegs, !situation.isGrounded { change.y = max(change.y, lowered - sole) }
            guard simd_length(change) > 0.02 || abs(turn) > 0.002 else { continue }
            foot.leg.reach(
                ankle + change, turn: simd_quatf(angle: turn * share, axis: simd_float3(0, 1, 0)),
                fold: simd_float3(sin(yaw), 0, cos(yaw))
            )
        }
    }

    private func update(
        _ foot: Foot, other: Foot, ball: simd_float2, sole: Float, yaw: Float,
        isLeft: Bool, isSwinging: Bool, isLiftingFeet: Bool, isSlow: Bool, cm: Float, dt: Float
    ) {
        if var step = foot.step {
            step.time += dt
            foot.step = step
            if step.time >= step.duration {
                foot.step = nil
                foot.leftover = .zero
                foot.leftoverTurn = 0
                foot.hold = Foot.Hold(spot: ball, yaw: yaw)
            }
        } else if let hold = foot.hold {
            let error = hold.spot - ball, turn = Self.wrap(hold.yaw - yaw)
            let takesSteps = isSlow && !isLiftingFeet
            // Turning left makes the yaw larger, and the left foot is on the inside.
            let isInside = (turn < 0) == isLeft
            let limit = (takesSteps ? 6 : isLiftingFeet ? 32 : 15) * cm, turnLimit: Float = takesSteps ? 0.32 : 1
            if sole > 3.6 * cm || (isSwinging && !isSlow) {
                foot.release(error, turn: turn)
            } else if simd_length(error) > limit || abs(turn) > turnLimit {
                if !takesSteps {
                    foot.release(error, turn: turn)
                } else if other.hold != nil, isInside || abs(turn) < turnLimit * 1.5 && simd_length(error) > limit || abs(turn) > turnLimit * 2 {
                    // One foot at a time, and only while the other one carries the weight. In a turn, the foot on the
                    // inside goes first, so the legs do not cross.
                    let distance = simd_length(error)
                    foot.step = Foot.Step(
                        from: hold, duration: min(0.2 + distance / (400 * cm), 0.34),
                        height: min(3 * cm + distance * 0.14, 10 * cm)
                    )
                    foot.hold = nil
                }
            }
        } else {
            let fade = exp(-dt / 0.055)
            foot.leftover *= fade
            foot.leftoverTurn *= fade
            if sole < 1.8 * cm, !isSwinging {
                foot.hold = Foot.Hold(spot: ball + foot.leftover, yaw: yaw + foot.leftoverTurn)
            }
        }
    }

    /// How far apart the feet would be, sideways, if the body faced `yaw`. Below zero the legs are crossed. In points.
    func gap(facing yaw: CGFloat) -> CGFloat {
        let left = feet[0].ball.presentation.simdWorldPosition, right = feet[1].ball.presentation.simdWorldPosition
        return CGFloat(left.x - right.x) * cos(yaw) - CGFloat(left.z - right.z) * sin(yaw)
    }

    /// Moves the feet along when what the pet stands on is moved.
    func shift(by offset: CGVector) {
        for foot in feet {
            foot.hold?.spot.x += Float(offset.dx)
            foot.lastBall?.x += Float(offset.dx)
            if let step = foot.step {
                var from = step.from
                from.spot.x += Float(offset.dx)
                foot.step = Foot.Step(from: from, duration: step.duration, height: step.height, time: step.time)
            }
        }
    }

    #if DEBUG
    /// One letter per foot: held, stepping or free.
    var states: String { feet.map { $0.hold != nil ? "H" : $0.step != nil ? "S" : "f" }.joined() }
    #endif

    /// Forgets where the feet were, for when the pet is put somewhere else.
    func reset() {
        for foot in feet {
            foot.release(.zero, turn: 0)
            foot.lastBall = nil
        }
    }

    private static func wrap(_ angle: Float) -> Float {
        atan2(sin(angle), cos(angle))
    }
}
