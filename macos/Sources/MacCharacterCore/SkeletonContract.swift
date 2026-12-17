import Foundation
import simd

/// Decodes any calibrated `skeleton_contract.json` (Mixamo, Ready Player Me, VRM, USDZ/GLB)
/// and converts canonical SMPL-22 joint rotations (6D or quaternion) directly into the
/// avatar's local joint orientations (`simd_quatf`), eliminating all `.dae` animation clips.
public struct SkeletonContract: Codable, Sendable {
    public struct JointSpec: Codable, Sendable {
        public let index: Int
        public let smpl_name: String
        /// Bone/node name in the target rig (decoded from `"mixamo_name"`, `"bone_name"`, or `"node_name"`).
        public let mixamo_name: String
        public let parent_index: Int
        public let bind_local_pos_cm: [Float]
        public let tpose_offset_m: [Float]
        public let bind_local_quat_xyzw: [Float]
        public let bind_parent_world_quat_xyzw: [Float]
        public let tpose_world_delta_quat_xyzw: [Float]
        public let tpose_parent_delta_quat_xyzw: [Float]

        /// Rig-agnostic alias for `mixamo_name`.
        public var boneName: String { mixamo_name }

        private enum CodingKeys: String, CodingKey {
            case index
            case smpl_name
            case mixamo_name
            case bone_name
            case node_name
            case parent_index
            case bind_local_pos_cm
            case tpose_offset_m
            case bind_local_quat_xyzw
            case bind_parent_world_quat_xyzw
            case tpose_world_delta_quat_xyzw
            case tpose_parent_delta_quat_xyzw
        }

        public init(
            index: Int,
            smpl_name: String,
            mixamo_name: String,
            parent_index: Int,
            bind_local_pos_cm: [Float],
            tpose_offset_m: [Float],
            bind_local_quat_xyzw: [Float],
            bind_parent_world_quat_xyzw: [Float],
            tpose_world_delta_quat_xyzw: [Float],
            tpose_parent_delta_quat_xyzw: [Float]
        ) {
            self.index = index
            self.smpl_name = smpl_name
            self.mixamo_name = mixamo_name
            self.parent_index = parent_index
            self.bind_local_pos_cm = bind_local_pos_cm
            self.tpose_offset_m = tpose_offset_m
            self.bind_local_quat_xyzw = bind_local_quat_xyzw
            self.bind_parent_world_quat_xyzw = bind_parent_world_quat_xyzw
            self.tpose_world_delta_quat_xyzw = tpose_world_delta_quat_xyzw
            self.tpose_parent_delta_quat_xyzw = tpose_parent_delta_quat_xyzw
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.index = try c.decode(Int.self, forKey: .index)
            self.smpl_name = try c.decode(String.self, forKey: .smpl_name)
            if let name = try c.decodeIfPresent(String.self, forKey: .mixamo_name) {
                self.mixamo_name = name
            } else if let name = try c.decodeIfPresent(String.self, forKey: .bone_name) {
                self.mixamo_name = name
            } else {
                self.mixamo_name = try c.decode(String.self, forKey: .node_name)
            }
            self.parent_index = try c.decode(Int.self, forKey: .parent_index)
            self.bind_local_pos_cm = try c.decodeIfPresent([Float].self, forKey: .bind_local_pos_cm) ?? [0, 0, 0]
            self.tpose_offset_m = try c.decodeIfPresent([Float].self, forKey: .tpose_offset_m) ?? [0, 0, 0]
            self.bind_local_quat_xyzw = try c.decode([Float].self, forKey: .bind_local_quat_xyzw)
            self.bind_parent_world_quat_xyzw = try c.decode([Float].self, forKey: .bind_parent_world_quat_xyzw)
            self.tpose_world_delta_quat_xyzw = try c.decode([Float].self, forKey: .tpose_world_delta_quat_xyzw)
            self.tpose_parent_delta_quat_xyzw = try c.decode([Float].self, forKey: .tpose_parent_delta_quat_xyzw)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(index, forKey: .index)
            try c.encode(smpl_name, forKey: .smpl_name)
            try c.encode(mixamo_name, forKey: .mixamo_name)
            try c.encode(parent_index, forKey: .parent_index)
            try c.encode(bind_local_pos_cm, forKey: .bind_local_pos_cm)
            try c.encode(tpose_offset_m, forKey: .tpose_offset_m)
            try c.encode(bind_local_quat_xyzw, forKey: .bind_local_quat_xyzw)
            try c.encode(bind_parent_world_quat_xyzw, forKey: .bind_parent_world_quat_xyzw)
            try c.encode(tpose_world_delta_quat_xyzw, forKey: .tpose_world_delta_quat_xyzw)
            try c.encode(tpose_parent_delta_quat_xyzw, forKey: .tpose_parent_delta_quat_xyzw)
        }
    }

