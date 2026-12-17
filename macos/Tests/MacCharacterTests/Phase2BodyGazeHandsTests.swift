import Darwin
import Foundation
import SceneKit
import simd
import XCTest
@testable import MacCharacterCore

final class Phase2BodyGazeHandsTests: XCTestCase {
    private func repoRootURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    private func makeSamplePacket(seq: UInt64, rootPos: SIMD3<Float>, yaw: Float, armAngle: Float) -> MuJoCoPosePacket {
        var quats = Array(repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: 22)
        quats[0] = simd_normalize(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        quats[12] = simd_normalize(simd_quatf(angle: 0.12, axis: SIMD3<Float>(0, 1, 0)))
        quats[16] = simd_normalize(simd_quatf(angle: -armAngle, axis: SIMD3<Float>(0, 0, 1)))
        quats[17] = simd_normalize(simd_quatf(angle: armAngle, axis: SIMD3<Float>(0, 0, 1)))
        let pose = PoseFrame(
            rootPositionMeters: rootPos,
            rootYawRadians: yaw,
            smplQuaternions: quats,
            footContacts: SIMD4<Float>(1, 1, 0.25, 0.0)
        )
        return MuJoCoPosePacket(sequence: seq, timestampSeconds: Double(seq) / 60.0, pose: pose)
    }

    // MARK: - 1. MuJoCo UDP Packet Decoding & Streaming

    func testJSONAndBinaryPacketDecodingRoundTrip() throws {
        let sample = makeSamplePacket(
            seq: 42,
            rootPos: SIMD3<Float>(0.35, 0.96, -0.18),
            yaw: 0.45,
            armAngle: 1.15
        )

        // JSON nested [[x,y,z,w] x 22]
        let jsonData = try MuJoCoPacketCodec.encodeJSON(sample)
        let decodedJSON = try MuJoCoPacketCodec.decode(jsonData)
        XCTAssertEqual(decodedJSON.sequence, 42)
        XCTAssertEqual(decodedJSON.pose.smplQuaternions.count, 22)
        XCTAssertLessThan(simd_length(decodedJSON.pose.rootPositionMeters - sample.pose.rootPositionMeters), 1e-5)
        XCTAssertEqual(decodedJSON.pose.rootYawRadians, sample.pose.rootYawRadians, accuracy: 1e-5)
        XCTAssertLessThan(simd_length(decodedJSON.pose.footContacts - sample.pose.footContacts), 1e-5)
        for i in 0..<22 {
            let dot = abs(simd_dot(decodedJSON.pose.smplQuaternions[i].vector, sample.pose.smplQuaternions[i].vector))
            XCTAssertGreaterThan(dot, 0.9999, "JSON quat mismatch at joint \(i)")
        }

        // JSON flat [88 floats]
        let flatQuats: [Float] = sample.pose.smplQuaternions.flatMap { [$0.imag.x, $0.imag.y, $0.imag.z, $0.real] }
        let flatObj: [String: Any] = [
            "seq": 43,
            "timestamp_s": 0.716,
            "root_pos_m": [0.35, 0.96, -0.18],
            "root_yaw": 0.45,
            "smpl_quats_xyzw": flatQuats,
            "foot_contacts": [1.0, 1.0, 0.25, 0.0],
        ]
        let flatData = try JSONSerialization.data(withJSONObject: flatObj)
        let decodedFlat = try MuJoCoPacketCodec.decode(flatData)
        XCTAssertEqual(decodedFlat.sequence, 43)
        XCTAssertEqual(decodedFlat.pose.smplQuaternions.count, 22)
        XCTAssertGreaterThan(
            abs(simd_dot(decodedFlat.pose.smplQuaternions[16].vector, sample.pose.smplQuaternions[16].vector)),
            0.9999
        )

        // Binary 408-byte MCPF packet (<4sHHQd3ff88f4f)
        let binData = MuJoCoPacketCodec.encodeBinary(sample)
        XCTAssertEqual(binData.count, MuJoCoPacketCodec.binaryPacketSize)
        XCTAssertEqual(binData.count, 408)
        let decodedBin = try MuJoCoPacketCodec.decode(binData)
        XCTAssertEqual(decodedBin.sequence, 42)
        XCTAssertEqual(decodedBin.timestampSeconds ?? -1, 42.0 / 60.0, accuracy: 1e-9)
        XCTAssertLessThan(simd_length(decodedBin.pose.rootPositionMeters - sample.pose.rootPositionMeters), 1e-6)
        XCTAssertEqual(decodedBin.pose.rootYawRadians, sample.pose.rootYawRadians, accuracy: 1e-6)
        for i in 0..<22 {
            let dot = abs(simd_dot(decodedBin.pose.smplQuaternions[i].vector, sample.pose.smplQuaternions[i].vector))
            XCTAssertGreaterThan(dot, 0.99999, "Binary quat mismatch at joint \(i)")
        }
    }

    func testInvalidPacketsAreRejectedCleanly() {
        XCTAssertThrowsError(try MuJoCoPacketCodec.decode(Data()))
        XCTAssertThrowsError(try MuJoCoPacketCodec.decode(Data("MCPFshort".utf8)))
        XCTAssertThrowsError(try MuJoCoPacketCodec.decode(Data("{\"root_pos_m\":[0,1]}".utf8)))

        // Wrong joint count in JSON
        let badJSON = """
        {"root_pos_m":[0,0.95,0],"root_yaw":0,"smpl_quats_xyzw":[[0,0,0,1]],"foot_contacts":[1,1,1,1]}
        """.data(using: .utf8)!
        XCTAssertThrowsError(try MuJoCoPacketCodec.decode(badJSON))
    }

    func testMuJoCoBackendSmoothInterpolationAndDropFallback() throws {
        let cfg = MuJoCoStreamBackend.Config(
            host: "127.0.0.1",
            port: 0,
            smoothingTimeConstant: 0.03,
            dropTimeoutSeconds: 0.20,
            snapOnFirstPacket: true
        )
        let backend = try MuJoCoStreamBackend(config: cfg, autoStart: false)

        // First packet snaps cleanly
        let p1 = makeSamplePacket(seq: 1, rootPos: SIMD3<Float>(0, 0.95, 0), yaw: 0.0, armAngle: 0.2)
        try backend.ingestPacketData(MuJoCoPacketCodec.encodeBinary(p1), arrivalTime: 100.0)
        let f1 = backend.step(deltaTime: 1.0 / 60.0)
        XCTAssertLessThan(simd_length(f1.rootPositionMeters - p1.pose.rootPositionMeters), 1e-4)

        // Second packet with sequence gap (seq 1 -> seq 4 means 2 dropped packets)
        let p4 = makeSamplePacket(seq: 4, rootPos: SIMD3<Float>(1.0, 1.05, 0.5), yaw: 0.8, armAngle: 1.2)
        try backend.ingestPacketData(try MuJoCoPacketCodec.encodeJSON(p4), arrivalTime: 100.05)
        XCTAssertEqual(backend.stats.packetsReceived, 2)
        XCTAssertEqual(backend.stats.packetsDropped, 2)

        // Out-of-order older packet (seq 2) is ignored
        let pOld = makeSamplePacket(seq: 2, rootPos: SIMD3<Float>(-5, 0.5, 0), yaw: -1.5, armAngle: 0.0)
        try backend.ingestPacketData(MuJoCoPacketCodec.encodeBinary(pOld), arrivalTime: 100.06)
        XCTAssertEqual(backend.stats.packetsReceived, 2)
        XCTAssertEqual(backend.stats.lastSequence, 4)

        // Single 60 Hz step should smoothly interpolate (strictly between p1 and p4)
        let mid = backend.step(deltaTime: 1.0 / 60.0)
        XCTAssertGreaterThan(mid.rootPositionMeters.x, 0.1)
        XCTAssertLessThan(mid.rootPositionMeters.x, 0.9)

        // Simulate prolonged packet drop (60 frames with no new packets): smoothly converges to & holds last valid pose (p4)
        var held = mid
        for _ in 0..<60 {
            held = backend.step(deltaTime: 1.0 / 60.0)
        }
        XCTAssertLessThan(simd_length(held.rootPositionMeters - p4.pose.rootPositionMeters), 1e-3)
        XCTAssertEqual(held.rootYawRadians, p4.pose.rootYawRadians, accuracy: 1e-3)
        XCTAssertGreaterThan(
            abs(simd_dot(held.smplQuaternions[16].vector, p4.pose.smplQuaternions[16].vector)),
            0.999
        )
    }

    func testMuJoCoBackendLiveLoopbackUDP() throws {
        let cfg = MuJoCoStreamBackend.Config(
            host: "127.0.0.1",
            port: 0, // ephemeral OS-assigned port
            smoothingTimeConstant: 0.0,
            snapOnFirstPacket: true
        )
        let backend = try MuJoCoStreamBackend(config: cfg, autoStart: true)
        defer { backend.stop() }

        let port = backend.boundPort
        XCTAssertGreaterThan(port, 0)

        let packet = makeSamplePacket(seq: 7, rootPos: SIMD3<Float>(0.25, 0.98, 0.15), yaw: -0.3, armAngle: 0.9)
        let payload = MuJoCoPacketCodec.encodeBinary(packet)

        // Send over real loopback UDP socket
        let sendFD = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(sendFD, 0)
        defer { Darwin.close(sendFD) }

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &dst.sin_addr) }

