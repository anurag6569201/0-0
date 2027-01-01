import simd

/// A recorded movement, as one pose for every thirtieth of a second.
nonisolated struct MotionClip: Sendable {
    static let rate: Float = 30
    let frames: [Pose]
    var duration: Float { Float(frames.count - 1) / Self.rate }

    /// The pose at a moment in seconds, for a body that faces along z. The hips are where the recording has them.
    func pose(at time: Float) -> Pose {
        let position = min(max(time * Self.rate, 0), Float(frames.count - 1)), index = min(Int(position), max(frames.count - 2, 0))
        guard frames.count > 1 else { return frames[0] }
        // A curve through the neighbours, because nothing that has weight changes its speed thirty times a second.
        let t = position - Float(index), a = frames[max(index - 1, 0)], b = frames[index], c = frames[index + 1], d = frames[min(index + 2, frames.count - 1)]
        guard t > 0 else { return b }
        let t2 = t * t, t3 = t2 * t, p = (-t3 + 2 * t2 - t) / 2, q = (3 * t3 - 5 * t2 + 2) / 2, r = (-3 * t3 + 4 * t2 + t) / 2, s = (t3 - t2) / 2
        var pose = Pose()
        pose.hips = a.hips * p + b.hips * q + c.hips * r + d.hips * s
        for i in 0..<Bone.count {
            let middle = b[i].vector
            func near(_ other: simd_quatf) -> simd_float4 { simd_dot(other.vector, middle) < 0 ? -other.vector : other.vector }
            pose[i] = simd_quatf(vector: simd_normalize(near(a[i]) * p + middle * q + near(c[i]) * r + near(d[i]) * s))
        }
        return pose
    }

    /// Goes round and round.
    func pose(looping time: Float) -> Pose {
        let turns = (time / duration).rounded(.down)
        return pose(at: time - turns * duration)
    }

    /// The same movement seen in a mirror.
    func mirrored(by rig: Rig) -> MotionClip { MotionClip(frames: frames.map(rig.mirrored)) }

    /// The same movement towards another side.
    func turned(by yaw: Float) -> MotionClip {
        guard yaw != 0 else { return self }
        let turn = simd_quatf(angle: yaw, axis: .up)
        return MotionClip(frames: frames.map { frame in
            var frame = frame
            frame[.hips] = turn * frame[.hips]
            frame.hips = turn.act(frame.hips)
            return frame
        })
    }
}