    public let version: Int
    public let character: String
    public let source_dae: String
    public let source_model: String?
    public let unit_to_meters: Float
    public let standing_pelvis_height_m: Float
    public let character_height_m: Float
    public let fps_canonical: Int
    public let num_joints: Int
    public let joints: [JointSpec]

    // Optional rig-agnostic avatar extensions (all nil for legacy Mushroom contract)
    public let preserve_pbr_materials: Bool?
    public let neck_bone_name: String?
    public let head_bone_name: String?
    public let foot_sole_bone_names: [String]?
    /// Optional explicit map from canonical key (e.g. `"LeftHandIndex1"`) -> rig bone name.
    public let finger_bones: [String: String]?
    /// Optional local curl axis `[x, y, z]` (defaults to `[1, 0, 0]`).
    public let finger_curl_axis: [Float]?
    /// Optional local splay axis `[x, y, z]` (defaults to `[0, 0, 1]`).
    public let finger_splay_axis: [Float]?
    /// Optional left/right curl & splay axis signs (defaults: leftCurl=+1, rightCurl=+1, leftSplay=+1, rightSplay=-1).
    public let finger_left_curl_sign: Float?
    public let finger_right_curl_sign: Float?
    public let finger_left_splay_sign: Float?
    public let finger_right_splay_sign: Float?

    /// Preferred relative model asset path (`source_model` if present, else `source_dae`).
    public var resolvedSourceModelPath: String {
        if let m = source_model, !m.isEmpty { return m }
        return source_dae
    }

    /// Resolved neck bone name (explicit override or SMPL joint index 12).
    public var resolvedNeckBoneName: String? {
        if let explicit = neck_bone_name, !explicit.isEmpty { return explicit }
        return joints.first(where: { $0.index == 12 })?.boneName
    }