        let sent = payload.withUnsafeBytes { raw in
            withUnsafePointer(to: &dst) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(sendFD, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        XCTAssertEqual(sent, payload.count)

        let deadline = Date().addingTimeInterval(1.0)
        while backend.stats.packetsReceived == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }

        XCTAssertEqual(backend.stats.packetsReceived, 1)
        XCTAssertEqual(backend.stats.lastSequence, 7)
        let pose = backend.step(deltaTime: 1.0 / 60.0)
        XCTAssertLessThan(simd_length(pose.rootPositionMeters - packet.pose.rootPositionMeters), 1e-5)
    }

    // MARK: - 2. 40-Bone HandPoseController on character.dae

    func testAll40FingerBonesResolveOnCharacterDAE() throws {
        XCTAssertEqual(HandPoseController.allBoneNames.count, 40)
        XCTAssertEqual(Set(HandPoseController.allBoneNames).count, 40)

        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        let scene = try SCNScene(url: daeURL, options: nil)
        let controller = HandPoseController(characterRoot: scene.rootNode)

        XCTAssertEqual(controller.boundBoneCount, 40, "Missing finger bones: \(controller.missingBoneNames)")
        XCTAssertTrue(controller.missingBoneNames.isEmpty)
    }

    func testHandPresetCurlAnglesValidAndSemanticallyDistinct() {
        for preset in HandPreset.allCases {
            let cfg = HandConfiguration.preset(preset)
            for finger in Finger.allCases {
                let fp = cfg.pose(for: finger)
                let curlBounds = (finger == .thumb) ? HandPoseController.thumbCurlRange : HandPoseController.fingerCurlRange
                for seg in 1...4 {
                    let c = fp.curl(forSegment: seg)
                    XCTAssertTrue(c.isFinite, "\(preset).\(finger)\(seg) curl is non-finite")
                    XCTAssertTrue(
                        curlBounds.contains(c),
                        "\(preset).\(finger)\(seg) curl \(c) outside anatomical range \(curlBounds)"
                    )
                }
                XCTAssertTrue(HandPoseController.splayRange.contains(fp.splay), "\(preset).\(finger) splay out of range")
                XCTAssertTrue(HandPoseController.twistRange.contains(fp.twist), "\(preset).\(finger) twist out of range")
            }
        }

        // .point: index extended (<= 0), middle/ring/pinky curled (> 0.8)
        let point = HandConfiguration.preset(.point)
        XCTAssertLessThanOrEqual(point.index.curl1, 0)
        XCTAssertLessThanOrEqual(point.index.curl2, 0)
        XCTAssertGreaterThan(point.middle.curl1, 0.8)
        XCTAssertGreaterThan(point.ring.curl1, 0.8)
        XCTAssertGreaterThan(point.pinky.curl1, 0.8)

        // .peace: index & middle extended & splayed apart, ring & pinky curled
        let peace = HandConfiguration.preset(.peace)
        XCTAssertLessThanOrEqual(peace.index.curl1, 0)
        XCTAssertLessThanOrEqual(peace.middle.curl1, 0)
        XCTAssertGreaterThan(peace.index.splay, 0.1)
        XCTAssertLessThan(peace.middle.splay, -0.1)
        XCTAssertGreaterThan(peace.ring.curl1, 0.8)
        XCTAssertGreaterThan(peace.pinky.curl1, 0.8)

        // .fist: all four fingers tightly curled
        let fist = HandConfiguration.preset(.fist)
        for f in [Finger.index, .middle, .ring, .pinky] {
            XCTAssertGreaterThan(fist.pose(for: f).curl1, 1.0)
            XCTAssertGreaterThan(fist.pose(for: f).curl2, 1.0)
        }

        // .grabLedge: gripping hook on all four fingers
        let grab = HandConfiguration.preset(.grabLedge)
        for f in [Finger.index, .middle, .ring, .pinky] {
            XCTAssertGreaterThan(grab.pose(for: f).curl2, 0.8)
            XCTAssertGreaterThan(grab.pose(for: f).curl3, 0.7)
        }
    }

