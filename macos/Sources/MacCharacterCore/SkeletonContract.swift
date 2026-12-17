import Foundation
import simd

/// Decodes `shared/skeleton_contract.json` and converts canonical SMPL-22
/// joint rotations (6D or quaternion) directly into Mushroom's Mixamo local
/// joint orientations (`simd_quatf`), eliminating all `.dae` animation clips.
public struct SkeletonContract: Codable, Sendable {
    public struct JointSpec: Codable, Sendable {
        public let index: Int
        public let smpl_name: String
        public let mixamo_name: String
        public let parent_index: Int
        public let bind_local_pos_cm: [Float]
        public let tpose_offset_m: [Float]
        public let bind_local_quat_xyzw: [Float]
        public let bind_parent_world_quat_xyzw: [Float]
        public let tpose_world_delta_quat_xyzw: [Float]
        public let tpose_parent_delta_quat_xyzw: [Float]
    }

    public let version: Int
    public let character: String
    public let source_dae: String
    public let unit_to_meters: Float
    public let standing_pelvis_height_m: Float
    public let character_height_m: Float
    public let fps_canonical: Int
    public let num_joints: Int
    public let joints: [JointSpec]

    public static func load(from url: URL) throws -> SkeletonContract {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SkeletonContract.self, from: data)
    }
}

public struct PreparedJointRetarget: Sendable {
    public let index: Int
    public let mixamoName: String
    public let l0: simd_quatf
    public let w0Parent: simd_quatf
    public let w0ParentInv: simd_quatf
    public let tJoint: simd_quatf
    public let tParentInv: simd_quatf
    public let bindLocalPosCM: SIMD3<Float>
}

public final class SkeletonRetargeter: Sendable {
    public let contract: SkeletonContract
    public let prepared: [PreparedJointRetarget]

    public init(contract: SkeletonContract) {
        self.contract = contract
        self.prepared = contract.joints.sorted(by: { $0.index < $1.index }).map { j in
            let l0 = Self.makeQuat(j.bind_local_quat_xyzw)
            let w0p = Self.makeQuat(j.bind_parent_world_quat_xyzw)
            let tj = Self.makeQuat(j.tpose_world_delta_quat_xyzw)
            let tp = Self.makeQuat(j.tpose_parent_delta_quat_xyzw)
            let pos = SIMD3<Float>(
                j.bind_local_pos_cm.count > 0 ? j.bind_local_pos_cm[0] : 0,
                j.bind_local_pos_cm.count > 1 ? j.bind_local_pos_cm[1] : 0,
                j.bind_local_pos_cm.count > 2 ? j.bind_local_pos_cm[2] : 0
            )
            return PreparedJointRetarget(
                index: j.index,
                mixamoName: j.mixamo_name,
                l0: l0,
                w0Parent: w0p,
                w0ParentInv: w0p.inverse,
                tJoint: tj,
                tParentInv: tp.inverse,
                bindLocalPosCM: pos
            )
        }
    }

    @inline(__always)
    private static func makeQuat(_ xyzw: [Float]) -> simd_quatf {
        guard xyzw.count == 4 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_normalize(simd_quatf(ix: xyzw[0], iy: xyzw[1], iz: xyzw[2], r: xyzw[3]))
    }

    /// Exact forward retargeting:
    ///   L_j = W0_p^-1 * (T_p^-1 * Q_j * T_j) * W0_p * L0_j
    /// Matches Python `smpl_local_to_mixamo_local` to float32 precision.
    @inline(__always)
    public func smplToMixamoLocal(jointIndex: Int, smplQuat q: simd_quatf) -> simd_quatf {
        let p = prepared[jointIndex]
        let worldDelta = p.tParentInv * q * p.tJoint
        let localDelta = p.w0ParentInv * worldDelta * p.w0Parent
        return simd_normalize(localDelta * p.l0)
    }

    /// Exact inverse: Mixamo local quaternion -> canonical SMPL-22 T-pose quaternion.
    @inline(__always)
    public func mixamoToSMPLLocal(jointIndex: Int, mixamoQuat l: simd_quatf) -> simd_quatf {
        let p = prepared[jointIndex]
        let localDelta = l * p.l0.inverse
        let worldDelta = p.w0Parent * localDelta * p.w0ParentInv
        return simd_normalize(p.tParentInv.inverse * worldDelta * p.tJoint.inverse)
    }

    /// Gram-Schmidt conversion of continuous 6D neural rotation output -> `simd_quatf`.
    public static func rot6DToQuat(
        _ a1: SIMD3<Float>,
        _ a2: SIMD3<Float>
    ) -> simd_quatf {
        let b1 = simd_normalize(a1)
        let b2 = simd_normalize(a2 - simd_dot(b1, a2) * b1)
        let b3 = simd_cross(b1, b2)
        let mat = simd_float3x3(columns: (b1, b2, b3))
        return simd_normalize(simd_quatf(mat))
    }
}
