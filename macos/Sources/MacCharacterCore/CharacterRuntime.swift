import Foundation
import SceneKit
import simd

/// Live 60 Hz runtime driving Mushroom's 22 `mixamorig_*` bones directly from
/// canonical SMPL-22 `PoseFrame`s — zero `.dae` animation clips, zero `PetAnimationMixer`.
/// Thread-safe: `enqueuePlan` can be called from the Main thread while `update(deltaTime:)`
/// runs on SceneKit's `CVDisplayLink` render thread without blocking the UI.
public final class CharacterRuntime: @unchecked Sendable {
    public let scene: SCNScene
    public let characterRoot: SCNNode
    public let retargeter: SkeletonRetargeter
    public let windowWorld: WindowWorldModel
    public let planner: HoloVisionPlanner
    public var motor: MotorBackend

    /// Resolved 22 `SCNNode` references indexed by SMPL joint index [0..21].
    public private(set) var jointNodes: [SCNNode?] = []
    public private(set) var boundJointCount: Int = 0

    private let lock = NSLock()

    private struct ActiveBeat {
        let beat: MotorBeatPlan
        let anchor: AnchoredScreenTarget?
        var elapsed: Float = 0
    }

    private var beatQueue: [ActiveBeat] = []
    private var currentBeat: ActiveBeat?
    private var lastWindowRefreshTime: CFAbsoluteTime = 0

    public init(
        daeURL: URL,
        contractURL: URL,
        motor: MotorBackend? = nil,
        planner: HoloVisionPlanner = HoloVisionPlanner()
    ) throws {
        let contract = try SkeletonContract.load(from: contractURL)
        self.retargeter = SkeletonRetargeter(contract: contract)
        self.windowWorld = WindowWorldModel()
        self.planner = planner
        self.motor = motor ?? ProceduralSMPLBackend(pelvisHeight: contract.standing_pelvis_height_m)

        guard let loadedScene = try? SCNScene(url: daeURL, options: nil) else {
            throw NSError(domain: "CharacterRuntime", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Failed to load character DAE at \(daeURL.path)"
            ])
        }
        self.scene = loadedScene
        self.characterRoot = SCNNode()
        self.characterRoot.name = "MushroomRoot"

        for child in loadedScene.rootNode.childNodes {
            child.removeFromParentNode()
            self.characterRoot.addChildNode(child)
        }
        let scale = contract.unit_to_meters // 0.01 (cm -> m)
        self.characterRoot.scale = SCNVector3(scale, scale, scale)
        loadedScene.rootNode.addChildNode(self.characterRoot)

        loadedScene.rootNode.removeAllAnimations()
        var resolved: [SCNNode?] = []
        var count = 0
        for spec in retargeter.prepared {
            let node = characterRoot.childNode(withName: spec.mixamoName, recursively: true)
            node?.removeAllAnimations()
            if node != nil { count += 1 }
            resolved.append(node)
        }
        self.jointNodes = resolved
        self.boundJointCount = count

