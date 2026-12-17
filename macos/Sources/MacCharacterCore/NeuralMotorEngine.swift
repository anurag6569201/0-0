import CoreML
import Foundation
import simd

public struct MotorNormStats: Codable, Sendable {
    public let feat_dim: Int
    public let history_frames: Int
    public let pred_frames: Int
    public let mean: [Float]
    public let std: [Float]
}

/// CoreML FP16 runtime for `MacMotorNet.mlpackage` (trained on AMD MI300X).
/// Runs 1 CoreML prediction per 4-frame stride (~1.5–2.5 ms on Apple Silicon M5),
/// streaming continuous 30–60 Hz SMPL-22 `PoseFrame`s with zero clip stitching.
public final class CoreMLMotorBackend: MotorBackend {
    private let model: MLModel
    private let stats: MotorNormStats
    private let historyFrames: Int
    private let predFrames: Int
    private let featDim: Int

    private var historyBuffer: [[Float]]
    private var pendingFrames: [[Float]] = []
    private var currentTextEmbedding: [Float] = Array(repeating: 0, count: 512)
    private var currentGoal = MotorGoal(motionPrompt: "neutral idle", surfaceMode: .inPlace)
    private var worldRootPos: SIMD3<Float>
    private var worldYaw: Float = 0
    private var frameAccumulator: Float = 0
    private let canonicalDt: Float = 1.0 / 30.0
    private var lastPose: PoseFrame

    public init(modelURL: URL, normStatsURL: URL, pelvisHeight: Float = 0.95) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        self.model = try MLModel(contentsOf: modelURL, configuration: config)
        let data = try Data(contentsOf: normStatsURL)
        self.stats = try JSONDecoder().decode(MotorNormStats.self, from: data)
        self.historyFrames = stats.history_frames
        self.predFrames = stats.pred_frames
        self.featDim = stats.feat_dim

