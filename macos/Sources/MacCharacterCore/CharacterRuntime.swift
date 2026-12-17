import AppKit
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
    /// Optional 60 Hz Neck/Head gaze controller layered cleanly onto the base body pose.
    public var gazeController: GazeController?
    /// Optional 40-bone finger pose controller driven after base body pose retargeting.
    public var handPoseController: HandPoseController? {
        didSet {
            if let hands = handPoseController, hands.boundBoneCount == 0 {
                hands.bind(to: characterRoot, contract: retargeter.contract)
            }
        }
    }
    /// Optional render-thread callback invoked after pose, gaze, and hands are applied (e.g. face/lip-sync).
    public var postPoseUpdateHook: (@Sendable (_ deltaTime: Float, _ pose: PoseFrame) -> Void)?
    /// Enables organic 0.22 Hz chest breathing, soft shoulder drop, and anatomical wrist-pronation relaxation when calm.
    public var enableAliveIdleLayer: Bool = true

    /// Resolved 22 `SCNNode` references indexed by SMPL joint index [0..21].
    public private(set) var jointNodes: [SCNNode?] = []
    public private(set) var boundJointCount: Int = 0
    /// Smooth `[0, 1]` indicator of how calmly standing the character currently is (0 during walk/run/jump/skills).
    public private(set) var idleCalmness: Float = 0
    /// Auto-discovered Neck node (SMPL joint 12) for any Mixamo/RPM/VRM/USDZ rig.
    public var neckNode: SCNNode? { jointNodes.count > 12 ? jointNodes[12] : nil }
    /// Auto-discovered Head node (SMPL joint 15) for any Mixamo/RPM/VRM/USDZ rig.
    public var headNode: SCNNode? { jointNodes.count > 15 ? jointNodes[15] : nil }
    /// Rig-agnostic head bone name resolved from the active `SkeletonContract`.
    public var headBoneName: String { retargeter.contract.resolvedHeadBoneName ?? "mixamorig_Head" }

    private struct FootChain {
        let ankleNode: SCNNode
        let toeNode: SCNNode
        let ankleContactIndex: Int
        let toeContactIndex: Int
        let bindAnkleToToeY: Float
        let bindAnkleToToeLen: Float
    }

    private var soleSamples: [(bone: SCNNode, localSolePoint: SCNVector3)] = []
    private var footChains: [FootChain] = []
    private var smoothedFloorLiftY: Float = 0
    private var aliveElapsedSec: Float = 0
    private var lastIdleRootPos: SIMD3<Float>? = nil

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
        planner: HoloVisionPlanner = HoloVisionPlanner(),
        gazeController: GazeController? = nil,
        handPoseController: HandPoseController? = nil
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

        // Calibrate bind-pose shoe sole contact samples universally (no hardcoded mixamorig_* names)
        var soleBones: [SCNNode] = []
        if let explicitSoleNames = contract.foot_sole_bone_names, !explicitSoleNames.isEmpty {
            for name in explicitSoleNames {
                if let bone = characterRoot.childNode(withName: name, recursively: true) {
                    soleBones.append(bone)
                }
            }
        } else {
            // Auto-discover from SMPL ankle (7, 8) and foot/toe (10, 11) bones + any distal toe-end children
            for idx in [7, 8, 10, 11] where idx < resolved.count {
                if let bone = resolved[idx] {
                    soleBones.append(bone)
                    if idx == 10 || idx == 11 {
                        for child in bone.childNodes where !(child.name ?? "").isEmpty {
                            soleBones.append(child)
                        }
                    }
                }
            }
        }

        // Measure lowest sole Y in characterRoot meters so bind-pose feet anchor cleanly to floor y=0
        var bindMinFootY: Float = 0
        if !soleBones.isEmpty {
            let minY = soleBones.map { Float($0.convertPosition(SCNVector3Zero, to: characterRoot).y) }.min() ?? 0
            // Mixamo character.dae has shoe soles at y=0 (while toe bone is at ~0.58cm); clamp baseline to <= 0.015m
            bindMinFootY = (minY < 0.0) ? minY : 0.0
        }
        var samples: [(bone: SCNNode, localSolePoint: SCNVector3)] = []
        for bone in soleBones {
            var projected = bone.convertPosition(SCNVector3Zero, to: characterRoot)
            projected.y = CGFloat(bindMinFootY)
            let localSole = bone.convertPosition(projected, from: characterRoot)
            samples.append((bone: bone, localSolePoint: localSole))
        }
        self.soleSamples = samples

        // Calibrate bind-pose ankle->toe foot chains for ankle-flat floor contact stabilization
        var chains: [FootChain] = []
        let pairs: [(Int, Int, Int, Int)] = [(7, 10, 0, 1), (8, 11, 2, 3)]
        for (ankleIdx, toeIdx, ankleContact, toeContact) in pairs {
            if ankleIdx < resolved.count, toeIdx < resolved.count,
               let ankle = resolved[ankleIdx], let toe = resolved[toeIdx] {
                let aPos = ankle.convertPosition(SCNVector3Zero, to: characterRoot)
                let tPos = toe.convertPosition(SCNVector3Zero, to: characterRoot)
                let d = SIMD3<Float>(Float(tPos.x - aPos.x), Float(tPos.y - aPos.y), Float(tPos.z - aPos.z))
                let len = simd_length(d)
                if len > 0.01 {
                    chains.append(FootChain(
                        ankleNode: ankle,
                        toeNode: toe,
                        ankleContactIndex: ankleContact,
                        toeContactIndex: toeContact,
                        bindAnkleToToeY: d.y,
                        bindAnkleToToeLen: len
                    ))
                }
            }
        }
        self.footChains = chains

        let preservePBR = contract.preserve_pbr_materials ?? {
            let ext = daeURL.pathExtension.lowercased()
            return ext == "usdz" || ext == "usd" || ext == "usdc" || ext == "scn"
        }()
        Self.polishCharacterMaterials(on: self.characterRoot, modelURL: daeURL, preservePBR: preservePBR)

        self.gazeController = gazeController
        if let hands = handPoseController {
            if hands.boundBoneCount == 0 {
                hands.bind(to: self.characterRoot, contract: contract)
            }
            self.handPoseController = hands
        }

        Self.installLightingAndCamera(
            on: loadedScene,
            characterHeightMeters: contract.character_height_m,
            preservePBR: preservePBR
        )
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
        var pose = motor.step(deltaTime: dt)
        let gaze = gazeController
        let hands = handPoseController
        let postHook = postPoseUpdateHook
        let aliveEnabled = enableAliveIdleLayer
        lock.unlock()

        if aliveEnabled {
            applyAliveIdleLayer(to: &pose, deltaTime: dt)
        }

        if let gaze {
            gaze.update(
                deltaTime: dt,
                characterRootPos: pose.rootPositionMeters,
                characterRootYaw: pose.rootYawRadians
            )
            gaze.apply(to: &pose)
        }

        applyPoseToScene(pose)
        hands?.update(deltaTime: dt)
        postHook?(dt, pose)
        return pose
    }

    /// Layers subtle organic 0.22 Hz chest breathing, soft standing shoulder/elbow micro-relaxation,
    /// and anatomical wrist-pronation clamping onto a canonical SMPL-22 `PoseFrame` so idle posture
    /// feels living and relaxed while leaving active athletic motions (walk/run/jump/one-leg) untouched.
    public func applyAliveIdleLayer(to pose: inout PoseFrame, deltaTime dt: Float) {
        guard pose.smplQuaternions.count >= 22 else { return }
        let safeDt = max(0, min(dt, 0.1))
        aliveElapsedSec += safeDt

        // 1. Measure calm-standing confidence smoothly (both feet planted, low horizontal speed, arms down)
        let c = pose.footContacts
        let bothFeetPlanted = (min(c.x, c.y) > 0.5 && min(c.z, c.w) > 0.5)
        let standingUpright = pose.rootPositionMeters.y > (retargeter.contract.standing_pelvis_height_m * 0.84)

        var horizSpeed: Float = 0
        if let prev = lastIdleRootPos, safeDt > 1e-4 {
            let dp = pose.rootPositionMeters - prev
            horizSpeed = hypot(dp.x, dp.z) / safeDt
        }
        lastIdleRootPos = pose.rootPositionMeters

        // Check whether arms are hanging down (in SMPL T-pose, left arm=+X, right arm=-X; hanging down => local Y < -0.55)
        let leftArmDir = pose.smplQuaternions[16].act(SIMD3<Float>(1, 0, 0))
        let rightArmDir = pose.smplQuaternions[17].act(SIMD3<Float>(-1, 0, 0))
        let armsDown = (leftArmDir.y < -0.55 && rightArmDir.y < -0.55)

        let targetCalm: Float = (bothFeetPlanted && standingUpright && horizSpeed < 0.15 && armsDown) ? 1.0 : 0.0
        let tau: Float = targetCalm > idleCalmness ? 0.35 : 0.10
        let alpha = min(1.0, 1.0 - exp(-safeDt / tau))
        idleCalmness += (targetCalm - idleCalmness) * alpha
        let calm = idleCalmness

        // 2. Subtle organic 0.22 Hz chest breathing (~13 breaths/min, slightly asymmetric inhale/exhale)
        let rawWave = 0.5 - 0.5 * cos(aliveElapsedSec * 2.0 * .pi * 0.22)
        let breath = pow(max(0, rawWave), 1.35)
        let breathWeight: Float = 0.45 + 0.55 * calm
        let spine2Lift = simd_quatf(angle: -0.014 * breath * breathWeight, axis: SIMD3<Float>(1, 0, 0))
        let spine3Lift = simd_quatf(angle: -0.018 * breath * breathWeight, axis: SIMD3<Float>(1, 0, 0))
        let neckComp = simd_quatf(angle: 0.012 * breath * breathWeight, axis: SIMD3<Float>(1, 0, 0))
        let lCollarBreath = simd_quatf(angle: 0.010 * breath * breathWeight, axis: SIMD3<Float>(0, 0, 1))
        let rCollarBreath = simd_quatf(angle: -0.010 * breath * breathWeight, axis: SIMD3<Float>(0, 0, 1))

        pose.smplQuaternions[6] = simd_normalize(pose.smplQuaternions[6] * spine2Lift)
        pose.smplQuaternions[9] = simd_normalize(pose.smplQuaternions[9] * spine3Lift)
        pose.smplQuaternions[12] = simd_normalize(pose.smplQuaternions[12] * neckComp)
        pose.smplQuaternions[13] = simd_normalize(pose.smplQuaternions[13] * lCollarBreath)
        pose.smplQuaternions[14] = simd_normalize(pose.smplQuaternions[14] * rCollarBreath)

        // 3. Soft shoulder posture band when calm:
        //    - Gently relax wide arm flare (>22 deg outward)
        //    - Gently maintain subtle hip clearance (<8 deg inward) so hands never clip baggy clothing/thighs
        if calm > 0.01 {
            if leftArmDir.x > 0.38 {
                let excess = min(0.10, (leftArmDir.x - 0.38) * 0.35) * calm
                let lDrop = simd_quatf(angle: -excess, axis: SIMD3<Float>(0, 0, 1))
                pose.smplQuaternions[16] = simd_normalize(lDrop * pose.smplQuaternions[16])
            } else if leftArmDir.x < 0.15 {
                let clearance = min(0.10, (0.15 - leftArmDir.x) * 0.55) * calm
                let lOut = simd_quatf(angle: clearance, axis: SIMD3<Float>(0, 0, 1))
                pose.smplQuaternions[16] = simd_normalize(lOut * pose.smplQuaternions[16])
            }
            if rightArmDir.x < -0.38 {
                let excess = min(0.10, (-rightArmDir.x - 0.38) * 0.35) * calm
                let rDrop = simd_quatf(angle: excess, axis: SIMD3<Float>(0, 0, 1))
                pose.smplQuaternions[17] = simd_normalize(rDrop * pose.smplQuaternions[17])
            } else if rightArmDir.x > -0.15 {
                let clearance = min(0.10, (0.15 + rightArmDir.x) * 0.55) * calm
                let rOut = simd_quatf(angle: -clearance, axis: SIMD3<Float>(0, 0, 1))
                pose.smplQuaternions[17] = simd_normalize(rOut * pose.smplQuaternions[17])
            }
        }

        // 4. Anatomical wrist relaxation & pronation guard (joints 20 = left_wrist, 21 = right_wrist)
        // Always clamp impossible wrist hyper-kinks (> 58 deg); when calm, relax palms softly inward toward thighs.
        let maxWristRad: Float = 58.0 * .pi / 180.0
        for wIdx in [20, 21] {
            var qW = simd_normalize(pose.smplQuaternions[wIdx])
            if qW.real < 0 { qW = simd_quatf(vector: -qW.vector) }
            let ang = 2.0 * acos(min(1.0, max(-1.0, qW.real)))
            if ang > maxWristRad {
                let axisLen = simd_length(qW.imag)
                if axisLen > 1e-5 {
                    qW = simd_quatf(angle: maxWristRad, axis: qW.imag / axisLen)
                }
            }
            if calm > 0.01 {
                // SMPL wrist identity aligns palms naturally inward toward the thighs with thumbs forward.
                let neutralRest = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                qW = simd_normalize(simd_slerp(qW, neutralRest, 0.72 * calm))
            }
            pose.smplQuaternions[wIdx] = qW
        }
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

    /// Directly drives all 22 `mixamorig_*` bone quaternions + root position + foot grounding — zero clip blending!
    public func applyPoseToScene(_ pose: PoseFrame) {
        let baseY = pose.rootPositionMeters.y - retargeter.contract.standing_pelvis_height_m
        characterRoot.simdPosition = SIMD3<Float>(
            pose.rootPositionMeters.x,
            baseY,
            pose.rootPositionMeters.z
        )

        let count = min(jointNodes.count, pose.smplQuaternions.count)
        for i in 0..<count {
            guard let node = jointNodes[i] else { continue }
            let localQuat = retargeter.smplToMixamoLocal(jointIndex: i, smplQuat: pose.smplQuaternions[i])
            node.simdOrientation = localQuat
        }

        // Ankle-flat floor contact stabilization: prevents planted feet from tipping toe/heel down on flat ground
        // while leaving walking roll and airborne jumps completely free.
        stabilizePlantedAnkles(footContacts: pose.footContacts)

        // Prevent shoe sole floor clipping (~2cm SMPL-vs-Mixamo leg delta) and keep grounded feet flush on y=0
        if !soleSamples.isEmpty {
            var minSoleWorldY: Float = .greatestFiniteMagnitude
            for sample in soleSamples {
                let worldPt = sample.bone.convertPosition(sample.localSolePoint, to: scene.rootNode)
                minSoleWorldY = min(minSoleWorldY, Float(worldPt.y))
            }
            if minSoleWorldY.isFinite {
                let maxContact = max(
                    max(pose.footContacts.x, pose.footContacts.y),
                    max(pose.footContacts.z, pose.footContacts.w)
                )
                let desiredLift: Float
                if minSoleWorldY < 0 {
                    // Never allow shoes to sink below the floor plane
                    desiredLift = -minSoleWorldY
                } else if maxContact > 0.5 && minSoleWorldY < 0.05 {
                    // Snap slight grounded hover flush to floor
                    desiredLift = -minSoleWorldY
                } else {
                    // Airborne (jump) or high stance: release floor correction smoothly
                    desiredLift = 0
                }
                if desiredLift > smoothedFloorLiftY {
                    // Respond immediately to prevent clipping into the floor
                    smoothedFloorLiftY = desiredLift
                } else {
                    smoothedFloorLiftY += (desiredLift - smoothedFloorLiftY) * 0.25
                }
                characterRoot.simdPosition.y = baseY + smoothedFloorLiftY
            }
        }

        if let shadowFloor = scene.rootNode.childNode(withName: "ShadowFloor", recursively: false) {
            shadowFloor.simdPosition = SIMD3<Float>(
                characterRoot.simdPosition.x,
                0,
                characterRoot.simdPosition.z
            )
        }

        if let keyLight = scene.rootNode.childNode(withName: "KeyLight", recursively: false) {
            keyLight.simdPosition = SIMD3<Float>(
                characterRoot.simdPosition.x + 1.4,
                characterRoot.simdPosition.y + 3.2,
                characterRoot.simdPosition.z + 2.2
            )
            keyLight.look(at: SCNVector3(
                characterRoot.simdPosition.x,
                characterRoot.simdPosition.y + 0.7,
                characterRoot.simdPosition.z
            ))
        }

        if let cam = scene.rootNode.childNode(withName: "MainCamera", recursively: true) {
            let h = max(1.60, retargeter.contract.character_height_m)
            let camDist = min(3.50, max(3.15, h * 1.96))
            let lookY = h * 0.53
            let camY = h * 0.58
            let targetCam = SIMD3<Float>(
                characterRoot.simdPosition.x,
                max(camY, characterRoot.simdPosition.y + camY),
                characterRoot.simdPosition.z + camDist
            )
            cam.simdPosition = simd_mix(cam.simdPosition, targetCam, SIMD3<Float>(repeating: 0.12))
            cam.look(at: SCNVector3(
                characterRoot.simdPosition.x,
                characterRoot.simdPosition.y + lookY,
                characterRoot.simdPosition.z
            ))
        }
    }

    /// Gently levels planted ankles toward their bind-pose flat floor pitch when both heel & toe are in contact.
    private func stabilizePlantedAnkles(footContacts: SIMD4<Float>) {
        guard !footChains.isEmpty else { return }
        let contacts = [footContacts.x, footContacts.y, footContacts.z, footContacts.w]
        let maxCorrectionRad: Float = 16.0 * .pi / 180.0

        for chain in footChains {
            let cAnkle = contacts[chain.ankleContactIndex]
            let cToe = contacts[chain.toeContactIndex]
            // Only engage flat-sole stabilization when BOTH heel and toe report solid ground contact
            let flatContact = min(cAnkle, cToe)
            guard flatContact > 0.55 else { continue }

            let aWorld = chain.ankleNode.simdWorldPosition
            let tWorld = chain.toeNode.simdWorldPosition
            // Skip if foot is clearly airborne
            guard min(aWorld.y, tWorld.y) < 0.14 else { continue }

            let curVec = tWorld - aWorld
            let curLen = simd_length(curVec)
            guard curLen > 0.01 else { continue }

            // Compare actual world vertical slope against bind-pose flat-floor vertical slope
            let desiredSin = min(0.95, max(-0.95, chain.bindAnkleToToeY / chain.bindAnkleToToeLen))
            let actualSin = min(0.95, max(-0.95, curVec.y / curLen))
            let pitchError = asin(desiredSin) - asin(actualSin)
            guard abs(pitchError) > 0.008 else { continue }

            // Compute world horizontal pitch axis perpendicular to the foot forward direction & world up
            let horiz = SIMD3<Float>(curVec.x, 0, curVec.z)
            let horizLen = simd_length(horiz)
            guard horizLen > 0.01 else { continue }
            let worldFwd = horiz / horizLen
            let worldRight = simd_normalize(simd_cross(worldFwd, SIMD3<Float>(0, 1, 0)))

            let strength = min(1.0, (flatContact - 0.55) / 0.45) * 0.72
            let corrAngle = min(maxCorrectionRad, max(-maxCorrectionRad, pitchError * strength))
            let worldDelta = simd_quatf(angle: corrAngle, axis: worldRight)

            // Convert world delta cleanly into ankle parent's local space
            let parentWorldQ = chain.ankleNode.parent?.simdWorldOrientation ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let localDelta = simd_normalize(parentWorldQ.inverse * worldDelta * parentWorldQ)
            chain.ankleNode.simdOrientation = simd_normalize(localDelta * chain.ankleNode.simdOrientation)
        }
    }

    /// Cleans up Mixamo Collada material artifacts (RGB_ZERO transparency & harsh white specular glare
    /// over Mushroom's painted anime face and glasses lenses), or preserves native PBR materials on USDZ/SCN avatars.
    private static func polishCharacterMaterials(on root: SCNNode, modelURL: URL, preservePBR: Bool) {
        let diffuseURL = modelURL.deletingLastPathComponent().appendingPathComponent("diffuse.png")
        let diffuseImage = (!preservePBR && FileManager.default.fileExists(atPath: diffuseURL.path))
            ? NSImage(contentsOf: diffuseURL)
            : nil

        root.enumerateHierarchy { node, _ in
            guard let geom = node.geometry else { return }
            node.castsShadow = true
            for mat in geom.materials {
                if preservePBR {
                    // Keep USDZ/GLB/VRM native PBR materials, textures, and roughness intact
                    mat.writesToDepthBuffer = true
                    continue
                }
                if let diffuseImage {
                    mat.diffuse.contents = diffuseImage
                }
                // Strip Collada RGB_ZERO transparency & plastic specular glare that washes out her glasses/eyes
                mat.transparent.contents = nil
                mat.transparency = 1.0
                mat.multiply.contents = nil
                mat.normal.contents = nil
                mat.specular.contents = NSColor(calibratedWhite: 0.04, alpha: 1.0)
                mat.emission.contents = nil
                mat.lightingModel = .lambert
                mat.isDoubleSided = true
                mat.writesToDepthBuffer = true
            }
        }
    }

    private static func installLightingAndCamera(
        on scene: SCNScene,
        characterHeightMeters: Float = 1.48633,
        preservePBR: Bool = false
    ) {
        let h = max(1.60, characterHeightMeters)
        let camDist = min(3.50, max(3.15, h * 1.96))
        let lookY = h * 0.53
        let camY = h * 0.58

        let camNode = SCNNode()
        camNode.name = "MainCamera"
        let cam = SCNCamera()
        cam.usesOrthographicProjection = false
        cam.fieldOfView = 34
        cam.zNear = 0.05
        cam.zFar = 50.0
        // Cinema-grade filmic HDR tonemapping + subtle contact SSAO (auto-exposure off for transparent desktop stability)
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = preservePBR ? 0.06 : 0.02
        cam.whitePoint = 1.18
        cam.contrast = 0.05
        cam.saturation = 1.05
        cam.bloomIntensity = preservePBR ? 0.08 : 0.04
        cam.bloomThreshold = 1.15
        cam.bloomBlurRadius = 8.0
        cam.screenSpaceAmbientOcclusionIntensity = preservePBR ? 0.30 : 0.18
        cam.screenSpaceAmbientOcclusionRadius = 0.14
        cam.screenSpaceAmbientOcclusionBias = 0.02
        cam.screenSpaceAmbientOcclusionDepthThreshold = 0.18
        cam.screenSpaceAmbientOcclusionNormalThreshold = 0.35
        camNode.camera = cam
        camNode.position = SCNVector3(0, camY, camDist)
        camNode.look(at: SCNVector3(0, lookY, 0))
        scene.rootNode.addChildNode(camNode)

        // Procedural Studio HDR Softbox IBL Environment (warm key softbox + cool rim strip + soft bounce)
        if let studioEnv = Self.makeStudioEnvironmentImage() {
            scene.lightingEnvironment.contents = studioEnv
            scene.lightingEnvironment.intensity = preservePBR ? 0.85 : 0.32
        } else if preservePBR {
            scene.lightingEnvironment.contents = NSColor(calibratedRed: 0.92, green: 0.94, blue: 0.98, alpha: 1.0)
            scene.lightingEnvironment.intensity = 0.55
        }

        // Balanced 3-point studio lighting + creamy soft grounded contact shadow
        let keyNode = SCNNode()
        keyNode.name = "KeyLight"
        let keyLight = SCNLight()
        keyLight.type = .directional
        keyLight.color = NSColor(calibratedRed: 1.0, green: 0.96, blue: 0.92, alpha: 1.0)
        keyLight.intensity = preservePBR ? 560 : 610
        keyLight.castsShadow = true
        keyLight.shadowMode = .forward
        keyLight.shadowColor = NSColor(calibratedWhite: 0.0, alpha: 0.28)
        keyLight.shadowRadius = 6.0
        keyLight.shadowSampleCount = 16
        keyLight.shadowMapSize = CGSize(width: 2048, height: 2048)
        keyLight.automaticallyAdjustsShadowProjection = false
        keyLight.orthographicScale = 2.4
        keyLight.zNear = 0.2
        keyLight.zFar = 12.0
        keyNode.light = keyLight
        keyNode.position = SCNVector3(1.4, 3.2, 2.2)
        keyNode.look(at: SCNVector3(0, 0.7, 0))
        scene.rootNode.addChildNode(keyNode)

        let fillNode = SCNNode()
        fillNode.name = "FillLight"
        let fillLight = SCNLight()
        fillLight.type = .directional
        fillLight.color = NSColor(calibratedRed: 0.88, green: 0.93, blue: 1.0, alpha: 1.0)
        fillLight.intensity = preservePBR ? 190 : 210
        fillLight.castsShadow = false
        fillNode.light = fillLight
        fillNode.eulerAngles = SCNVector3(-0.32, -0.78, 0)
        scene.rootNode.addChildNode(fillNode)

        let rimNode = SCNNode()
        rimNode.name = "RimLight"
        let rimLight = SCNLight()
        rimLight.type = .directional
        rimLight.color = NSColor(calibratedRed: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
        rimLight.intensity = preservePBR ? 280 : 240
        rimLight.castsShadow = false
        rimNode.light = rimLight
        rimNode.eulerAngles = SCNVector3(-0.38, CGFloat.pi - 0.48, 0)
        scene.rootNode.addChildNode(rimNode)

        let ambNode = SCNNode()
        ambNode.name = "AmbientLight"
        let ambLight = SCNLight()
        ambLight.type = .ambient
        ambLight.color = NSColor(calibratedRed: 0.97, green: 0.96, blue: 1.0, alpha: 1.0)
        ambLight.intensity = preservePBR ? 180 : 280
        ambNode.light = ambLight
        scene.rootNode.addChildNode(ambNode)

        // Transparent shadow-catcher floor: invisible on desktop overlay except for soft contact shadow
        let floorPlane = SCNPlane(width: 12.0, height: 12.0)
        let floorMat = SCNMaterial()
        floorMat.lightingModel = .shadowOnly
        floorMat.isDoubleSided = false
        floorMat.writesToDepthBuffer = true
        floorPlane.materials = [floorMat]
        let floorNode = SCNNode(geometry: floorPlane)
        floorNode.name = "ShadowFloor"
        floorNode.eulerAngles = SCNVector3(-CGFloat.pi / 2, 0, 0)
        floorNode.position = SCNVector3(0, 0, 0)
        floorNode.castsShadow = false
        scene.rootNode.addChildNode(floorNode)
    }

    /// Generates a lightweight 512x256 procedural Studio Softbox equirectangular IBL map
    /// (warm key softbox + cool rim fill + soft neutral bounce) for lifelike eye catchlights & PBR depth.
    public static func makeStudioEnvironmentImage() -> NSImage? {
        let width = 512
        let height = 256
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // 1. Soft studio dome gradient (warm dark bounce at bottom -> neutral studio horizon -> soft bright ceiling)
        let domeColors = [
            CGColor(red: 0.24, green: 0.23, blue: 0.25, alpha: 1.0),
            CGColor(red: 0.46, green: 0.48, blue: 0.52, alpha: 1.0),
            CGColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1.0),
            CGColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1.0),
        ] as CFArray
        let domeLocations: [CGFloat] = [0.0, 0.42, 0.72, 1.0]
        if let grad = CGGradient(colorsSpace: colorSpace, colors: domeColors, locations: domeLocations) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: CGFloat(height)),
                options: []
            )
        }

        // Helper for soft radial studio softboxes
        func drawSoftbox(cx: CGFloat, cy: CGFloat, radius: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
            let colors = [
                CGColor(red: r, green: g, blue: b, alpha: a),
                CGColor(red: r, green: g, blue: b, alpha: a * 0.45),
                CGColor(red: r, green: g, blue: b, alpha: 0.0),
            ] as CFArray
            let locs: [CGFloat] = [0.0, 0.45, 1.0]
            if let g2 = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) {
                ctx.drawRadialGradient(
                    g2,
                    startCenter: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endCenter: CGPoint(x: cx, y: cy),
                    endRadius: radius,
                    options: []
                )
            }
        }

        // 2. Warm Key Softbox (front-right upper -> crisp natural eye catchlight + cheek warmth)
        drawSoftbox(cx: 318, cy: 176, radius: 92, r: 1.0, g: 0.96, b: 0.89, a: 0.95)
        // 3. Cool Fill Softbox (front-left mid -> creamy shadow fill)
        drawSoftbox(cx: 150, cy: 154, radius: 105, r: 0.82, g: 0.90, b: 1.0, a: 0.55)
        // 4. Crisp Rim Light Strip (back upper -> hair & shoulder edge pop)
        drawSoftbox(cx: 56, cy: 192, radius: 75, r: 0.94, g: 0.97, b: 1.0, a: 0.80)
        drawSoftbox(cx: 458, cy: 192, radius: 75, r: 0.94, g: 0.97, b: 1.0, a: 0.72)
        // 5. Soft warm floor bounce under chin
        drawSoftbox(cx: 256, cy: 52, radius: 110, r: 0.90, g: 0.84, b: 0.78, a: 0.30)

        guard let cgImage = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
    }
}