    func testIndependentLeftRightHandControlAndSmoothSlerp() throws {
        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        let scene = try SCNScene(url: daeURL, options: nil)
        let hands = HandPoseController(characterRoot: scene.rootNode, defaultTransitionTimeConstant: 0.08)

        // Set Left = .peace, Right = .point independently
        hands.setPreset(.peace, for: .left)
        hands.setPreset(.point, for: .right)
        XCTAssertEqual(hands.currentPreset(for: .left), .peace)
        XCTAssertEqual(hands.currentPreset(for: .right), .point)

        // Verify smooth slerp progression (one 60 Hz frame moves partway, not instantly)
        let rightMidTarget = hands.targetDeltaQuat(for: .right, finger: .middle, segment: 2)
        hands.update(deltaTime: 1.0 / 60.0)
        let rightMidAfter1Frame = hands.currentDeltaQuat(for: .right, finger: .middle, segment: 2)
        let dot1 = abs(simd_dot(rightMidAfter1Frame.vector, rightMidTarget.vector))
        XCTAssertLessThan(dot1, 0.99, "Expected smooth slerp, not instant snap")

        // After ~0.8s (48 frames at 60 Hz), both hands converge cleanly to their distinct targets
        for _ in 0..<48 {
            hands.update(deltaTime: 1.0 / 60.0)
        }

        // Left middle finger is extended (.peace) while Right middle finger is curled (.point)
        let leftMidCur = hands.currentDeltaQuat(for: .left, finger: .middle, segment: 2)
        let rightMidCur = hands.currentDeltaQuat(for: .right, finger: .middle, segment: 2)
        let leftMidTarget = hands.targetDeltaQuat(for: .left, finger: .middle, segment: 2)

        XCTAssertGreaterThan(abs(simd_dot(leftMidCur.vector, leftMidTarget.vector)), 0.999)
        XCTAssertGreaterThan(abs(simd_dot(rightMidCur.vector, rightMidTarget.vector)), 0.999)
        XCTAssertLessThan(abs(simd_dot(leftMidCur.vector, rightMidCur.vector)), 0.85, "Left and right hands should hold distinct poses")

        // Verify all 40 SceneKit nodes hold valid unit quaternions
        for name in HandPoseController.allBoneNames {
            let node = try XCTUnwrap(scene.rootNode.childNode(withName: name, recursively: true))
            let len = simd_length(node.simdOrientation.vector)
            XCTAssertEqual(len, 1.0, accuracy: 1e-4, "Non-unit quaternion on \(name)")
        }
    }

