import SceneKit
import simd

/// Turns the head towards whatever the pet is watching, on top of what the animation does with it.
final class Gaze {
    private struct Bone {
        let node: SCNNode
        /// Which way is forward for this bone, in its own coordinates.
        let forward: simd_float3
        let share: Float
        let writer = BoneWriter()
    }

    private let neck: Bone
    private let head: Bone
    private var strength = Spring()
    private var yaw = Spring()
    private var pitch = Spring()

    /// Call while the character still stands in its original pose, facing the camera.
    init?(body: SCNNode) {
        func bone(_ name: String, share: Float) -> Bone? {
            guard let node = body.childNode(withName: name, recursively: true) else { return nil }
            return Bone(node: node, forward: simd_normalize(node.simdConvertVector(simd_float3(0, 0, 1), from: body)), share: share)
        }
        guard let neck = bone("mixamorig_Neck", share: 0.4), let head = bone("mixamorig_Head", share: 1) else { return nil }
        self.neck = neck
        self.head = head
    }

    /// Call once per frame, after the animation has been applied. With no `target` the head follows the
    /// animation again.
    func apply(target: CGPoint?, facing bodyYaw: CGFloat, deltaTime: CGFloat) {
        let eyes = head.node.presentation.simdWorldPosition
        if let target {
            // Things on screen are a little in front of the pet, so it does not look past them.
            let offset = simd_float3(Float(target.x), Float(target.y), 60) - eyes
            let side = atan2(CGFloat(offset.x), CGFloat(offset.z)) - bodyYaw
            let wantedYaw = min(max(atan2(sin(side), cos(side)), -1.15), 1.15)
            let wantedPitch = min(max(atan2(CGFloat(offset.y), CGFloat(hypot(offset.x, offset.z))), -0.6), 0.75)
            if strength.value < 0.02 {
                yaw = Spring(value: wantedYaw)
                pitch = Spring(value: wantedPitch)
            }
            yaw.settle(on: wantedYaw, stiffness: 11, deltaTime: deltaTime)
            pitch.settle(on: wantedPitch, stiffness: 11, deltaTime: deltaTime)
        }
        strength.settle(on: target == nil ? 0 : 0.85, stiffness: 8, deltaTime: deltaTime)
        guard strength.value > 0.01 else { return }

        let direction = simd_float3(
            Float(sin(bodyYaw + yaw.value) * cos(pitch.value)), Float(sin(pitch.value)), Float(cos(bodyYaw + yaw.value) * cos(pitch.value))
        )
        for bone in [neck, head] {
            let node = bone.node.presentation, now = node.simdWorldOrientation
            let turn = simd_quatf(from: simd_normalize(now.act(bone.forward)), to: direction)
            let part = simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), turn, bone.share * Float(strength.value))
            let parent = bone.node.parent?.presentation.simdWorldOrientation ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            bone.writer.write([(bone.node, parent.inverse * part * now)])
        }
    }
}
