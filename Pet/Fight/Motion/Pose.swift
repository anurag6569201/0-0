import simd

/// How a body is held: a turn for every joint, as seen from the one before it, and the place of the hips.
///
/// Poses belong to a body that faces along z, with y up and its left along x. Everything is in centimetres, at the size
/// of the first character.
nonisolated struct Pose: Sendable {
    private var turns: InlineArray<22, simd_quatf>
    var hips: simd_float3

    init() {
        turns = InlineArray(repeating: .still)
        hips = simd_float3(0, 90, 0)
    }

    subscript(bone: Bone) -> simd_quatf {
        get { turns[bone.rawValue] }
        set { turns[bone.rawValue] = newValue }
    }

    subscript(index: Int) -> simd_quatf {
        get { turns[index] }
        set { turns[index] = newValue }
    }

    /// Part of the way from this pose to another one.
    func mixed(with other: Pose, _ share: Float) -> Pose {
        guard share > 0 else { return self }
        guard share < 1 else { return other }
        var result = self
        for i in 0..<Bone.count { result.turns[i] = turns[i].toward(other.turns[i], share) }
        result.hips = simd_mix(hips, other.hips, simd_float3(repeating: share))
        return result
    }

    /// Takes over some joints of another pose.
    func mixed(with other: Pose, _ share: Float, only bones: [Bone]) -> Pose {
        guard share > 0 else { return self }
        var result = self
        for bone in bones { result[bone] = self[bone].toward(other[bone], share) }
        return result
    }
}

nonisolated extension simd_quatf {
    static let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)

    /// A quick blend that always takes the short way round.
    func toward(_ other: simd_quatf, _ share: Float) -> simd_quatf {
        let b = simd_dot(vector, other.vector) < 0 ? -other.vector : other.vector
        return simd_quatf(vector: simd_normalize(vector + (b - vector) * share))
    }

    /// The turn as an axis whose length is the angle.
    var spin: simd_float3 {
        let v = vector.w < 0 ? -vector : vector, axis = simd_float3(v.x, v.y, v.z), sine = simd_length(axis)
        guard sine > 1e-5 else { return axis * 2 }
        return axis / sine * (2 * atan2(sine, v.w))
    }

    init(spin: simd_float3) {
        let angle = simd_length(spin)
        self = angle > 1e-5 ? simd_quatf(angle: angle, axis: spin / angle) : simd_quatf(vector: simd_normalize(simd_float4(spin / 2, 1)))
    }

    /// The same turn as seen in a mirror that swaps left and right.
    var mirrored: simd_quatf { simd_quatf(vector: simd_float4(vector.x, -vector.y, -vector.z, vector.w)) }

    /// Turns about the upright axis, then up or down, then sideways. All in radians.
    init(yaw: Float, pitch: Float = 0, roll: Float = 0) {
        self = simd_quatf(angle: yaw, axis: simd_float3(0, 1, 0)) * simd_quatf(angle: pitch, axis: simd_float3(1, 0, 0))
            * simd_quatf(angle: roll, axis: simd_float3(0, 0, 1))
    }

    /// Which way something that faced along z is turned, around the upright axis.
    var heading: Float {
        let front = act(simd_float3(0, 0, 1))
        return atan2(front.x, front.z)
    }
}

nonisolated extension simd_float3 {
    static let up = simd_float3(0, 1, 0)
    static let ahead = simd_float3(0, 0, 1)

    var mirrored: simd_float3 { simd_float3(-x, y, z) }
    var flat: simd_float3 { simd_float3(x, 0, z) }

    func unit(or fallback: simd_float3) -> simd_float3 {
        let length = simd_length(self)
        return length > 1e-4 ? self / length : fallback
    }

    /// No longer than `most`.
    func limited(to most: Float) -> simd_float3 {
        let length = simd_length(self)
        return length > most ? self * (most / length) : self
    }
}

nonisolated enum Ease {
    static func clamp(_ x: Float) -> Float { min(max(x, 0), 1) }
    /// Starts and ends gently.
    static func soft(_ x: Float) -> Float { let t = clamp(x); return t * t * (3 - 2 * t) }
    /// The way a hand gets from one place to another: no jolt at either end.
    static func reach(_ x: Float) -> Float { let t = clamp(x); return t * t * t * (t * (t * 6 - 15) + 10) }
    /// 0 before `a`, 1 after `b`.
    static func ramp(_ x: Float, _ a: Float, _ b: Float) -> Float { b > a ? soft((x - a) / (b - a)) : (x >= b ? 1 : 0) }
    /// The shortest way from one angle to another.
    static func wrap(_ angle: Float) -> Float { atan2(sin(angle), cos(angle)) }
}