    // MARK: - 3. 60 Hz Neck/Head GazeController

    func testGazeClampingStaysWithinAnatomicalLimits() {
        let limits = GazeLimits()
        let gaze = GazeController(
            config: GazeController.Config(limits: limits, smoothingTimeConstant: 0.0),
            initialTarget: .neutral
        )

        let extremeTargets: [GazeTarget] = [
            .worldPoint(SIMD3<Float>(100.0, 1.4, 0.01)),     // extreme left (+X)
            .worldPoint(SIMD3<Float>(-100.0, 1.4, 0.01)),    // extreme right (-X)
            .worldPoint(SIMD3<Float>(0.0, 100.0, 0.1)),      // extreme up (+Y)
            .worldPoint(SIMD3<Float>(0.0, -100.0, 0.1)),     // extreme down (-Y)
            .worldPoint(SIMD3<Float>(2.0, 1.4, -10.0)),      // behind character (-Z)
            .angles(yawRadians: 5.0, pitchRadians: 4.0),     // way over positive bounds
            .angles(yawRadians: -5.0, pitchRadians: -4.0),   // way over negative bounds
        ]

        for target in extremeTargets {
            gaze.setTarget(target)
            for _ in 0..<60 {
                let st = gaze.update(deltaTime: 1.0 / 60.0)
                XCTAssertLessThanOrEqual(abs(st.totalYawRadians), limits.maxYawRadians + 1e-5)
                XCTAssertGreaterThanOrEqual(st.totalPitchRadians, limits.minPitchRadians - 1e-5)
                XCTAssertLessThanOrEqual(st.totalPitchRadians, limits.maxPitchRadians + 1e-5)
                XCTAssertLessThanOrEqual(abs(st.neckYawRadians), limits.maxNeckYawRadians + 1e-5)
                XCTAssertLessThanOrEqual(abs(st.headYawRadians), limits.maxHeadYawRadians + 1e-5)
                XCTAssertGreaterThanOrEqual(st.neckPitchRadians, limits.minNeckPitchRadians - 1e-5)
                XCTAssertLessThanOrEqual(st.neckPitchRadians, limits.maxNeckPitchRadians + 1e-5)
                XCTAssertGreaterThanOrEqual(st.headPitchRadians, limits.minHeadPitchRadians - 1e-5)
                XCTAssertLessThanOrEqual(st.headPitchRadians, limits.maxHeadPitchRadians + 1e-5)
                XCTAssertEqual(simd_length(st.neckDeltaQuat.vector), 1.0, accuracy: 1e-4)
                XCTAssertEqual(simd_length(st.headDeltaQuat.vector), 1.0, accuracy: 1e-4)
            }
        }
    }

