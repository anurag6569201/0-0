import SceneKit
import simd

/// Reads the measurements of the characters and the recorded movements from the asset files.
nonisolated enum MotionLoader {
    /// The first character's skeleton and skin, in a scene of its own.
    static func character() -> SCNScene? {
        Bundle.main.resourceURL.flatMap { try? SCNScene(url: $0.appendingPathComponent(PetConfig.characterModel)) }
    }

    static func rig(for figure: Figure) -> Rig? {
        guard let scene = character(), let shape = SolidShape(figure),
              let skin = scene.rootNode.childNodes(passingTest: { node, _ in node.skinner != nil }).first?.skinner else { return nil }
        let body = figure.hasOwnBody ? FigureBody(figure) : nil
        if figure.hasOwnBody, body == nil { return nil }
        // Where a joint is at rest, before anything moves it.
        var rests = body?.rests ?? [:]
        if body == nil {
            for (bone, rest) in zip(skin.bones, skin.boneInverseBindTransforms ?? []) { bone.name.map { rests[$0] = simd_float4x4(rest.scnMatrix4Value) } }
        }
        func node(_ name: String) -> SCNNode? { scene.rootNode.childNode(withName: "mixamorig_\(name)", recursively: true) }
        let shifts = body?.shifts ?? [:]
        func offset(_ name: String) -> simd_float3 { (node(name)?.simdPosition ?? .zero) + (shifts["mixamorig_\(name)"] ?? .zero) }

        var places: [simd_float3] = [], turns: [simd_quatf] = []
        for bone in Bone.allCases {
            guard let rest = rests["mixamorig_\(bone.name)"]?.inverse else { return nil }
            places.append(simd_float3(rest.columns.3.x, rest.columns.3.y, rest.columns.3.z))
            turns.append(simd_normalize(simd_quatf(rest)))
        }
        func beyond(_ bone: Bone, _ step: simd_float3) -> simd_float3 { places[bone.rawValue] + turns[bone.rawValue].act(step) }
        return Rig(
            offsets: Bone.allCases.map { offset($0.name) }, rest: turns, places: places,
            toeTips: [beyond(.leftToe, offset("LeftToe_End")), beyond(.rightToe, offset("RightToe_End"))], crown: offset("HeadTop_End"),
            knuckles: ["Left", "Right"].map { offset("\($0)HandMiddle1") }, shape: shape, size: Float(figure.size)
        )
    }

    /// The recording in one file, for the joints that matter here.
    static func clip(_ file: String) -> MotionClip? {
        guard let scene = AnimationHelper.loadAnimationScene(from: file) else { return nil }
        var tracks: [Int: [simd_float4x4]] = [:]
        func visit(_ node: SCNNode) {
            let name = (node.name ?? "").replacingOccurrences(of: "mixamorig1_", with: "").replacingOccurrences(of: "mixamorig_", with: "")
            if let bone = Bone.allCases.first(where: { $0.name == name }), let key = node.animationKeys.first,
               let animation = node.animationPlayer(forKey: key)?.animation {
                tracks[bone.rawValue] = matrices(in: CAAnimation(scnAnimation: animation))
            }
            node.childNodes.forEach(visit)
        }
        visit(scene.rootNode)
        guard let count = tracks.values.map(\.count).max(), count > 0 else { return nil }
        return MotionClip(frames: (0..<count).map { frame in
            var pose = Pose()
            for (index, track) in tracks {
                let matrix = track[min(frame, track.count - 1)]
                pose[index] = simd_normalize(simd_quatf(simd_float3x3(columns: (
                    simd_normalize(matrix.columns.0.xyz), simd_normalize(matrix.columns.1.xyz), simd_normalize(matrix.columns.2.xyz)
                ))))
                if index == 0 { pose.hips = matrix.columns.3.xyz }
            }
            return pose
        })
    }

    /// How the fingers are bent at one moment of a recording.
    static func fingers(_ file: String, frame: Int) -> [String: simd_quatf] {
        guard let scene = AnimationHelper.loadAnimationScene(from: file) else { return [:] }
        var found: [String: simd_quatf] = [:]
        scene.rootNode.enumerateChildNodes { node, _ in
            let name = (node.name ?? "").replacingOccurrences(of: "mixamorig1_", with: "").replacingOccurrences(of: "mixamorig_", with: "")
            guard name.contains("Hand"), name.last?.isNumber == true, let key = node.animationKeys.first, let animation = node.animationPlayer(forKey: key)?.animation else { return }
            let track = matrices(in: CAAnimation(scnAnimation: animation))
            if !track.isEmpty { found[name] = simd_normalize(simd_quatf(track[min(frame, track.count - 1)])) }
        }
        return found
    }

    private static func matrices(in animation: CAAnimation) -> [simd_float4x4] {
        if let group = animation as? CAAnimationGroup { return group.animations?.lazy.map(matrices).first { !$0.isEmpty } ?? [] }
        guard let track = animation as? CAKeyframeAnimation else { return [] }
        return (track.values ?? []).compactMap { ($0 as? NSValue).map { simd_float4x4($0.scnMatrix4Value) } }
    }
}

nonisolated extension simd_float4 {
    var xyz: simd_float3 { simd_float3(x, y, z) }
}
