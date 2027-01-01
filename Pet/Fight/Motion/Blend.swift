import simd

/// Turns a sudden change of movement into a smooth one.
///
/// At the change it notes how far the body is from the new movement and how fast it was going, and lets that difference fade. Nothing
/// waits for it: the new movement starts at once, and the body catches up with it.
///
/// The back is compared turn by turn. Arms and legs are compared in the angles of their joints, because the shortest way from one turn
/// to another can lead an arm straight through the back it hangs on.
nonisolated struct Blend: Sendable {
    /// Something that fades without a jolt at either end.
    private struct Fading<Value: SIMD>: Sendable where Value.Scalar == Float, Value: Sendable {
        var value = Value.zero, speed = Value.zero
        mutating func settle(stiffness: Float, fade: Float, deltaTime: Float) {
            let pull = speed + value * stiffness
            value = (value + pull * deltaTime) * fade
            speed = (speed - pull * (stiffness * deltaTime)) * fade
        }
    }

    private static let trunk: [Bone] = [.hips, .spine, .spine1, .spine2, .neck, .head]
    private var turns = InlineArray<6, Fading<simd_float3>>(repeating: Fading())
    /// Left and right arm, left and right leg.
    private var limbs = InlineArray<4, Fading<SIMD16<Float>>>(repeating: Fading())
    private var hips = Fading<simd_float3>()
    /// In the air the hips go the way of a thrown stone, however the rest of the body turns: how high they are, how quickly they go up, and
    /// how far above the new movement that is.
    private var flight: (height: Float, speed: Float, gap: Float, gravity: Float)?
    var isFlying: Bool { flight != nil }
    private var stiffness: Float = 24
    private var isActive = false
    private let anatomy: Anatomy

    init(_ anatomy: Anatomy) { self.anatomy = anatomy }

    /// `shown` is what was seen last and `before` is `deltaTime` earlier. `next` is the new movement right now. `gravity` is for a body that
    /// has nothing to stand on.
    mutating func begin(from shown: Pose, before: Pose, to next: Pose, takes time: Float, gravity: Float? = nil, deltaTime: Float) {
        for (i, bone) in Self.trunk.enumerated() {
            turns[i].value = (shown[bone] * next[bone].inverse).spin
            turns[i].speed = ((shown[bone] * before[bone].inverse).spin / deltaTime).limited(to: 14) * 0.7
        }
        func speed(_ way: SIMD16<Float>) -> SIMD16<Float> { (way / deltaTime).clamped(lowerBound: SIMD16(repeating: -14), upperBound: SIMD16(repeating: 14)) * 0.7 }
        for side in Side.allCases {
            let arm = anatomy.arm(side, shown), leg = anatomy.leg(side, shown)
            limbs[side.rawValue].value = arm.away(from: anatomy.arm(side, next))
            limbs[side.rawValue].speed = speed(arm.away(from: anatomy.arm(side, before)))
            limbs[side.rawValue + 2].value = leg.away(from: anatomy.leg(side, next))
            limbs[side.rawValue + 2].speed = speed(leg.away(from: anatomy.leg(side, before)))
        }
        hips.value = shown.hips - next.hips
        hips.speed = ((shown.hips - before.hips) / deltaTime).limited(to: 260) * 0.7
        flight = gravity.map { (shown.hips.y, min(max((shown.hips.y - before.hips.y) / deltaTime, -400), 250), hips.value.y, $0) }
        if flight != nil { (hips.value.y, hips.speed.y) = (0, 0) }
        stiffness = 3.4 / max(time, 0.03)
        isActive = true
    }

    mutating func apply(to pose: Pose, deltaTime: Float) -> Pose {
        guard isActive else { return pose }
        var result = pose, most: Float = 0
        let fade = exp(-stiffness * deltaTime)
        for (i, bone) in Self.trunk.enumerated() {
            turns[i].settle(stiffness: stiffness, fade: fade, deltaTime: deltaTime)
            most = max(most, simd_length_squared(turns[i].value))
            result[bone] = simd_quatf(spin: turns[i].value) * pose[bone]
        }
        for side in Side.allCases {
            let n = side.rawValue
            for k in [n, n + 2] {
                limbs[k].settle(stiffness: stiffness, fade: fade, deltaTime: deltaTime)
                most = max(most, (limbs[k].value * limbs[k].value).max())
            }
            anatomy.set(side, anatomy.arm(side, pose).adding(limbs[n].value), &result)
            anatomy.set(side, anatomy.leg(side, pose).adding(limbs[n + 2].value), &result)
        }
        hips.settle(stiffness: stiffness, fade: fade, deltaTime: deltaTime)
        result.hips += hips.value
        if let (height, speed, _, gravity) = flight {
            let now = height + speed * deltaTime - gravity / 2 * deltaTime * deltaTime
            flight = (now, speed - gravity * deltaTime, now - pose.hips.y, gravity)
            result.hips.y = now
        }
        if most < 1e-6, simd_length_squared(hips.value) < 1e-3, flight == nil { isActive = false }
        return result
    }

    /// The body has touched the floor. What is left of the height fades like every other difference.
    mutating func land() {
        guard let flight else { return }
        (hips.value.y, hips.speed.y) = (flight.gap, 0)
        self.flight = nil
    }

    mutating func stop() { isActive = false }
}