    func testGazeCursorTrackingDirectionAndSmoothLayering() throws {
        // Screen 1000x800, cursor at top-right (900, 750) in AppKit bottom-left coordinates
        let screenRect = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let gaze = GazeController(
            config: GazeController.Config(smoothingTimeConstant: 0.06),
            initialTarget: .cursor,
            cursorLocationProvider: { CGPoint(x: 900, y: 750) },
            screenBoundsProvider: { screenRect }
        )

        var state = GazeState.neutral
        for _ in 0..<60 {
            state = gaze.update(deltaTime: 1.0 / 60.0)
        }

        // Cursor on right side of screen (+X) -> positive yaw; near top (+Y) -> positive pitch
        XCTAssertGreaterThan(state.totalYawRadians, 0.25)
        XCTAssertGreaterThan(state.totalPitchRadians, 0.20)
        // Neck carries ~40%, Head carries ~60%
        XCTAssertGreaterThan(state.headYawRadians, state.neckYawRadians)

        // End-to-end integration with CharacterRuntime + MuJoCoStreamBackend + GazeController + HandPoseController
        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        let contractURL = repoRootURL().appendingPathComponent("shared/skeleton_contract.json")
        let backend = try MuJoCoStreamBackend(config: .init(port: 0), autoStart: false)
        let hands = HandPoseController()
        let runtime = try CharacterRuntime(
            daeURL: daeURL,
            contractURL: contractURL,
            motor: backend,
            gazeController: gaze,
            handPoseController: hands
        )
        XCTAssertEqual(runtime.boundJointCount, 22)
        XCTAssertEqual(hands.boundBoneCount, 40)

        hands.setPresets(left: .wave, right: .point)
        let pose = runtime.update(deltaTime: 1.0 / 60.0)
        XCTAssertEqual(pose.smplQuaternions.count, 22)
        // Neck & head quats should reflect layered gaze delta (non-identity)
        let identity = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        XCTAssertLessThan(abs(simd_dot(pose.smplQuaternions[12].vector, identity.vector)), 0.999)
        XCTAssertLessThan(abs(simd_dot(pose.smplQuaternions[15].vector, identity.vector)), 0.999)
    }

