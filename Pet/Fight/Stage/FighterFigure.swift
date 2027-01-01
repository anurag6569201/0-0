import AppKit
import SceneKit
import simd

/// One character on stage, with a skeleton, a skin and clothes of its own, so that two can be there at once.
nonisolated final class FighterFigure: @unchecked Sendable {
    let figure: Figure
    let rig: Rig
    let root = SCNNode()
    let material = SCNMaterial()
    private var bones: [SCNNode] = []
    private let strands: Strands?
    private var fingers: [(node: SCNNode, open: simd_quatf, fist: simd_quatf, side: Side)] = []
    private var grips: (left: Float, right: Float) = (-1, -1)
    /// Two hands seen in recordings: one relaxed, one clenched.
    private static let hands = (
        open: MotionLoader.fingers("dance/Capoeira Pack/bencao.dae", frame: 0), fist: MotionLoader.fingers("kick/flying-kick.dae", frame: 14)
    )

    init?(_ figure: Figure, outfit: Outfit) {
        guard let rig = MotionLoader.rig(for: figure), let scene = MotionLoader.character(),
              let skin = scene.rootNode.childNodes(passingTest: { node, _ in node.skinner != nil }).first else { return nil }
        self.figure = figure
        self.rig = rig
        scene.rootNode.enumerateChildNodes { node, _ in node.removeAllAnimations() }
        for child in scene.rootNode.childNodes { root.addChildNode(child) }

        Self.dress(material, as: figure, in: outfit)
        let cast = Cast(first: skin)
        if figure.hasOwnBody {
            guard let body = FigureBody(figure), cast.add(body, as: figure, material: material) else { return nil }
        } else {
            skin.geometry?.materials = [material]
            skin.castsShadow = true
        }
        cast.show(figure)
        strands = cast.strands
        // The first character's own skin would only be carried along unseen.
        if figure.hasOwnBody { skin.removeFromParentNode() }
        for bone in Bone.allCases {
            guard let node = root.childNode(withName: "mixamorig_\(bone.name)", recursively: true) else { return nil }
            bones.append(node)
        }
        for (name, open) in Self.hands.open {
            guard let fist = Self.hands.fist[name], let node = root.childNode(withName: "mixamorig_\(name)", recursively: true) else { continue }
            fingers.append((node, open, fist, name.hasPrefix("Left") ? .left : .right))
        }
    }

    private static func dress(_ material: SCNMaterial, as figure: Figure, in outfit: Outfit) {
        func image(_ name: String) -> Any? { figure.file(name).flatMap { NSImage(contentsOf: $0) } }
        material.lightingModel = .physicallyBased
        material.diffuse.contents = OutfitPainter.shared.paint(outfit, on: figure) ?? image(figure.diffuseFile)
        material.diffuse.mipFilter = .linear
        material.normal.contents = image(figure.hasOwnBody ? "normal.png" : PetConfig.normalTexture)
        material.normal.intensity = 0.8
        material.roughness.contents = image(PetConfig.roughnessTexture) ?? NSNumber(value: 0.74)
        material.metalness.contents = NSNumber(value: 0)
        material.blendMode = .replace
        material.isDoubleSided = true
        material.shaderModifiers = [.surface: wearing]
        material.setValue(Float(0), forKey: "wear")
    }

    /// Scuffs and dust that gather on the clothes as a fight goes on. They sit on the texture, so they move with the body.
    private static let wearing = """
    #pragma arguments
    float wear;
    #pragma declaration
    static float scuff(float2 p) {
        float2 i = floor(p), f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float4 h = fract(sin(float4(dot(i, float2(127.1, 311.7)), dot(i + float2(1, 0), float2(127.1, 311.7)), dot(i + float2(0, 1), float2(127.1, 311.7)), dot(i + float2(1, 1), float2(127.1, 311.7)))) * 43758.5453);
        return mix(mix(h.x, h.y, f.x), mix(h.z, h.w, f.x), f.y);
    }
    #pragma body
    // What is not worn is not there.
    if (_surface.diffuse.a < 0.35) { discard_fragment(); }
    _surface.diffuse.a = 1.0;
    if (wear > 0.01) {
        float2 at = _surface.diffuseTexcoord;
        // Wide and soft, with a fine grain: rubbed in, and not painted on.
        float smear = scuff(at * 11.0) * 0.5 + scuff(at * 29.0) * 0.28 + scuff(at * 83.0) * 0.14 + scuff(at * 260.0) * 0.08;
        float amount = smoothstep(0.66 - wear * 0.24, 1.0 - wear * 0.18, smear) * (0.35 + 0.65 * wear);
        float3 cloth = _surface.diffuse.rgb, dust = float3(0.27, 0.235, 0.2);
        // On dark cloth it is a haze, on light cloth a stain.
        float light = dot(cloth, float3(0.3, 0.59, 0.11));
        cloth = mix(cloth, float3(light), 0.16 * wear) * (1.0 - 0.1 * wear);
        _surface.diffuse.rgb = mix(cloth, dust, amount * mix(0.3, 0.62, smoothstep(0.08, 0.45, light)));
        _surface.roughness = mix(_surface.roughness, 0.95, amount * 0.8);
    }
    """

    private var wear: Float = 0
    /// 0 is fresh from the wardrobe, 1 is the end of a hard fight.
    func setWear(_ amount: Float) {
        guard abs(amount - wear) > 0.004 else { return }
        wear = amount
        material.setValue(amount, forKey: "wear")
    }

    /// The joint itself, to hang something on.
    func node(of bone: Bone) -> SCNNode? { bones.indices.contains(bone.rawValue) ? bones[bone.rawValue] : nil }

    /// Takes on a pose. `facing` is 1 to the right and -1 to the left, which is the same body seen in a mirror. `deltaTime` are the
    /// seconds since the last one, for what is loose. Without them it just hangs.
    func show(_ pose: Pose, at place: simd_float3, facing: Float, yaw: Float = 0, grips: (left: Float, right: Float) = (1, 1), pointsPerCentimetre scale: Float, deltaTime: Float? = nil) {
        let pose = facing > 0 ? pose : rig.mirrored(pose)
        root.simdPosition = place * scale
        root.simdOrientation = simd_quatf(angle: facing * (.pi / 2 + yaw), axis: .up)
        root.simdScale = simd_float3(repeating: scale * rig.size)
        for (index, node) in bones.enumerated() { node.simdOrientation = pose[index] }
        bones[0].simdPosition = pose.hips
        // In the mirror the left hand is the right one.
        close(facing > 0 ? grips : (grips.right, grips.left))
        strands?.sway(deltaTime: deltaTime, floor: 0)
    }

    private func close(_ wanted: (left: Float, right: Float)) {
        guard abs(wanted.left - grips.left) > 0.01 || abs(wanted.right - grips.right) > 0.01 else { return }
        grips = wanted
        for finger in fingers { finger.node.simdOrientation = finger.open.toward(finger.fist, finger.side == .left ? wanted.left : wanted.right) }
    }
}
