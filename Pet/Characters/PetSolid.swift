import SceneKit
import simd

/// Gives the pet on the desktop a human body: joints that only go as far as joints go, and arms and legs that stay out of it.
///
/// SceneKit plays the recordings and mixes them, and what comes out is corrected here, as the last thing before a picture is drawn. What
/// was fine already stays exactly as it is. A foot that carries weight and a hand that holds on to something stay where they are.
final class PetSolid {
    private let bones: [SCNNode]
    private let rig: Rig
    private let anatomy: Anatomy
    private let solid: SolidBodies
    private let writer = BoneWriter()
    /// A finger of each hand, and how it is turned in an open hand and in a fist.
    private let fingers: [(node: SCNNode, open: simd_quatf, fist: simd_quatf)]
    private var grip = Spring()
    private var arms = (left: Calm<Anatomy.Arm>(), right: Calm<Anatomy.Arm>()), legs = (left: Calm<Anatomy.Leg>(), right: Calm<Anatomy.Leg>())

    /// `skeleton` is what all bones hang on. Measures the body when nobody has done that yet.
    init?(_ figure: Figure, skeleton: SCNNode) {
        guard let rig = MotionLoader.rig(for: figure), let anatomy = Anatomy.shared, let flesh = Flesh.of(figure, rig) else { return nil }
        bones = Bone.allCases.compactMap { skeleton.childNode(withName: "mixamorig_\($0.name)", recursively: true) }
        guard bones.count == Bone.count else { return nil }
        fingers = ["LeftHandMiddle2", "RightHandMiddle2"].compactMap { name in
            guard let node = skeleton.childNode(withName: "mixamorig_\(name)", recursively: true), let open = SkinModel.hands.open[name], let fist = SkinModel.hands.fist[name] else { return nil }
            return (node, open, fist)
        }
        (self.rig, self.anatomy) = (rig, anatomy)
        // Everything in centimetres of the first character. How big the pet is on the screen is somebody else's business.
        solid = SolidBodies([(flesh, rig)], anatomy: anatomy, sizes: [1])
        solid.isGentle = true
    }

    /// Forgets the last picture, for when the pet is put somewhere else.
    func reset() {
        solid.reset()
        arms.left.reset(); arms.right.reset()
        legs.left.reset(); legs.right.reset()
    }

    /// How the body is posed right now, with the hips where they are on the stage in centimetres.
    func pose(scale: Float) -> Pose? {
        var pose = Pose()
        for (i, node) in bones.enumerated() { pose[i] = node.presentation.simdOrientation }
        pose[.hips] = bones[0].presentation.simdWorldOrientation
        pose.hips = bones[0].presentation.simdWorldPosition / scale
        return pose.hips.x.isFinite && pose.hips.y.isFinite && pose[0].vector.w.isFinite ? pose : nil
    }

    /// Call once for every picture, when everything else has set the pose.
    ///
    /// `scale` is how many points a centimetre is. `isHolding` is true while the hands hold on to something that has a place of its own, and
    /// `floor` is the height of what the pet stands on, or nil in the air. `keepsFeet` leaves both feet alone, for the moment of a kick.
    func apply(scale: Float, isHolding: Bool, floor: Float?, keepsFeet: Bool, deltaTime: CGFloat) {
        guard scale > 0.01, deltaTime > 0, let before = pose(scale: scale) else { return }
        grip.settle(on: isHolding ? 1 : 0, stiffness: 22, deltaTime: deltaTime)
        var human = before
        anatomy.settle(&human)
        let dt = Float(deltaTime)
        if let arm = arms.left.follow(anatomy.arm(.left, human), deltaTime: dt) { anatomy.set(.left, arm, &human) }
        if let arm = arms.right.follow(anatomy.arm(.right, human), deltaTime: dt) { anatomy.set(.right, arm, &human) }
        if let leg = legs.left.follow(anatomy.leg(.left, human), deltaTime: dt) { anatomy.set(.left, leg, &human) }
        if let leg = legs.right.follow(anatomy.leg(.right, human), deltaTime: dt) { anatomy.set(.right, leg, &human) }
        // The hips hang on something else, so they stay as they are, and the back makes up for it.
        let tilt = before[.hips].inverse * human[.hips]
        human[.hips] = before[.hips]
        for bone in [Bone.spine, .leftUpLeg, .rightUpLeg] { human[bone] = tilt * human[bone] }
        var shown = SolidBodies.Shown(pose: human, place: .zero, turn: .still)
        shown.anchor = before
        shown.fists = (grip(0) > 0.5, grip(1) > 0.5)
        let hold = Float(min(max(grip.value, 0), 1)), body = Body(rig, before)
        for side in Side.allCases {
            shown.firm[side.rawValue] = hold
            let high = floor.map { body.place(side.toe).y - rig.ballHeight(side) - $0 / scale } ?? 100
            shown.firm[2 + side.rawValue] = keepsFeet ? 1 : 1 - Ease.ramp(high, 6, 11)
        }
        var all = [shown]
        solid.settle(&all, deltaTime: Float(deltaTime))
        var after = all[0].pose
        if let floor {
            // Whatever a leg had to make room for, it does not go into the floor for it.
            var legs = Body(rig, after)
            func low(_ body: Body, _ side: Side) -> Float { min(body.place(rig.soles[side.rawValue * 2]).y, body.place(rig.soles[side.rawValue * 2 + 1]).y) - floor / scale }
            for side in Side.allCases {
                let sunk = min(low(body, side), 0) - low(legs, side)
                if sunk > 0.1 { Adjust.moveFoot(side, by: simd_float3(0, sunk, 0), &after, &legs, rig) }
            }
        }
        // Only what has really changed, so that SceneKit keeps the rest to itself.
        writer.write(bones.indices.dropFirst().compactMap { i in
            abs(simd_dot(after[i].vector, before[i].vector)) < 0.9999995 ? (bones[i], after[i]) : nil
        })
    }

    /// How far a hand is closed: 0 is open and 1 a fist.
    func grip(_ hand: Int) -> Float {
        guard fingers.count == 2 else { return 0 }
        let finger = fingers[hand], now = finger.node.presentation.simdOrientation, open = (now * finger.open.inverse).spin.size, fist = (now * finger.fist.inverse).spin.size
        return open / max(open + fist, 1e-3)
    }
}

private extension simd_float3 { var size: Float { simd_length(self) } }
