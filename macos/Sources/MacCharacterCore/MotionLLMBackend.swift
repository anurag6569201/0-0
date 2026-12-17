import CoreML
import Foundation
import simd

/// One 7.5 Hz kinematic step = 5 discrete body-part tokens (0..255).
public struct PartTokenStep: Equatable, Sendable {
    public var torso: Int32
    public var leftArm: Int32
    public var rightArm: Int32
    public var leftLeg: Int32
    public var rightLeg: Int32

    public init(torso: Int32, leftArm: Int32, rightArm: Int32, leftLeg: Int32, rightLeg: Int32) {
        self.torso = torso
        self.leftArm = leftArm
        self.rightArm = rightArm
        self.leftLeg = leftLeg
        self.rightLeg = rightLeg
    }

    public func toTokenString() -> String {
        String(format: "<T_%03d><LA_%03d><RA_%03d><LL_%03d><RL_%03d>", torso, leftArm, rightArm, leftLeg, rightLeg)
    }
}

/// Incremental parser for streamed 5-part kinematic tokens (`<T_042><LA_018><RA_091><LL_007><RL_064>`).
/// Handles tokens split across arbitrary SSE chunks and cleanly ignores `<MOT_START>`/`<MOT_END>`.
public struct PartTokenStreamParser: Sendable {
    private var buffer: String = ""
    private var pending: [Int32?] = [nil, nil, nil, nil, nil]

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        pending = [nil, nil, nil, nil, nil]
    }

    public mutating func feed(_ chunk: String) -> [PartTokenStep] {
        buffer.append(chunk)
        var completed: [PartTokenStep] = []

        while let openIdx = buffer.firstIndex(of: "<"),
              let closeIdx = buffer[openIdx...].firstIndex(of: ">") {
            let token = String(buffer[buffer.index(after: openIdx)..<closeIdx])
            buffer.removeSubrange(buffer.startIndex...closeIdx)

            let parts = token.split(separator: "_", maxSplits: 1)
            guard parts.count == 2, let code = Int32(parts[1]) else { continue }
            switch parts[0] {
            case "T":  pending[0] = code
            case "LA": pending[1] = code
            case "RA": pending[2] = code
            case "LL": pending[3] = code
            case "RL": pending[4] = code
            default: continue
            }

            if let t = pending[0], let la = pending[1], let ra = pending[2], let ll = pending[3], let rl = pending[4] {
                completed.append(PartTokenStep(torso: t, leftArm: la, rightArm: ra, leftLeg: ll, rightLeg: rl))
                pending = [nil, nil, nil, nil, nil]
            }
        }
        return completed
    }
}

public struct PartVQMeta: Codable, Sendable {
    public let seq_steps: Int
    public let mean: [Float]
    public let std: [Float]
}

/// CoreML FP16 decoder for `PartRVQDecoder.mlpackage` (~6 MB, <0.5 ms per 8-step = 32-frame batch on M5).
public final class PartRVQDecoderEngine {
    private let model: MLModel
    public let meta: PartVQMeta
    public let seqSteps: Int

    public init(decoderModelURL: URL, metaURL: URL) throws {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        self.model = try MLModel(contentsOf: decoderModelURL, configuration: cfg)
        self.meta = try JSONDecoder().decode(PartVQMeta.self, from: Data(contentsOf: metaURL))
        self.seqSteps = meta.seq_steps
    }

    /// Decodes `seqSteps` 5-part token steps into `seqSteps * 4` raw (denormalized) 151-dim pose vectors.
    public func decode(steps: [PartTokenStep]) throws -> [[Float]] {
        let arr = try MLMultiArray(shape: [1, NSNumber(value: seqSteps), 5], dataType: .int32)
        let lastValid = steps.last ?? PartTokenStep(torso: 0, leftArm: 0, rightArm: 0, leftLeg: 0, rightLeg: 0)
        for s in 0..<seqSteps {
            let st = s < steps.count ? steps[s] : lastValid
            arr[s * 5 + 0] = NSNumber(value: st.torso)
            arr[s * 5 + 1] = NSNumber(value: st.leftArm)
            arr[s * 5 + 2] = NSNumber(value: st.rightArm)
            arr[s * 5 + 3] = NSNumber(value: st.leftLeg)
            arr[s * 5 + 4] = NSNumber(value: st.rightLeg)
        }

        let input = try MLDictionaryFeatureProvider(dictionary: ["codes_5": MLFeatureValue(multiArray: arr)])
        let output = try model.prediction(from: input)
        guard let poses = output.featureValue(for: "pose_frames")?.multiArrayValue else { return [] }

        let numFrames = seqSteps * 4
        let featDim = meta.mean.count
        var result: [[Float]] = []
        result.reserveCapacity(numFrames)
        for f in 0..<numFrames {
            var vec = Array(repeating: Float(0), count: featDim)
            for d in 0..<featDim {
                vec[d] = poses[f * featDim + d].floatValue * meta.std[d] + meta.mean[d]
            }
            result.append(vec)
        }
        return result
    }
}

/// Real-time streaming `MotorBackend` powered by our 0.8B Kinematic Motion-LLM (MLX / llama-server)
/// + CoreML 5-Part RVQ-VAE Decoder.
public final class MotionLLMBackend: MotorBackend, @unchecked Sendable {
    public struct Config: Sendable {
        public var endpointURL: URL
        public var modelName: String
        public var temperature: Float
        public var repetitionPenalty: Float
        public var maxTokensPerGoal: Int