        // Initialize history to normalized mean (neutral standing)
        self.historyBuffer = Array(repeating: Array(repeating: 0, count: featDim), count: historyFrames)
        self.worldRootPos = SIMD3<Float>(0, pelvisHeight, 0)
        self.lastPose = PoseFrame.neutralTpose(pelvisHeight: pelvisHeight)
    }

    public func setTextEmbedding(_ embedding512: [Float]) {
        guard embedding512.count == 512 else { return }
        self.currentTextEmbedding = embedding512
    }

    public func setGoal(_ goal: MotorGoal) {
        self.currentGoal = goal
    }

    public func step(deltaTime dt: Float) -> PoseFrame {
        frameAccumulator += dt
        while frameAccumulator >= canonicalDt {
            frameAccumulator -= canonicalDt
            if pendingFrames.isEmpty {
                generateNextChunk()
            }
            if let nextNorm = pendingFrames.first {
                pendingFrames.removeFirst()
                historyBuffer.removeFirst()
                historyBuffer.append(nextNorm)
                lastPose = decodeFeatureFrame(nextNorm)
            }
        }
        return lastPose
    }

    private static let smplNameToIndex: [String: Int] = [
        "pelvis": 0, "left_hip": 1, "right_hip": 2, "spine1": 3, "left_knee": 4, "right_knee": 5,
        "spine2": 6, "left_ankle": 7, "right_ankle": 8, "spine3": 9, "left_foot": 10, "right_foot": 11,
        "neck": 12, "left_collar": 13, "right_collar": 14, "head": 15,
        "left_shoulder": 16, "right_shoulder": 17, "left_elbow": 18, "right_elbow": 19,
        "left_wrist": 20, "right_wrist": 21,
    ]

    private func generateNextChunk() {
        do {
            let histArr = try MLMultiArray(shape: [1, NSNumber(value: historyFrames), NSNumber(value: featDim)], dataType: .float32)
            for h in 0..<historyFrames {
                for f in 0..<featDim {
                    histArr[h * featDim + f] = NSNumber(value: historyBuffer[h][f])
                }
            }

            let textArr = try MLMultiArray(shape: [1, 512], dataType: .float32)
            for i in 0..<512 {
                textArr[i] = NSNumber(value: currentTextEmbedding[i])
            }

            let goalArr = try MLMultiArray(shape: [1, 8], dataType: .float32)
            let goalVec = buildLocalGoalVector()
            for i in 0..<8 {
                goalArr[i] = NSNumber(value: goalVec[i])
            }

            let noiseArr = try MLMultiArray(shape: [1, NSNumber(value: predFrames), NSNumber(value: featDim)], dataType: .float32)
            for i in 0..<(predFrames * featDim) {
                // Box-Muller Gaussian noise for rectified flow z0
                let u1 = max(1e-6, Float.random(in: 0..<1))
                let u2 = Float.random(in: 0..<1)
                let z = sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
                noiseArr[i] = NSNumber(value: z)
            }

            let jTarArr = try MLMultiArray(shape: [1, 22, 3], dataType: .float32)
            let jMskArr = try MLMultiArray(shape: [1, 22, 1], dataType: .float32)
            for i in 0..<(22 * 3) { jTarArr[i] = 0 }
            for i in 0..<22 { jMskArr[i] = 0 }
            for c in currentGoal.jointConstraints {
                if let jIdx = Self.smplNameToIndex[c.joint], c.local_xyz.count == 3 {
                    jTarArr[jIdx * 3 + 0] = NSNumber(value: c.local_xyz[0])
                    jTarArr[jIdx * 3 + 1] = NSNumber(value: c.local_xyz[1])
                    jTarArr[jIdx * 3 + 2] = NSNumber(value: c.local_xyz[2])
                    jMskArr[jIdx] = 1
                }
            }

            let provider = try MLDictionaryFeatureProvider(dictionary: [
                "history": MLFeatureValue(multiArray: histArr),
                "text_emb": MLFeatureValue(multiArray: textArr),
                "goal_vec": MLFeatureValue(multiArray: goalArr),
                "joint_targets": MLFeatureValue(multiArray: jTarArr),
                "joint_mask": MLFeatureValue(multiArray: jMskArr),
                "noise": MLFeatureValue(multiArray: noiseArr),
            ])
            let output = try model.prediction(from: provider)
            guard let chunk = output.featureValue(for: "future_chunk")?.multiArrayValue else { return }

            // Commit first half of horizon (receding-horizon MPC style for ultra-responsive steering)
            let commitCount = max(1, predFrames / 2)
            for k in 0..<commitCount {
                var frame = Array(repeating: Float(0), count: featDim)
                for f in 0..<featDim {
                    frame[f] = chunk[k * featDim + f].floatValue
                }
                pendingFrames.append(frame)
            }
        } catch {
            // Keep last valid pose on inference error
        }
    }

    private func buildLocalGoalVector() -> [Float] {
        let modeOH = currentGoal.surfaceMode.oneHot
        guard let target = currentGoal.targetWorldMeters else {
            return [0, 0, 0, 0, modeOH.x, modeOH.y, modeOH.z, modeOH.w]
        }
        let d = target - worldRootPos
        let cy = cos(-worldYaw)
        let sy = sin(-worldYaw)
        let localX = cy * d.x - sy * d.z
        let localZ = sy * d.x + cy * d.z
        let dist = simd_length(d)
        return [localX, d.y, localZ, dist, modeOH.x, modeOH.y, modeOH.z, modeOH.w]
    }

    private func decodeFeatureFrame(_ normFrame: [Float]) -> PoseFrame {
        var raw = Array(repeating: Float(0), count: featDim)
        for i in 0..<featDim {
            raw[i] = normFrame[i] * stats.std[i] + stats.mean[i]
        }

        // Integrate heading-local root deltas into world space
        let localDx = raw[0]
        let localDz = raw[1]
        let rootY = raw[2]
        let dYaw = raw[3]
        worldYaw += dYaw

        let cy = cos(worldYaw)
        let sy = sin(worldYaw)
        worldRootPos.x += cy * localDx - sy * localDz
        worldRootPos.z += sy * localDx + cy * localDz
        worldRootPos.y = rootY

        // Decode 22 * 6D continuous rotations (indices 7 ..< 139)
        var quats: [simd_quatf] = []
        quats.reserveCapacity(22)
        for j in 0..<22 {
            let base = 7 + j * 6
            let a1 = SIMD3<Float>(raw[base], raw[base + 1], raw[base + 2])
            let a2 = SIMD3<Float>(raw[base + 3], raw[base + 4], raw[base + 5])
            var q = SkeletonRetargeter.rot6DToQuat(a1, a2)
            if j == 0 {
                q = simd_quatf(angle: worldYaw, axis: SIMD3<Float>(0, 1, 0)) * q
            }
            quats.append(q)
        }

        let contacts = SIMD4<Float>(raw[139], raw[140], raw[141], raw[142])
        return PoseFrame(
            rootPositionMeters: worldRootPos,
            rootYawRadians: worldYaw,
            smplQuaternions: quats,
            footContacts: contacts
        )
    }
}
