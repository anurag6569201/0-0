import simd

/// What a blow does to a body that stays on its feet: the part that is hit gives way, the rest follows, and the muscles
/// pull everything back.
nonisolated struct Recoil: Sendable {
    enum Zone: Int, Codable, Sendable { case head, chest, belly, legs, guarded }

    /// The joints that give way, and how quickly each one comes back.
    private static let bones: [Bone] = [.spine, .spine1, .spine2, .neck, .head, .leftArm, .rightArm, .leftForeArm, .rightForeArm]
    private static let stiffness: [Float] = [120, 110, 105, 120, 130, 70, 70, 80, 80]
    private static let damping: [Float] = [15, 14, 13, 13, 13, 10, 10, 11, 11]
    private static let limits: [Float] = [0.3, 0.3, 0.34, 0.42, 0.5, 0.9, 0.9, 0.8, 0.8]

    private var turns = InlineArray<9, simd_float3>(repeating: .zero)
    private var speeds = InlineArray<9, simd_float3>(repeating: .zero)
    private var hips = simd_float3.zero
    private var hipSpeed = simd_float3.zero

    /// `way` is where the blow pushes, as seen from the body: backwards is below zero in z. `force` is about 1 for a hard
    /// punch and 2 for the hardest kick.
    mutating func hit(_ zone: Zone, way: simd_float3, force: Float) {
        // Turning about this axis moves the upper body along with the blow.
        let along = way.unit(or: -.ahead), tip = simd_cross(.up, along.flat.unit(or: -.ahead)), swing = along.x * 1.0
        func add(_ index: Int, _ turn: simd_float3) { speeds[index] += turn * force }
        switch zone {
        case .head:
            // The neck gives first, then the shoulders.
            add(4, tip * 13 + .up * swing * 9 + .ahead * -along.x * 5)
            add(3, tip * 9 + .up * swing * 5)
            add(2, tip * 3.4 + .up * swing * 3)
            add(1, tip * 1.8)
            add(0, tip * 1)
            hipSpeed += along * 46 * force
        case .chest:
            add(2, tip * 6.5 + .up * swing * 4)
            add(1, tip * 4)
            add(0, tip * 2)
            // The head stays behind for a moment.
            add(3, tip * -4)
            add(4, tip * -5)
            hipSpeed += along * 80 * force
        case .belly:
            // Folds over the blow, and the hips go back.
            add(0, tip * -5.5)
            add(1, tip * -5)
            add(2, tip * -4.5 + .up * swing * 3)
            add(3, tip * -2.5)
            add(4, tip * -2)
            hipSpeed += along * 150 * force + simd_float3(0, -52, 0) * force
        case .legs:
            add(0, tip * -2.4 + .ahead * along.x * 3)
            add(1, tip * -1.5)
            add(2, .ahead * along.x * 2.5)
            hipSpeed += along * 46 * force + simd_float3(0, -95, 0) * force
        case .guarded:
            add(2, tip * 3.4)
            add(1, tip * 2.2)
            add(4, tip * 2.5)
            hipSpeed += along * 62 * force
        }
        let isGuarded = zone == .guarded
        for (index, side) in [(5, Side.left), (6, .right)] {
            // Arms that are not braced fly up and out a little.
            add(index, tip * (isGuarded ? 3.5 : 4.5) + .ahead * side.sign * (isGuarded ? 0 : 3.4))
            add(index + 2, tip * (isGuarded ? -2.5 : 3))
        }
    }

    mutating func settle(deltaTime dt: Float) {
        // Small steps, because the springs are stiff.
        for _ in 0..<2 {
            let h = dt / 2
            for i in 0..<9 {
                speeds[i] += (turns[i] * -Self.stiffness[i] - speeds[i] * Self.damping[i]) * h
                turns[i] += speeds[i] * h
                let size = simd_length(turns[i]), most = Self.limits[i]
                if size > most {
                    turns[i] *= most / size
                    speeds[i] *= 0.6
                }
            }
            hipSpeed += (hips * -95 - hipSpeed * 14) * h
            hips = (hips + hipSpeed * h).limited(to: 16)
        }
    }

    var isStill: Bool {
        for i in 0..<9 where simd_length_squared(turns[i]) > 1e-5 || simd_length_squared(speeds[i]) > 1e-3 { return false }
        return simd_length_squared(hips) < 1e-2
    }

    /// Adds the recoil to a pose.
    func apply(to pose: Pose, rig: Rig) -> Pose {
        guard !isStill else { return pose }
        var pose = pose
        pose.hips += hips
        var body = Body(rig, pose)
        for (i, bone) in Self.bones.enumerated() {
            guard let parent = bone.parent else { continue }
            pose[bone] = simd_quatf(spin: body.turn(parent).inverse.act(turns[i])) * pose[bone]
            body.update(rig, pose, from: bone.rawValue)
        }
        return pose
    }
}
