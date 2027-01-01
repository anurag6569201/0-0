import simd

/// Turns a head to the app that would be taken right now. Time is slow then, but eyes are quick, so this goes by the time of whoever watches.
///
/// It is only for the eye. The fight itself knows nothing of it.
nonisolated struct HeadTurn: Sendable {
    /// To the left and down, in radians, on top of what the head does anyway.
    private var now = simd_float2.zero

    /// `spot` is where to look, on the stage. Nil looks ahead again.
    mutating func apply(to picture: inout FighterPicture, rig: Rig, anatomy: Anatomy, spot: simd_float3?, deltaTime: Float) {
        var goal = simd_float2.zero
        let body = Body(rig, picture.pose)
        if let spot {
            let yaw = simd_quatf(angle: picture.yaw, axis: .up), head = yaw.act(body.place(.head)) * rig.size
            let way = spot - picture.place - simd_float3(picture.facing * head.z, head.y, -head.x), there = yaw.inverse.act(simd_float3(-way.z, way.y, picture.facing * way.x))
            let front = (body.turn(.head) * rig.rest[Bone.head.rawValue].inverse).act(.ahead)
            goal.x = min(max(Ease.wrap(atan2(there.x, there.z) - atan2(front.x, front.z)), -1.05), 1.05)
            goal.y = min(max(asin(simd_clamp(front.y, -1, 1)) - atan2(there.y, simd_length(there.flat)), -0.45), 0.5)
        }
        now += (goal - now) * (1 - exp(-deltaTime * 9))
        guard simd_length(now) > 0.004 else { return }
        // Half of it in the neck, and the rest in the head.
        var turns = body
        for bone in [Bone.neck, .head] {
            guard let parent = bone.parent else { continue }
            let half = simd_quatf(yaw: now.x / 2), side = half.act(simd_float3(1, 0, 0)), turn = simd_quatf(angle: now.y / 2, axis: side) * half
            picture.pose[bone] = simd_normalize(turns.turn(parent).inverse * turn * turns.turn(bone))
            turns = Body(rig, picture.pose)
        }
        anatomy.settle(&picture.pose)
    }
}
