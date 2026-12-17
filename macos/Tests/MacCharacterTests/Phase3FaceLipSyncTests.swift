import AVFoundation
import Foundation
import SceneKit
import simd
import XCTest
@testable import MacCharacterCore

final class Phase3FaceLipSyncTests: XCTestCase {
    private func repoRootURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    // MARK: - 1. Automatic Blinking & 120ms Curve

    func testBlinkCurveMatches120msCloseOpenProfile() {
        let dur: Float = 0.12
        XCTAssertEqual(FaceExpressionController.evaluateBlinkCurve(elapsed: 0.0, duration: dur), 0.0, accuracy: 1e-4)

        let rising = FaceExpressionController.evaluateBlinkCurve(elapsed: 0.025, duration: dur)
        XCTAssertGreaterThan(rising, 0.2)
        XCTAssertLessThan(rising, 0.85)

        let peak = FaceExpressionController.evaluateBlinkCurve(elapsed: 0.058, duration: dur)
        XCTAssertEqual(peak, 1.0, accuracy: 1e-4)

        let opening = FaceExpressionController.evaluateBlinkCurve(elapsed: 0.095, duration: dur)
        XCTAssertGreaterThan(opening, 0.1)
        XCTAssertLessThan(opening, 0.8)

        XCTAssertEqual(FaceExpressionController.evaluateBlinkCurve(elapsed: dur, duration: dur), 0.0, accuracy: 1e-4)
    }

    func testAutomaticBlinkIntervalsAndDoubleBlinks() {
        let config = FaceExpressionConfig(
            minBlinkIntervalSec: 2.5,
            maxBlinkIntervalSec: 5.5,
            doubleBlinkProbability: 0.35,
            doubleBlinkGapSec: 0.14,
            blinkDurationSec: 0.12,
            randomSeed: 42
        )
        let controller = FaceExpressionController(config: config)

        let dt: Float = 1.0 / 60.0
        var blinkStartTimes: [Float] = []
        var wasBlinking = false
        var peakDuringRun: Float = 0

        for frame in 0..<(120 * 60) {
            let t = Float(frame) * dt
            let snap = controller.update(deltaTime: dt)
            peakDuringRun = max(peakDuringRun, snap.blinkWeight)
            if snap.isBlinking && !wasBlinking {
                blinkStartTimes.append(t)
            }
            wasBlinking = snap.isBlinking
        }

        XCTAssertGreaterThanOrEqual(controller.completedBlinkCount, 20, "Expected natural blinks over 120s")
        XCTAssertGreaterThan(controller.doubleBlinkCount, 0, "Expected at least one double-blink over 120s")
        XCTAssertGreaterThan(peakDuringRun, 0.95, "Blinks should reach full eyelid closure")

        var normalIntervals: [Float] = []
        var doubleIntervals: [Float] = []
        for i in 1..<blinkStartTimes.count {
            let gap = blinkStartTimes[i] - blinkStartTimes[i - 1]
            if gap < 0.6 {
                doubleIntervals.append(gap)
                XCTAssertGreaterThan(gap, 0.20)
                XCTAssertLessThan(gap, 0.35)
            } else {
                normalIntervals.append(gap)
                XCTAssertGreaterThanOrEqual(gap, 2.55, "Normal blink interval too short: \(gap)s")
                XCTAssertLessThanOrEqual(gap, 5.70, "Normal blink interval too long: \(gap)s")
            }
        }

        XCTAssertFalse(normalIntervals.isEmpty)
        XCTAssertFalse(doubleIntervals.isEmpty)
        XCTAssertGreaterThan((normalIntervals.max() ?? 0) - (normalIntervals.min() ?? 0), 1.0)
    }

    // MARK: - 2. Emotion Expression State Machine