        public init(
            endpointURL: URL = URL(string: "http://127.0.0.1:8081/v1/completions")!,
            modelName: String = "default_model",
            temperature: Float = 0.88,
            repetitionPenalty: Float = 1.08,
            maxTokensPerGoal: Int = 320
        ) {
            self.endpointURL = endpointURL
            self.modelName = modelName
            self.temperature = temperature
            self.repetitionPenalty = repetitionPenalty
            self.maxTokensPerGoal = maxTokensPerGoal
        }
    }

    private let config: Config
    private let decoder: PartRVQDecoderEngine
    private let lock = NSLock()

    private var tokenQueue: [PartTokenStep] = []
    private var recentContextTokens: [PartTokenStep] = []
    private var frameQueue: [[Float]] = []
    private var activeTask: Task<Void, Never>?

    private var worldRootPos: SIMD3<Float>
    private var worldYaw: Float = 0
    private var frameAccumulator: Float = 0
    private let canonicalDt: Float = 1.0 / 30.0
    private var lastPose: PoseFrame
    private var currentSurfaceY: Float = 0

    public init(config: Config = Config(), decoder: PartRVQDecoderEngine, pelvisHeight: Float = 0.95) {
        self.config = config
        self.decoder = decoder
        self.worldRootPos = SIMD3<Float>(0, pelvisHeight, 0)
        self.lastPose = PoseFrame.neutralTpose(pelvisHeight: pelvisHeight)
    }

    public func setGoal(_ goal: MotorGoal) {
        if let target = goal.targetWorldMeters {
            currentSurfaceY = target.y
        }
        startStreaming(for: goal)
    }

    private func startStreaming(for goal: MotorGoal) {
        activeTask?.cancel()

        lock.lock()
        let ctxPrefix = recentContextTokens.suffix(4).map { $0.toTokenString() }.joined()
        lock.unlock()

        let prompt: String
        if ctxPrefix.isEmpty {
            prompt = "System: You are Mushroom's kinematic motor brain. Output 5-part body tokens.\nUser: \(goal.motionPrompt) [surface=\(goal.surfaceMode.rawValue)]\nAssistant: <MOT_START>"
        } else {
            prompt = "System: Continue smoothly from current motion.\nUser: \(goal.motionPrompt) [surface=\(goal.surfaceMode.rawValue)]\nContext: <MOT_START>\(ctxPrefix)\nAssistant: "
        }

        let cfg = self.config
        activeTask = Task.detached(priority: .userInitiated) { [weak self] in
            var req = URLRequest(url: cfg.endpointURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "model": cfg.modelName,
                "prompt": prompt,
                "max_tokens": cfg.maxTokensPerGoal,
                "temperature": cfg.temperature,
                "top_p": 0.92,
                "repetition_penalty": cfg.repetitionPenalty,
                "stream": true,
                "stop": ["<MOT_END>"],
            ]
            guard let httpBody = try? JSONSerialization.data(withJSONObject: body) else { return }
            req.httpBody = httpBody

            do {
                let (bytes, _) = try await URLSession.shared.bytes(for: req)
                var parser = PartTokenStreamParser()
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    guard line.hasPrefix("data: ") else { continue }
                    let payload = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard
                        let data = payload.data(using: .utf8),
                        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                        let choices = obj["choices"] as? [[String: Any]],
                        let text = choices.first?["text"] as? String
                    else { continue }

                    let steps = parser.feed(text)
                    if !steps.isEmpty {
                        self?.enqueueTokenSteps(steps)
                    }
                }
            } catch {
                // Keep smoothly idling on last pose if local LLM server is offline
            }
        }
    }

    private func enqueueTokenSteps(_ steps: [PartTokenStep]) {
        lock.lock()
        tokenQueue.append(contentsOf: steps)
        recentContextTokens.append(contentsOf: steps)
        if recentContextTokens.count > 16 {
            recentContextTokens.removeFirst(recentContextTokens.count - 16)
        }
        lock.unlock()
    }

    public func step(deltaTime dt: Float) -> PoseFrame {
        decodeQueuedTokensIfReady()
        frameAccumulator += dt
        while frameAccumulator >= canonicalDt {
            frameAccumulator -= canonicalDt
            lock.lock()
            let nextVec = frameQueue.isEmpty ? nil : frameQueue.removeFirst()
            lock.unlock()
            if let raw = nextVec {
                lastPose = decodeRawFeatureFrame(raw)
            }
        }
        return lastPose
    }

    private func decodeQueuedTokensIfReady() {
        lock.lock()
        guard frameQueue.count < 16, tokenQueue.count >= decoder.seqSteps else {
            lock.unlock()
            return
        }
        let batch = Array(tokenQueue.prefix(decoder.seqSteps))
        // 50% sliding overlap keeps transitions across decoded batches silky smooth
        let consume = max(1, decoder.seqSteps / 2)
        tokenQueue.removeFirst(min(consume, tokenQueue.count))
        lock.unlock()

        if let decoded = try? decoder.decode(steps: batch) {
            let keepFrames = consume * 4
            lock.lock()
            frameQueue.append(contentsOf: decoded.prefix(keepFrames))
            lock.unlock()
        }
    }

    private func decodeRawFeatureFrame(_ raw: [Float]) -> PoseFrame {
        let localDx = raw[0]
        let localDz = raw[1]
        let rootY = raw[2]
        let dYaw = raw[3]
        worldYaw += dYaw

        let cy = cos(worldYaw)
        let sy = sin(worldYaw)
        worldRootPos.x += cy * localDx - sy * localDz
        worldRootPos.z += sy * localDx + cy * localDz
        // Lightweight foot-grounding floor clamp (zero floating/sinking)
        worldRootPos.y = max(currentSurfaceY + 0.12, currentSurfaceY + rootY)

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