    /// Resolved head bone name (explicit override or SMPL joint index 15).
    public var resolvedHeadBoneName: String? {
        if let explicit = head_bone_name, !explicit.isEmpty { return explicit }
        return joints.first(where: { $0.index == 15 })?.boneName
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case character
        case source_dae
        case source_model
        case unit_to_meters
        case standing_pelvis_height_m
        case character_height_m
        case fps_canonical
        case num_joints
        case joints
        case preserve_pbr_materials
        case neck_bone_name
        case head_bone_name
        case foot_sole_bone_names
        case sole_bones
        case finger_bones
        case finger_curl_axis
        case finger_splay_axis
        case finger_left_curl_sign
        case finger_right_curl_sign
        case finger_left_splay_sign
        case finger_right_splay_sign
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.character = try c.decodeIfPresent(String.self, forKey: .character) ?? "avatar"
        let srcModel = try c.decodeIfPresent(String.self, forKey: .source_model)
        let srcDAE = try c.decodeIfPresent(String.self, forKey: .source_dae)
        self.source_model = srcModel
        self.source_dae = srcDAE ?? srcModel ?? ""
        self.unit_to_meters = try c.decodeIfPresent(Float.self, forKey: .unit_to_meters) ?? 1.0
        self.standing_pelvis_height_m = try c.decodeIfPresent(Float.self, forKey: .standing_pelvis_height_m) ?? 0.95
        self.character_height_m = try c.decodeIfPresent(Float.self, forKey: .character_height_m) ?? 1.65
        self.fps_canonical = try c.decodeIfPresent(Int.self, forKey: .fps_canonical) ?? 30
        self.joints = try c.decode([JointSpec].self, forKey: .joints)
        self.num_joints = try c.decodeIfPresent(Int.self, forKey: .num_joints) ?? self.joints.count
        self.preserve_pbr_materials = try c.decodeIfPresent(Bool.self, forKey: .preserve_pbr_materials)
        self.neck_bone_name = try c.decodeIfPresent(String.self, forKey: .neck_bone_name)
        self.head_bone_name = try c.decodeIfPresent(String.self, forKey: .head_bone_name)
        let explicitFootSoles = try c.decodeIfPresent([String].self, forKey: .foot_sole_bone_names)
        let altSoleBones = try c.decodeIfPresent([String].self, forKey: .sole_bones)
        self.foot_sole_bone_names = explicitFootSoles ?? altSoleBones
        self.finger_bones = try c.decodeIfPresent([String: String].self, forKey: .finger_bones)
        self.finger_curl_axis = try c.decodeIfPresent([Float].self, forKey: .finger_curl_axis)
        self.finger_splay_axis = try c.decodeIfPresent([Float].self, forKey: .finger_splay_axis)
        self.finger_left_curl_sign = try c.decodeIfPresent(Float.self, forKey: .finger_left_curl_sign)
        self.finger_right_curl_sign = try c.decodeIfPresent(Float.self, forKey: .finger_right_curl_sign)
        self.finger_left_splay_sign = try c.decodeIfPresent(Float.self, forKey: .finger_left_splay_sign)
        self.finger_right_splay_sign = try c.decodeIfPresent(Float.self, forKey: .finger_right_splay_sign)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(character, forKey: .character)
        try c.encode(source_dae, forKey: .source_dae)
        try c.encodeIfPresent(source_model, forKey: .source_model)
        try c.encode(unit_to_meters, forKey: .unit_to_meters)
        try c.encode(standing_pelvis_height_m, forKey: .standing_pelvis_height_m)
        try c.encode(character_height_m, forKey: .character_height_m)
        try c.encode(fps_canonical, forKey: .fps_canonical)
        try c.encode(num_joints, forKey: .num_joints)
        try c.encode(joints, forKey: .joints)
        try c.encodeIfPresent(preserve_pbr_materials, forKey: .preserve_pbr_materials)
        try c.encodeIfPresent(neck_bone_name, forKey: .neck_bone_name)
        try c.encodeIfPresent(head_bone_name, forKey: .head_bone_name)
        try c.encodeIfPresent(foot_sole_bone_names, forKey: .foot_sole_bone_names)
        try c.encodeIfPresent(finger_bones, forKey: .finger_bones)
        try c.encodeIfPresent(finger_curl_axis, forKey: .finger_curl_axis)
        try c.encodeIfPresent(finger_splay_axis, forKey: .finger_splay_axis)
        try c.encodeIfPresent(finger_left_curl_sign, forKey: .finger_left_curl_sign)
        try c.encodeIfPresent(finger_right_curl_sign, forKey: .finger_right_curl_sign)
        try c.encodeIfPresent(finger_left_splay_sign, forKey: .finger_left_splay_sign)
        try c.encodeIfPresent(finger_right_splay_sign, forKey: .finger_right_splay_sign)
    }

    public static func load(from url: URL) throws -> SkeletonContract {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(SkeletonContract.self, from: data)
    }
}

public struct PreparedJointRetarget: Sendable {
    public let index: Int
    public let mixamoName: String
    public var boneName: String { mixamoName }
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

    /// Exact inverse: target rig local quaternion -> canonical SMPL-22 T-pose quaternion.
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