    func testEmotionStateMachineSmoothBlendingAndPresets() {
        let config = FaceExpressionConfig(
            minBlinkIntervalSec: 100,
            maxBlinkIntervalSec: 100,
            emotionBlendRate: 8.0,
            randomSeed: 7
        )
        let controller = FaceExpressionController(config: config)
        let dt: Float = 1.0 / 60.0

        controller.setEmotion(.happy)
        let firstHappy = controller.update(deltaTime: dt)
        XCTAssertGreaterThan(firstHappy[.mouthSmileLeft], 0.06)
        XCTAssertLessThan(firstHappy[.mouthSmileLeft], 0.30, "Emotion transition should interpolate smoothly")

        var settledHappy = firstHappy
        for _ in 0..<45 { settledHappy = controller.update(deltaTime: dt) }
        XCTAssertEqual(settledHappy.activeEmotion, .happy)
        XCTAssertGreaterThan(settledHappy[.mouthSmileLeft], 0.80)
        XCTAssertGreaterThan(settledHappy[.mouthSmileRight], 0.80)

        controller.setEmotion(.surprised)
        var surprised = settledHappy
        for _ in 0..<45 { surprised = controller.update(deltaTime: dt) }
        XCTAssertGreaterThan(surprised[.browInnerUp], 0.85)
        XCTAssertGreaterThan(surprised[.jawOpen], 0.42)
        XCTAssertGreaterThan(surprised[.mouthFunnel], 0.30)

        controller.setEmotion(.curious)
        var curious = surprised
        for _ in 0..<45 { curious = controller.update(deltaTime: dt) }
        XCTAssertGreaterThan(curious[.browInnerUp], 0.50)
        XCTAssertGreaterThan(curious[.browDownRight], 0.10)
        XCTAssertLessThan(curious[.browDownLeft], 0.05)

        controller.setEmotion(.focused)
        var focused = curious
        for _ in 0..<45 { focused = controller.update(deltaTime: dt) }
        XCTAssertGreaterThan(focused[.browDownLeft], 0.55)
        XCTAssertGreaterThan(focused[.browDownRight], 0.55)

        controller.setEmotion(.proud)
        var proud = focused
        for _ in 0..<45 { proud = controller.update(deltaTime: dt) }
        XCTAssertGreaterThan(proud[.mouthSmileLeft], proud[.mouthSmileRight] + 0.15)
        XCTAssertGreaterThan(proud[.browInnerUp], 0.25)

        controller.setEmotion(.sleepy)
        var sleepy = proud
        for _ in 0..<60 { sleepy = controller.update(deltaTime: dt) }
        XCTAssertEqual(sleepy[.eyeBlinkLeft], 0.48, accuracy: 0.04)

        controller.triggerBlink()
        var blinkPeak: Float = 0
        for _ in 0..<15 {
            let s = controller.update(deltaTime: dt)
            blinkPeak = max(blinkPeak, s[.eyeBlinkLeft])
        }
        XCTAssertGreaterThan(blinkPeak, 0.95)
        let afterBlink = controller.update(deltaTime: dt)
        XCTAssertEqual(afterBlink[.eyeBlinkLeft], 0.48, accuracy: 0.05)

        XCTAssertEqual(FacialEmotion.from(style: "excited"), .happy)
        XCTAssertEqual(FacialEmotion.from(style: "thinking"), .focused)
        XCTAssertEqual(FacialEmotion.from(style: "unknown_style"), .neutral)
    }

    // MARK: - 3. Real-Time TTS Lip-Sync Envelope & AVAudioPCMBuffer

    func testRMSToJawOpenLipSyncAttackReleaseAndAutoDecay() {
        let config = FaceExpressionConfig(
            minBlinkIntervalSec: 100,
            maxBlinkIntervalSec: 100,
            lipSyncAttackSec: 0.025,
            lipSyncReleaseSec: 0.095,
            lipSyncNoiseFloorRMS: 0.015,
            lipSyncGain: 4.2,
            lipSyncHoldTimeoutSec: 0.15,
            randomSeed: 99
        )
        let controller = FaceExpressionController(config: config)
        let dt: Float = 1.0 / 60.0

        controller.updateAudioAmplitude(rms: 0.008)
        for _ in 0..<10 {
            let snap = controller.update(deltaTime: dt)
            XCTAssertEqual(snap[.jawOpen], 0.0, accuracy: 1e-4)
            XCTAssertFalse(snap.isSpeaking)
        }

        var attackFramesToHalf = 0
        var peakJaw: Float = 0
        for i in 1...15 {
            controller.updateAudioAmplitude(rms: 0.22)
            let snap = controller.update(deltaTime: dt)
            peakJaw = max(peakJaw, snap[.jawOpen])
            if attackFramesToHalf == 0 && snap[.jawOpen] >= 0.40 {
                attackFramesToHalf = i
            }
        }
        XCTAssertGreaterThan(attackFramesToHalf, 0)
        XCTAssertLessThanOrEqual(attackFramesToHalf, 4, "Attack should open mouth rapidly (<67ms)")
        XCTAssertGreaterThan(peakJaw, 0.60)
        XCTAssertTrue(controller.currentSnapshot.isSpeaking)

        var releaseFramesToLow = 0
        for i in 1...30 {
            controller.updateAudioAmplitude(rms: 0.0)
            let snap = controller.update(deltaTime: dt)
            if releaseFramesToLow == 0 && snap[.jawOpen] <= 0.15 {
                releaseFramesToLow = i
            }
        }
        XCTAssertGreaterThan(releaseFramesToLow, attackFramesToHalf, "Release should decay more smoothly than attack")

        controller.updateAudioAmplitude(rms: 0.25)
        for _ in 0..<6 { _ = controller.update(deltaTime: dt) }
        XCTAssertGreaterThan(controller.currentSnapshot[.jawOpen], 0.50)

        for _ in 0..<36 { _ = controller.update(deltaTime: dt) }
        XCTAssertLessThan(controller.currentSnapshot[.jawOpen], 0.05)
        XCTAssertFalse(controller.currentSnapshot.isSpeaking)
    }

