import Foundation
import simd
import XCTest
@testable import MacCharacterCore

final class MacCharacterTests: XCTestCase {
    private func repoRootURL() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }

    func testSkeletonRetargeterExactRoundTrip() throws {
        let contractURL = repoRootURL().appendingPathComponent("shared/skeleton_contract.json")
        let contract = try SkeletonContract.load(from: contractURL)
        XCTAssertEqual(contract.num_joints, 22)

        let retargeter = SkeletonRetargeter(contract: contract)
        let testRot = simd_normalize(simd_quatf(angle: 0.73, axis: simd_normalize(SIMD3<Float>(0.4, 0.7, -0.5))))

        for i in 0..<22 {
            let mixamoQ = retargeter.smplToMixamoLocal(jointIndex: i, smplQuat: testRot)
            let recovered = retargeter.mixamoToSMPLLocal(jointIndex: i, mixamoQuat: mixamoQ)
            let dot = abs(simd_dot(testRot.vector, recovered.vector))
            XCTAssertGreaterThan(dot, 0.9999, "Round-trip mismatch on joint \(i): dot=\(dot)")
        }
    }

    func testRot6DOrthonormalConversion() {
        let qExpected = simd_normalize(simd_quatf(angle: 1.1, axis: simd_normalize(SIMD3<Float>(1, 2, -0.5))))
        let m = simd_float3x3(qExpected)
        let qRecovered = SkeletonRetargeter.rot6DToQuat(m.columns.0, m.columns.1)
        let dot = abs(simd_dot(qExpected.vector, qRecovered.vector))
        XCTAssertGreaterThan(dot, 0.9999)
    }

    func testHoloPlannerFastCompoundAndToolCallDecoding() throws {
        let planner = HoloVisionPlanner()

        // 1. Direct compound command skips 4B VLM
        let fast = planner.tryFastDirectPlan(for: "jump and run")
        XCTAssertEqual(fast?.beats.count, 2)
        XCTAssertEqual(fast?.beats[0].surface_mode, .airborneJump)
        XCTAssertEqual(fast?.beats[1].surface_mode, .floor)

        // 2. Visual UI command defers to Holo3.1-4B
        XCTAssertNil(planner.tryFastDirectPlan(for: "climb up to the red error in Terminal"))

        // 3. Native Holo3.1 tool-call response decoding (including MaskedMimic sparse joint constraints)
        let mockResponse = """
        {
          "choices": [{
            "message": {
              "tool_calls": [{
                "function": {
                  "name": "dispatch_character_plan",
                  "arguments": "{\\"thought\\":\\"Jump to window then swim on ground\\",\\"beats\\":[{\\"motion_prompt\\":\\"jump onto window ledge\\",\\"style\\":\\"excited\\",\\"target_norm_xy\\":[420,220],\\"surface_mode\\":\\"airborne_jump\\",\\"duration_sec\\":1.2},{\\"motion_prompt\\":\\"lie flat on stomach and swim breaststroke on the floor\\",\\"style\\":\\"happy\\",\\"surface_mode\\":\\"floor\\",\\"duration_sec\\":5.0,\\"joint_constraints\\":[{\\"joint\\":\\"pelvis\\",\\"local_xyz\\":[0,0,0]},{\\"joint\\":\\"right_wrist\\",\\"local_xyz\\":[-0.35,0.05,0.55]}]}]}"
                }
              }]
            }
          }]
        }
        """.data(using: .utf8)!

        let decoded = try HoloVisionPlanner.decodeToolCallResponse(mockResponse)
        XCTAssertEqual(decoded.beats.count, 2)
        XCTAssertEqual(decoded.beats[0].target_norm_xy, [420, 220])
        XCTAssertEqual(decoded.beats[1].joint_constraints?.count, 2)
        XCTAssertEqual(decoded.beats[1].joint_constraints?.last?.joint, "right_wrist")
    }

    func testWindowAnchorTracksMovingWindow() {
        let world = WindowWorldModel(screenBoundsPoints: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let anchor = world.anchorHoloPoint(SIMD2<Float>(500, 500))
        let pos = world.resolveTargetWorldMeters(anchor)
        XCTAssertLessThan(abs(pos.x), 0.01)
        XCTAssertGreaterThan(pos.y, 4.0)
    }

    func testPartTokenStreamParserHandlesFragmentedChunks() {
        var parser = PartTokenStreamParser()
        // Simulate arbitrary SSE token fragmentation mid-tag
        let c1 = parser.feed("<MOT_START><T_042><LA_0")
        XCTAssertTrue(c1.isEmpty)
        let c2 = parser.feed("18><RA_091><LL_007><RL_064><T_043>")
        XCTAssertEqual(c2.count, 1)
        XCTAssertEqual(c2[0], PartTokenStep(torso: 42, leftArm: 18, rightArm: 91, leftLeg: 7, rightLeg: 64))
        let c3 = parser.feed("<LA_019><RA_092><LL_008><RL_065><MOT_END>")
        XCTAssertEqual(c3.count, 1)
        XCTAssertEqual(c3[0], PartTokenStep(torso: 43, leftArm: 19, rightArm: 92, leftLeg: 8, rightLeg: 65))
    }
}