        Self.installLightingAndCamera(on: loadedScene)
    }

    /// Enqueues a multi-beat plan (either from Holo3.1-4B, direct fast path, or the command bar).
    public func enqueuePlan(_ plan: CharacterMotorPlan) {
        lock.lock()
        defer { lock.unlock() }
        windowWorld.refreshWindows()
        beatQueue = plan.beats.map { beat in
            let anchor: AnchoredScreenTarget?
            if let xy = beat.target_norm_xy, xy.count == 2 {
                anchor = windowWorld.anchorHoloPoint(SIMD2<Float>(xy[0], xy[1]))
            } else if let bbox = beat.target_bbox_norm, bbox.count == 4 {
                let cx = (bbox[0] + bbox[2]) * 0.5
                let cy = bbox[1]
                anchor = windowWorld.anchorHoloPoint(SIMD2<Float>(cx, cy))
            } else {
                anchor = nil
            }
            return ActiveBeat(beat: beat, anchor: anchor)
        }
        currentBeat = nil
        advanceBeatLocked()
    }

    /// Advances the motor model and applies all 22 SceneKit joint orientations (safe on render thread).
    @discardableResult
    public func update(deltaTime dt: Float) -> PoseFrame {
        lock.lock()
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastWindowRefreshTime >= 0.25 {
            lastWindowRefreshTime = now
            windowWorld.refreshWindows()
        }
        updateActiveGoalLocked(dt: dt)
        let pose = motor.step(deltaTime: dt)
        lock.unlock()

        applyPoseToScene(pose)
        return pose
    }

    private func updateActiveGoalLocked(dt: Float) {
        if currentBeat == nil {
            advanceBeatLocked()
        }
        guard var active = currentBeat else { return }
        active.elapsed += dt
        let maxDur = active.beat.duration_sec ?? 8.0
        if active.elapsed >= maxDur && !beatQueue.isEmpty {
            currentBeat = nil
            advanceBeatLocked()
            return
        }
        currentBeat = active
    }

    private func advanceBeatLocked() {
        guard !beatQueue.isEmpty else { return }
        let next = beatQueue.removeFirst()
        currentBeat = next
        let targetWorld = next.anchor.map { windowWorld.resolveTargetWorldMeters($0) }
        motor.setGoal(MotorGoal(
            motionPrompt: next.beat.motion_prompt,
            style: next.beat.style ?? "neutral",
            targetWorldMeters: targetWorld,
            surfaceMode: next.beat.surface_mode,
            jointConstraints: next.beat.joint_constraints ?? []
        ))
    }

    /// Directly drives all 22 `mixamorig_*` bone quaternions + root position — zero clip blending!
    public func applyPoseToScene(_ pose: PoseFrame) {
        characterRoot.simdPosition = SIMD3<Float>(
            pose.rootPositionMeters.x,
            pose.rootPositionMeters.y - retargeter.contract.standing_pelvis_height_m,
            pose.rootPositionMeters.z
        )

        let count = min(jointNodes.count, pose.smplQuaternions.count)
        for i in 0..<count {
            guard let node = jointNodes[i] else { continue }
            let localQuat = retargeter.smplToMixamoLocal(jointIndex: i, smplQuat: pose.smplQuaternions[i])
            node.simdOrientation = localQuat
        }

        if let cam = scene.rootNode.childNode(withName: "MainCamera", recursively: true) {
            let targetCam = SIMD3<Float>(
                characterRoot.simdPosition.x,
                max(0.9, characterRoot.simdPosition.y + 0.95),
                characterRoot.simdPosition.z + 4.2
            )
            cam.simdPosition = simd_mix(cam.simdPosition, targetCam, SIMD3<Float>(repeating: 0.08))
            cam.look(at: SCNVector3(
                characterRoot.simdPosition.x,
                characterRoot.simdPosition.y + 0.8,
                characterRoot.simdPosition.z
            ))
        }
    }

    private static func installLightingAndCamera(on scene: SCNScene) {
        let camNode = SCNNode()
        camNode.name = "MainCamera"
        let cam = SCNCamera()
        cam.usesOrthographicProjection = false
        cam.fieldOfView = 35
        cam.zNear = 0.05
        cam.zFar = 50.0
        camNode.camera = cam
        camNode.position = SCNVector3(0, 1.0, 4.2)
        scene.rootNode.addChildNode(camNode)

        let keyLight = SCNNode()
        keyLight.light = SCNLight()
        keyLight.light?.type = .directional
        keyLight.light?.intensity = 1200
        keyLight.eulerAngles = SCNVector3(-0.5, 0.4, 0)
        scene.rootNode.addChildNode(keyLight)

        let fillLight = SCNNode()
        fillLight.light = SCNLight()
        fillLight.light?.type = .omni
        fillLight.light?.intensity = 500
        fillLight.position = SCNVector3(-2, 2, 3)
        scene.rootNode.addChildNode(fillLight)

        let ambLight = SCNNode()
        ambLight.light = SCNLight()
        ambLight.light?.type = .ambient
        ambLight.light?.intensity = 550
        scene.rootNode.addChildNode(ambLight)
    }
}