    func testAudioPCMBufferLipSyncAndVisemeDifferentiation() throws {
        let config = FaceExpressionConfig(minBlinkIntervalSec: 100, maxBlinkIntervalSec: 100, randomSeed: 12)
        let controller = FaceExpressionController(config: config)
        let dt: Float = 1.0 / 60.0

        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let lowToneBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        lowToneBuf.frameLength = 1024
        let lowPtr = try XCTUnwrap(lowToneBuf.floatChannelData?[0])
        for i in 0..<1024 {
            lowPtr[i] = 0.25 * sin(2.0 * Float.pi * 220.0 * Float(i) / 24_000.0)
        }

        var lowSnap = controller.currentSnapshot
        for _ in 0..<12 {
            controller.updateAudioBuffer(lowToneBuf)
            lowSnap = controller.update(deltaTime: dt)
        }
        XCTAssertGreaterThan(lowSnap[.jawOpen], 0.45)
        XCTAssertGreaterThan(lowSnap.visemes.oo, 0.25)
        XCTAssertGreaterThan(lowSnap[.mouthFunnel], 0.15)

        let int16Format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false))
        let brightBuf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: int16Format, frameCapacity: 1024))
        brightBuf.frameLength = 1024
        let i16Ptr = try XCTUnwrap(brightBuf.int16ChannelData?[0])
        for i in 0..<1024 {
            let s = 0.25 * sin(2.0 * Float.pi * 2600.0 * Float(i) / 24_000.0)
            i16Ptr[i] = Int16(s * Float(Int16.max))
        }

        var brightSnap = lowSnap
        for _ in 0..<18 {
            controller.updateAudioBuffer(brightBuf)
            brightSnap = controller.update(deltaTime: dt)
        }
        XCTAssertGreaterThan(brightSnap[.jawOpen], 0.45)
        XCTAssertGreaterThan(brightSnap.visemes.ee, lowSnap.visemes.ee + 0.15)
    }

    // MARK: - 4. Real Mushroom `character.dae` Runtime SCNMorpher Synthesis & Flush Mouth Overlay

    func testSceneKitHeadAttachmentAndRuntimeMorphSynthesisOnMushroomDAE() throws {
        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        XCTAssertTrue(FileManager.default.fileExists(atPath: daeURL.path), "Missing \(daeURL.path)")

        let scene = try SCNScene(url: daeURL, options: nil)
        let config = FaceExpressionConfig(minBlinkIntervalSec: 100, maxBlinkIntervalSec: 100, randomSeed: 5)
        let controller = FaceExpressionController(config: config)

        let attachment = controller.attach(to: scene.rootNode)
        XCTAssertEqual(attachment.attachedHeadNodeName, "mixamorig_Head")
        XCTAssertEqual(attachment.totalBoundMorphTargets, BlendshapeKey.allCases.count, "Should synthesize all 9 ARKit morph targets on Ch29Mesh")
        XCTAssertTrue(attachment.usesSynthesizedMorphTargets)
        XCTAssertFalse(attachment.usesProceduralFaceRig, "Should NOT spawn floating googly-eye procedural rig on Mushroom's real anime face")

        let headNode = try XCTUnwrap(scene.rootNode.childNode(withName: "mixamorig_Head", recursively: true))
        XCTAssertNil(headNode.childNode(withName: ProceduralFaceRig.rootNodeName, recursively: false))

        let mouthOverlay = try XCTUnwrap(headNode.childNode(withName: FlushAnimeMouthOverlay.rootNodeName, recursively: false))
        // At neutral (closed mouth), the flush mouth overlay MUST stay completely hidden!
        _ = controller.update(deltaTime: 1.0 / 60.0)
        XCTAssertTrue(mouthOverlay.isHidden, "Flush mouth overlay must be hidden at neutral closed mouth")

        let meshNode = try XCTUnwrap(scene.rootNode.childNode(withName: "Ch29", recursively: true))
        let morpher = try XCTUnwrap(meshNode.morpher)
        XCTAssertEqual(morpher.calculationMode, .additive)
        XCTAssertEqual(morpher.targets.count, BlendshapeKey.allCases.count)

        // Trigger blink + surprised + TTS speech -> verify morpher weights AND flush mouth reveal
        controller.triggerBlink()
        controller.setEmotion(.surprised)
        controller.updateAudioAmplitude(rms: 0.25)

        let blinkIdx = BlendshapeKey.allCases.firstIndex(of: .eyeBlinkLeft)!
        let browIdx = BlendshapeKey.allCases.firstIndex(of: .browInnerUp)!
        let jawIdx = BlendshapeKey.allCases.firstIndex(of: .jawOpen)!

        var peakBlink: CGFloat = 0
        for _ in 0..<25 {
            controller.updateAudioAmplitude(rms: 0.25)
            _ = controller.update(deltaTime: 1.0 / 60.0)
            peakBlink = max(peakBlink, morpher.weight(forTargetAt: blinkIdx))
        }

        XCTAssertGreaterThan(peakBlink, 0.90)
        XCTAssertGreaterThan(morpher.weight(forTargetAt: browIdx), 0.65)
        XCTAssertGreaterThan(morpher.weight(forTargetAt: jawIdx), 0.55)
        XCTAssertFalse(mouthOverlay.isHidden, "Flush mouth overlay should reveal smoothly during TTS jawOpen")

        // Verify idempotent re-attachment leaves exactly 1 flush mouth overlay and 9 morph targets
        _ = controller.attach(to: scene.rootNode)
        let overlayCount = headNode.childNodes.filter { $0.name == FlushAnimeMouthOverlay.rootNodeName }.count
        XCTAssertEqual(overlayCount, 1)
    }

    // MARK: - 5. Pre-Authored SceneKit SCNMorpher Binding (Blender-Exported / VRM Mesh)

    func testPreAuthoredSCNMorpherBlendshapeBindingAndDriving() {
        let root = SCNNode()
        let headBone = SCNNode()
        headBone.name = "mixamorig_Head"
        root.addChildNode(headBone)

        let baseGeom = SCNSphere(radius: 10.0)
        let meshNode = SCNNode(geometry: baseGeom)
        meshNode.name = "Ch29"

        let morpher = SCNMorpher()
        morpher.targets = BlendshapeKey.allCases.map { key in
            let g = SCNSphere(radius: 10.0)
            g.name = key.rawValue
            return g
        }
        meshNode.morpher = morpher
        root.addChildNode(meshNode)

        let config = FaceExpressionConfig(minBlinkIntervalSec: 100, maxBlinkIntervalSec: 100, randomSeed: 3)
        let controller = FaceExpressionController(config: config)
        let result = controller.attach(to: root)

        XCTAssertEqual(result.totalBoundMorphTargets, BlendshapeKey.allCases.count)
        XCTAssertFalse(result.usesSynthesizedMorphTargets)
        XCTAssertFalse(result.usesProceduralFaceRig)

        controller.setEmotion(.happy)
        controller.triggerBlink()
        controller.updateAudioAmplitude(rms: 0.25)

        let dt: Float = 1.0 / 60.0
        var peakBlinkMorph: CGFloat = 0
        for _ in 0..<25 {
            controller.updateAudioAmplitude(rms: 0.25)
            _ = controller.update(deltaTime: dt)
            if let blinkIdx = BlendshapeKey.allCases.firstIndex(of: .eyeBlinkLeft) {
                peakBlinkMorph = max(peakBlinkMorph, morpher.weight(forTargetAt: blinkIdx))
            }
        }

        let smileIdx = BlendshapeKey.allCases.firstIndex(of: .mouthSmileLeft)!
        let jawIdx = BlendshapeKey.allCases.firstIndex(of: .jawOpen)!

        XCTAssertGreaterThan(peakBlinkMorph, 0.90)
        XCTAssertGreaterThan(morpher.weight(forTargetAt: smileIdx), 0.50)
        XCTAssertGreaterThan(morpher.weight(forTargetAt: jawIdx), 0.55)
    }

    // MARK: - 6. Single-Best-Alias Priority Deduplication Per Morpher (Multi-Mesh Safe)

    func testPerMorpherDeduplicationPreventsAliasStackingWhileSyncingSeparateMeshes() {
        let root = SCNNode()
        let head = SCNNode()
        head.name = "Head"
        root.addChildNode(head)

        // Primary face mesh carrying ARKit targets PLUS competing Oculus/VRM aliases on the SAME morpher
        let faceNode = SCNNode(geometry: SCNSphere(radius: 5.0))
        faceNode.name = "Human"
        let faceMorpher = SCNMorpher()
        let faceTargetNames = [
            "viseme_O",      // 0 (lower priority alias for mouthFunnel)
            "mouthPucker",   // 1 (lower priority alias for mouthFunnel)
            "mouthFunnel",   // 2 (EXACT winner for mouthFunnel!)
            "viseme_U",      // 3 (lower priority alias for mouthFunnel)
            "viseme_aa",     // 4 (lower priority alias for jawOpen)
            "jawOpen",       // 5 (EXACT winner for jawOpen!)
        ]
        faceMorpher.targets = faceTargetNames.map { name in
            let g = SCNSphere(radius: 5.0)
            g.name = name
            return g
        }
        faceNode.morpher = faceMorpher
        root.addChildNode(faceNode)

        // Separate teeth mesh carrying its own jawOpen + viseme_aa -> should ALSO bind 1 winning target!
        let teethNode = SCNNode(geometry: SCNSphere(radius: 2.0))
        teethNode.name = "Human.teeth_base"
        let teethMorpher = SCNMorpher()
        teethMorpher.targets = ["viseme_aa", "jawOpen"].map { name in
            let g = SCNSphere(radius: 2.0)
            g.name = name
            return g
        }
        teethNode.morpher = teethMorpher
        root.addChildNode(teethNode)

        let controller = FaceExpressionController(
            config: FaceExpressionConfig(minBlinkIntervalSec: 100, maxBlinkIntervalSec: 100)
        )
        let result = controller.attach(to: root, headBoneName: "Head")

        // Exactly 1 target for mouthFunnel (on face) and 2 for jawOpen (1 on face + 1 on teeth)
        XCTAssertEqual(result.boundMorphTargets[.mouthFunnel], 1, "Must bind only 1 mouthFunnel target per morpher, not 4 aliases")
        XCTAssertEqual(result.boundMorphTargets[.jawOpen], 2, "Must sync 1 jawOpen on face + 1 jawOpen on teeth")
        XCTAssertEqual(result.totalBoundMorphTargets, 3)

        controller.setEmotion(.surprised)
        for _ in 0..<45 { _ = controller.update(deltaTime: 1.0 / 60.0) }

        // Only exact `mouthFunnel` (idx 2) and `jawOpen` (idx 5) are driven on faceMorpher; aliases stay 0!
        XCTAssertEqual(faceMorpher.weight(forTargetAt: 0), 0.0, accuracy: 1e-5)
        XCTAssertEqual(faceMorpher.weight(forTargetAt: 1), 0.0, accuracy: 1e-5)
        XCTAssertGreaterThan(faceMorpher.weight(forTargetAt: 2), 0.30)
        XCTAssertEqual(faceMorpher.weight(forTargetAt: 3), 0.0, accuracy: 1e-5)
        XCTAssertEqual(faceMorpher.weight(forTargetAt: 4), 0.0, accuracy: 1e-5)
        XCTAssertGreaterThan(faceMorpher.weight(forTargetAt: 5), 0.40)

        // Teeth mesh syncs `jawOpen` (idx 1), leaving `viseme_aa` (idx 0) at 0!
        XCTAssertEqual(teethMorpher.weight(forTargetAt: 0), 0.0, accuracy: 1e-5)
        XCTAssertGreaterThan(teethMorpher.weight(forTargetAt: 1), 0.40)
    }

    // MARK: - 7. Bare Skeleton Procedural Fallback (Non-Mushroom Test Nodes)

    func testBareSkeletonUsesMinimalProceduralFallback() throws {
        let root = SCNNode()
        let head = SCNNode()
        head.name = "mixamorig_Head"
        root.addChildNode(head)

        let controller = FaceExpressionController(config: FaceExpressionConfig(minBlinkIntervalSec: 100, maxBlinkIntervalSec: 100))
        let result = controller.attach(to: root)
        XCTAssertEqual(result.totalBoundMorphTargets, 0)
        XCTAssertTrue(result.usesProceduralFaceRig)
        XCTAssertNotNil(head.childNode(withName: ProceduralFaceRig.rootNodeName, recursively: false))
    }
}