    func testRuntimeLightingShadowFloorFramingAndFootGrounding() throws {
        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        let contractURL = repoRootURL().appendingPathComponent("shared/skeleton_contract.json")
        let runtime = try CharacterRuntime(daeURL: daeURL, contractURL: contractURL)

        // Verify closer MainCamera framing (with headroom for Mushroom's 1.60m beanie) and studio lighting
        let cam = try XCTUnwrap(runtime.scene.rootNode.childNode(withName: "MainCamera", recursively: true))
        XCTAssertLessThanOrEqual(cam.simdPosition.z, 3.3)
        XCTAssertGreaterThanOrEqual(cam.simdPosition.z, 3.0)

        let keyLight = try XCTUnwrap(runtime.scene.rootNode.childNode(withName: "KeyLight", recursively: false)?.light)
        XCTAssertTrue(keyLight.castsShadow)
        XCTAssertLessThanOrEqual(keyLight.intensity, 800)

        let floorNode = try XCTUnwrap(runtime.scene.rootNode.childNode(withName: "ShadowFloor", recursively: false))
        XCTAssertEqual(floorNode.geometry?.firstMaterial?.lightingModel, .shadowOnly)

        // Simulate MuJoCo standing pelvis height (0.934m, 2cm below DAE bind 0.954m) -> shoes must NOT sink below y=0
        let lowPelvisPose = PoseFrame.neutralTpose(pelvisHeight: 0.934)
        runtime.applyPoseToScene(lowPelvisPose)
        let leftToe = try XCTUnwrap(runtime.characterRoot.childNode(withName: "mixamorig_LeftToe_End", recursively: true))
        let toeWorldY = Float(leftToe.convertPosition(SCNVector3Zero, to: runtime.scene.rootNode).y)
        XCTAssertGreaterThanOrEqual(toeWorldY, -0.005, "Foot should not sink below y=0 floor")
        XCTAssertLessThanOrEqual(toeWorldY, 0.05, "Standing foot should remain flush on floor")
    }

    func testCriticallyDampedSpringFilterEliminatesJitterWithZeroOvershoot() throws {
        let cfg = MuJoCoStreamBackend.Config(
            host: "127.0.0.1",
            port: 0,
            smoothingTimeConstant: 0.03,
            snapOnFirstPacket: true,
            useCriticallyDampedFilter: true
        )
        let backend = try MuJoCoStreamBackend(config: cfg, autoStart: false)

        let p0 = makeSamplePacket(seq: 1, rootPos: SIMD3<Float>(0, 0.95, 0), yaw: 0, armAngle: 0.2)
        try backend.ingestPacketData(MuJoCoPacketCodec.encodeBinary(p0), arrivalTime: 10.0)
        _ = backend.step(deltaTime: 1.0 / 60.0)

        // Sudden jump/step impulse from x=0 -> x=1.0
        let p1 = makeSamplePacket(seq: 2, rootPos: SIMD3<Float>(1.0, 1.30, 0), yaw: 0.9, armAngle: 1.2)
        try backend.ingestPacketData(MuJoCoPacketCodec.encodeBinary(p1), arrivalTime: 10.016)

        var prevX: Float = 0
        for _ in 0..<45 {
            let f = backend.step(deltaTime: 1.0 / 60.0)
            // Monotonic approach with zero overshoot beyond target (1.0)
            XCTAssertGreaterThanOrEqual(f.rootPositionMeters.x, prevX - 1e-4)
            XCTAssertLessThanOrEqual(f.rootPositionMeters.x, 1.005)
            prevX = f.rootPositionMeters.x
        }
        XCTAssertEqual(prevX, 1.0, accuracy: 0.01)
    }

    func testRigAgnosticSkeletonContractAndAutoFingerDiscovery() throws {
        // Synthetic Ready Player Me / non-Mixamo hierarchy (no mixamorig_ prefix!)
        let root = SCNNode()
        root.name = "RPMRoot"
        for side in HandSide.allCases {
            for finger in Finger.allCases {
                for seg in 1...3 {
                    let n = SCNNode()
                    n.name = "\(side.rawValue)Hand\(finger.rawValue)\(seg)"
                    root.addChildNode(n)
                }
            }
        }

        let hands = HandPoseController(characterRoot: root)
        XCTAssertEqual(hands.boundBoneCount, 30, "Should auto-discover all 30 RPM 3-segment finger bones")

        // Verify SkeletonContract decodes generic `bone_name` + `source_model` + `preserve_pbr_materials`
        let contractJSON = """
        {
          "version": 1,
          "character": "human_v2",
          "source_model": "assets/avatars/human_v2/avatar.usdz",
          "unit_to_meters": 1.0,
          "standing_pelvis_height_m": 0.96,
          "character_height_m": 1.72,
          "preserve_pbr_materials": true,
          "joints": [
            {
              "index": 12,
              "smpl_name": "neck",
              "bone_name": "Neck",
              "parent_index": 9,
              "bind_local_quat_xyzw": [0, 0, 0, 1],
              "bind_parent_world_quat_xyzw": [0, 0, 0, 1],
              "tpose_world_delta_quat_xyzw": [0, 0, 0, 1],
              "tpose_parent_delta_quat_xyzw": [0, 0, 0, 1]
            },
            {
              "index": 15,
              "smpl_name": "head",
              "bone_name": "Head",
              "parent_index": 12,
              "bind_local_quat_xyzw": [0, 0, 0, 1],
              "bind_parent_world_quat_xyzw": [0, 0, 0, 1],
              "tpose_world_delta_quat_xyzw": [0, 0, 0, 1],
              "tpose_parent_delta_quat_xyzw": [0, 0, 0, 1]
            }
          ]
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(SkeletonContract.self, from: contractJSON)
        XCTAssertEqual(decoded.resolvedSourceModelPath, "assets/avatars/human_v2/avatar.usdz")
        XCTAssertEqual(decoded.preserve_pbr_materials, true)
        XCTAssertEqual(decoded.resolvedNeckBoneName, "Neck")
        XCTAssertEqual(decoded.resolvedHeadBoneName, "Head")
    }

    func testHumanV2RealisticAvatarLoadsWithBodyFingersGazeAndNativeMorphs() throws {
        let modelURL = repoRootURL().appendingPathComponent("assets/avatars/human_v2/character.scn")
        let contractURL = repoRootURL().appendingPathComponent("assets/avatars/human_v2/skeleton_contract.json")
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw XCTSkip("human_v2 avatar not present")
        }

        let gaze = GazeController(initialTarget: .angles(yawRadians: 0.35, pitchRadians: 0.15))
        let hands = HandPoseController()
        let runtime = try CharacterRuntime(
            daeURL: modelURL,
            contractURL: contractURL,
            gazeController: gaze,
            handPoseController: hands
        )
        XCTAssertEqual(runtime.boundJointCount, 22)
        XCTAssertEqual(hands.boundBoneCount, 30, "human_v2 should bind all 30 finger bones")
        XCTAssertEqual(runtime.headBoneName, "Head")
        XCTAssertNotNil(runtime.headNode)
        XCTAssertNotNil(runtime.neckNode)

        // Native ARKit SCNMorpher blendshapes must bind with zero procedural fallback
        let face = FaceExpressionController(characterRoot: runtime.characterRoot, headBoneName: runtime.headBoneName)
        let snap = face.update(deltaTime: 1.0 / 60.0)
        XCTAssertFalse(snap.usesProceduralFaceRig)
        XCTAssertGreaterThanOrEqual(snap.boundMorphTargetCount, 9)

        // Step 60 Hz with MuJoCo standing pelvis height (0.934m) -> feet stay flush on floor y=0
        hands.setPresets(left: .wave, right: .point)
        let standPose = PoseFrame.neutralTpose(pelvisHeight: 0.934)
        runtime.applyPoseToScene(standPose)
        hands.update(deltaTime: 1.0 / 60.0)
        let leftToe = try XCTUnwrap(runtime.characterRoot.childNode(withName: "LeftToeBase", recursively: true))
        let toeY = Float(leftToe.convertPosition(SCNVector3Zero, to: runtime.scene.rootNode).y)
        XCTAssertGreaterThanOrEqual(toeY, -0.01)

        // Verify Cinema Studio HDR IBL + Camera HDR & SSAO are active
        let cam = try XCTUnwrap(runtime.scene.rootNode.childNode(withName: "MainCamera", recursively: true)?.camera)
        XCTAssertTrue(cam.wantsHDR)
        XCTAssertFalse(cam.wantsExposureAdaptation)
        XCTAssertGreaterThan(cam.screenSpaceAmbientOcclusionIntensity, 0.1)
        XCTAssertNotNil(runtime.scene.lightingEnvironment.contents)
    }

    func testRelaxedHandAnatomicalCascadeAndAliveIdleWristRelaxation() throws {
        // 1. Verify .relaxed preset forms a natural index -> pinky anatomical curl cascade (no stiff paddle hands)
        let relaxed = HandConfiguration.preset(.relaxed)
        XCTAssertGreaterThan(relaxed.index.curl2, 0.15)
        XCTAssertGreaterThan(relaxed.middle.curl2, relaxed.index.curl2)
        XCTAssertGreaterThan(relaxed.ring.curl2, relaxed.middle.curl2)
        XCTAssertGreaterThan(relaxed.pinky.curl2, relaxed.ring.curl2)
        XCTAssertGreaterThan(relaxed.thumb.curl2, 0.10)

        // 2. Verify alive idle layer engages when standing calmly and relaxes awkward wrist twist toward neutral palms
        let daeURL = repoRootURL().appendingPathComponent("assets/mushroom/character.dae")
        let contractURL = repoRootURL().appendingPathComponent("shared/skeleton_contract.json")
        let runtime = try CharacterRuntime(daeURL: daeURL, contractURL: contractURL)

        var calmPose = PoseFrame.neutralTpose(pelvisHeight: 0.954)
        calmPose.smplQuaternions[16] = simd_quatf(angle: -1.35, axis: SIMD3<Float>(0, 0, 1))
        calmPose.smplQuaternions[17] = simd_quatf(angle:  1.35, axis: SIMD3<Float>(0, 0, 1))
        // Inject an awkward 50-degree outward wrist kink on right_wrist (21)
        let kink = simd_quatf(angle: 0.88, axis: SIMD3<Float>(0, 1, 0))
        calmPose.smplQuaternions[21] = kink

        for _ in 0..<45 {
            var frame = calmPose
            runtime.applyAliveIdleLayer(to: &frame, deltaTime: 1.0 / 60.0)
            if runtime.idleCalmness > 0.7 {
                // Wrist should be relaxed substantially closer to identity (palms naturally inward)
                let relaxedAngle = 2.0 * acos(min(1.0, max(-1.0, abs(frame.smplQuaternions[21].real))))
                XCTAssertLessThan(relaxedAngle, 0.45, "Alive idle should relax awkward wrist kink")
            }
        }
        XCTAssertGreaterThan(runtime.idleCalmness, 0.75)
    }
}
