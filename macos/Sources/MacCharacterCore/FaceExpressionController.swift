import AVFoundation
import AppKit
import Foundation
import SceneKit
import simd

// MARK: - Public Types

/// High-level emotional states supported by Mushroom's facial expression state machine.
public enum FacialEmotion: String, CaseIterable, Codable, Sendable {
    case neutral
    case happy
    case curious
    case surprised
    case sleepy
    case focused
    case proud

    /// Maps free-form style strings (e.g. from `MotorBeatPlan.style` or Consciousness directives)
    /// into the closest `FacialEmotion`.
    public static func from(style: String) -> FacialEmotion {
        switch style.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "happy", "excited", "joy", "joyful", "cheerful", "playful", "warm":
            return .happy
        case "curious", "inquisitive", "wonder", "interested", "questioning":
            return .curious
        case "surprised", "amazed", "shocked", "startled", "wow":
            return .surprised
        case "sleepy", "tired", "drowsy", "calm", "relaxed", "yawn":
            return .sleepy
        case "focused", "thinking", "serious", "concentrating", "determined", "analytical":
            return .focused
        case "proud", "confident", "triumphant", "smug", "accomplished":
            return .proud
        default:
            return .neutral
        }
    }
}

/// ARKit-compatible facial blendshape keys driven by `FaceExpressionController`.
/// Matches the exact shape key names authored by `training/assets/add_mushroom_blendshapes.py`.
public enum BlendshapeKey: String, CaseIterable, Codable, Sendable {
    case eyeBlinkLeft
    case eyeBlinkRight
    case jawOpen
    case mouthSmileLeft
    case mouthSmileRight
    case browInnerUp
    case browDownLeft
    case browDownRight
    case mouthFunnel

    /// Common lowercase aliases (ARKit, VRM, Mixamo, Blender variants) for resilient morph target discovery.
    var aliases: [String] {
        switch self {
        case .eyeBlinkLeft:
            return ["eyeblinkleft", "eyeblink_l", "blink_l", "blinkleft", "fcl_eye_close_l", "eye_blink_l"]
        case .eyeBlinkRight:
            return ["eyeblinkright", "eyeblink_r", "blink_r", "blinkright", "fcl_eye_close_r", "eye_blink_r"]
        case .jawOpen:
            return ["jawopen", "jaw_open", "mouthopen", "mouth_open", "viseme_aa", "fcl_mth_a", "a"]
        case .mouthSmileLeft:
            return ["mouthsmileleft", "mouthsmile_l", "smile_l", "smileleft", "fcl_mth_fun", "mouth_smile_l"]
        case .mouthSmileRight:
            return ["mouthsmileright", "mouthsmile_r", "smile_r", "smileright", "mouth_smile_r"]
        case .browInnerUp:
            return ["browinnerup", "brow_inner_up", "browsup", "fcl_brw_surprised"]
        case .browDownLeft:
            return ["browdownleft", "browdown_l", "brow_down_l", "fcl_brw_angry"]
        case .browDownRight:
            return ["browdownright", "browdown_r", "brow_down_r"]
        case .mouthFunnel:
            return ["mouthfunnel", "mouth_funnel", "mouthpucker", "viseme_o", "viseme_u", "fcl_mth_o", "fcl_mth_u"]
        }
    }
}

/// Lightweight real-time viseme weights computed from TTS audio envelope + spectral brightness.
public struct VisemeWeights: Equatable, Sendable {
    /// Open vowel ("ah") weight in [0, 1].
    public var aa: Float
    /// Rounded vowel ("oo" / "oh") weight in [0, 1].
    public var oo: Float
    /// Spread/bright vowel ("ee" / "ih") weight in [0, 1].
    public var ee: Float
    /// Silence / closed mouth weight in [0, 1].
    public var sil: Float

    public init(aa: Float = 0, oo: Float = 0, ee: Float = 0, sil: Float = 1) {
        self.aa = aa
        self.oo = oo
        self.ee = ee
        self.sil = sil
    }
}

/// Full evaluated facial state returned by `FaceExpressionController.update(deltaTime:)`.
public struct FaceExpressionSnapshot: Equatable, Sendable {
    public var weights: [BlendshapeKey: Float]
    public var visemes: VisemeWeights
    public var activeEmotion: FacialEmotion
    public var emotionIntensity: Float
    public var blinkWeight: Float
    public var isBlinking: Bool
    public var lipSyncEnvelope: Float
    public var isSpeaking: Bool
    public var boundMorphTargetCount: Int
    public var usesProceduralFaceRig: Bool
    public var usesSynthesizedMorphTargets: Bool

    public subscript(key: BlendshapeKey) -> Float {
        weights[key] ?? 0
    }
}

/// Result of attaching `FaceExpressionController` to a character SceneKit hierarchy.
public struct FaceAttachmentResult: Sendable {
    public let boundMorphTargets: [BlendshapeKey: Int]
    public let attachedHeadNodeName: String?
    public let usesProceduralFaceRig: Bool
    public let usesSynthesizedMorphTargets: Bool

    public var totalBoundMorphTargets: Int {
        boundMorphTargets.values.reduce(0, +)
    }
}

/// Configuration for blinking, emotion interpolation, and lip-sync envelope following.
public struct FaceExpressionConfig: Sendable {
    /// Randomized blink interval bounds in seconds (default 2.5–5.5 s).
    public var minBlinkIntervalSec: Float
    public var maxBlinkIntervalSec: Float
    /// Probability [0, 1] that a spontaneous blink becomes a natural double-blink.
    public var doubleBlinkProbability: Float
    /// Pause between first and second blink in a double-blink (seconds).
    public var doubleBlinkGapSec: Float
    /// Total close + peak + open duration of a single blink (default 0.12 s = 120 ms).
    public var blinkDurationSec: Float

    /// Exponential blend speed (1/s) for smooth emotion transitions.
    public var emotionBlendRate: Float

    /// Lip-sync envelope follower attack time constant (seconds; fast syllable opening).
    public var lipSyncAttackSec: Float
    /// Lip-sync envelope follower release time constant (seconds; smooth closing).
    public var lipSyncReleaseSec: Float
    /// RMS below this threshold is treated as silence.
    public var lipSyncNoiseFloorRMS: Float
    /// Gain applied to (rms - noiseFloor) before soft-clipping to [0, 1].
    public var lipSyncGain: Float
    /// Seconds without fresh audio input before target lip-sync amplitude auto-decays to 0.
    public var lipSyncHoldTimeoutSec: Float

    /// Optional deterministic seed for the blink PRNG (nil -> system entropy).
    public var randomSeed: UInt64?

    public static let `default` = FaceExpressionConfig()

    public init(
        minBlinkIntervalSec: Float = 2.5,
        maxBlinkIntervalSec: Float = 5.5,
        doubleBlinkProbability: Float = 0.22,
        doubleBlinkGapSec: Float = 0.14,
        blinkDurationSec: Float = 0.12,
        emotionBlendRate: Float = 8.0,
        lipSyncAttackSec: Float = 0.025,
        lipSyncReleaseSec: Float = 0.095,
        lipSyncNoiseFloorRMS: Float = 0.015,
        lipSyncGain: Float = 4.2,
        lipSyncHoldTimeoutSec: Float = 0.16,
        randomSeed: UInt64? = nil
    ) {
        self.minBlinkIntervalSec = max(0.2, minBlinkIntervalSec)
        self.maxBlinkIntervalSec = max(self.minBlinkIntervalSec, maxBlinkIntervalSec)
        self.doubleBlinkProbability = min(1, max(0, doubleBlinkProbability))
        self.doubleBlinkGapSec = max(0.02, doubleBlinkGapSec)
        self.blinkDurationSec = max(0.04, blinkDurationSec)
        self.emotionBlendRate = max(0.5, emotionBlendRate)
        self.lipSyncAttackSec = max(0.004, lipSyncAttackSec)
        self.lipSyncReleaseSec = max(0.01, lipSyncReleaseSec)
        self.lipSyncNoiseFloorRMS = max(0.0, lipSyncNoiseFloorRMS)
        self.lipSyncGain = max(0.5, lipSyncGain)
        self.lipSyncHoldTimeoutSec = max(0.02, lipSyncHoldTimeoutSec)
        self.randomSeed = randomSeed
    }
}

// MARK: - Deterministic Seedable PRNG

private struct SplitMix64RNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextUnitFloat() -> Float {
        let bits = next() >> 40
        return Float(bits) / Float(1 << 24)
    }

    mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextUnitFloat()
    }
}

// MARK: - Runtime Connected-Component ARKit SCNMorpher Synthesizer for `Ch29Mesh`

/// Inspects a morph-less skinned mesh (such as stock `assets/mushroom/character.dae`'s `Ch29Mesh`)
/// and isolates its actual disconnected anime facial shells (eyebrows, upper/outer eyelashes,
/// eye sclera/iris shells, and mouth line) while leaving her glasses lenses/rims 100% untouched.
/// Synthesizes additive `SCNMorpher` ARKit blendshapes directly on the mesh at runtime.
private enum MushroomMorphSynthesizer {
    enum FacialShellRole: UInt8 {
        case none = 0
        case headSkin
        case glasses
        case leftBrow
        case rightBrow
        case leftUpperLash
        case rightUpperLash
        case leftOuterLash
        case rightOuterLash
        case leftEye
        case rightEye
        case mouthLine
    }

    struct SynthesisResult {
        let meshNode: SCNNode
        let morpher: SCNMorpher
        let mouthCenterWorldCM: SIMD3<Float>?
    }

    private struct QuantizedPoint: Hashable {
        let x: Int32
        let y: Int32
        let z: Int32
        let u: Int32
        let v: Int32

        init(_ p: SIMD3<Float>, uv: SIMD2<Float>) {
            self.x = Int32((p.x * 1000.0).rounded())
            self.y = Int32((p.y * 1000.0).rounded())
            self.z = Int32((p.z * 1000.0).rounded())
            self.u = Int32((uv.x * 200.0).rounded())
            self.v = Int32((uv.y * 200.0).rounded())
        }
    }

    private struct ComponentStats {
        var uniqueCount: Int = 0
        var minP = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var maxP = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        var sumP = SIMD3<Float>.zero
    }

    static func synthesizeIfSupported(on characterRoot: SCNNode) -> SynthesisResult? {
        // Locate the primary skinned mesh node (e.g. `Ch29`).
        var candidateNode: SCNNode?
        var maxVerts = 0
        characterRoot.enumerateHierarchy { node, _ in
            guard let geom = node.geometry,
                  let vsrc = geom.sources(for: .vertex).first,
                  vsrc.bytesPerComponent == 4,
                  vsrc.componentsPerVector == 3,
                  vsrc.vectorCount > maxVerts
            else { return }
            maxVerts = vsrc.vectorCount
            candidateNode = node
        }

        guard let meshNode = candidateNode,
              let geom = meshNode.geometry,
              let vsrc = geom.sources(for: .vertex).first,
              let element = geom.elements.first
        else {
            return nil
        }

        let vertCount = vsrc.vectorCount
        guard vertCount > 1000 else { return nil }

        // 1. Read vertex positions & UVs in mesh bind-pose space (cm for `character.dae`).
        var positions = [SIMD3<Float>](repeating: .zero, count: vertCount)
        var overallMaxY: Float = -.greatestFiniteMagnitude
        vsrc.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let stride = vsrc.dataStride
            let offset = vsrc.dataOffset
            for i in 0..<vertCount {
                let ptr = base.advanced(by: offset + i * stride).assumingMemoryBound(to: Float.self)
                let p = SIMD3<Float>(ptr[0], ptr[1], ptr[2])
                positions[i] = p
                if p.y > overallMaxY { overallMaxY = p.y }
            }
        }

        var texcoords = [SIMD2<Float>](repeating: .zero, count: vertCount)
        if let tsrc = geom.sources(for: .texcoord).first,
           tsrc.vectorCount == vertCount,
           tsrc.bytesPerComponent == 4,
           tsrc.componentsPerVector >= 2 {
            tsrc.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                let stride = tsrc.dataStride
                let offset = tsrc.dataOffset
                for i in 0..<vertCount {
                    let ptr = base.advanced(by: offset + i * stride).assumingMemoryBound(to: Float.self)
                    texcoords[i] = SIMD2<Float>(ptr[0], ptr[1])
                }
            }
        }

        // Only run Mushroom's calibrated head-shell synthesizer if mesh is in cm-scale (~140..190 cm tall).
        guard overallMaxY > 120.0 && overallMaxY < 220.0 else {
            return nil
        }

        // 2. Deduplicate UV-aware positions in head region so disconnected lashes/brows never merge into skin.
        let headMinY: Float = overallMaxY - 26.0
        var pointToUnique = [QuantizedPoint: Int]()
        pointToUnique.reserveCapacity(8192)
        var vertToUnique = [Int](repeating: -1, count: vertCount)
        var uniquePos = [SIMD3<Float>]()
        uniquePos.reserveCapacity(8192)

        for i in 0..<vertCount {
            let p = positions[i]
            if p.y >= headMinY && p.z >= 4.0 && abs(p.x) <= 12.0 {
                let qp = QuantizedPoint(p, uv: texcoords[i])
                if let u = pointToUnique[qp] {
                    vertToUnique[i] = u
                } else {
                    let u = uniquePos.count
                    pointToUnique[qp] = u
                    uniquePos.append(p)
                    vertToUnique[i] = u
                }
            }
        }

        let uniqueCount = uniquePos.count
        guard uniqueCount > 200 else { return nil }

        var parent = Array(0..<uniqueCount)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r {
                parent[r] = parent[parent[r]]
                r = parent[r]
            }
            return r
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb {
                parent[rb] = ra
            }
        }

        // Traverse polygon or triangle connectivity.
        element.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let bpi = element.bytesPerIndex
            func readIndex(at indexOffset: Int) -> Int {
                switch bpi {
                case 4:
                    return Int(base.assumingMemoryBound(to: UInt32.self)[indexOffset])
                case 2:
                    return Int(base.assumingMemoryBound(to: UInt16.self)[indexOffset])
                default:
                    return Int(base.assumingMemoryBound(to: UInt8.self)[indexOffset])
                }
            }

            if element.primitiveType == .polygon {
                let primCount = element.primitiveCount
                var cursor = primCount
                for pIdx in 0..<primCount {
                    let vc = readIndex(at: pIdx)
                    if vc >= 2 {
                        let firstV = readIndex(at: cursor)
                        let firstU = (firstV < vertCount) ? vertToUnique[firstV] : -1
                        if firstU >= 0 {
                            for k in 1..<vc {
                                let v = readIndex(at: cursor + k)
                                if v < vertCount {
                                    let u = vertToUnique[v]
                                    if u >= 0 {
                                        union(firstU, u)
                                    }
                                }
                            }
                        }
                    }
                    cursor += vc
                }
            } else if element.primitiveType == .triangles {
                let primCount = element.primitiveCount
                for t in 0..<primCount {
                    let i0 = readIndex(at: t * 3)
                    let i1 = readIndex(at: t * 3 + 1)
                    let i2 = readIndex(at: t * 3 + 2)
                    let u0 = i0 < vertCount ? vertToUnique[i0] : -1
                    let u1 = i1 < vertCount ? vertToUnique[i1] : -1
                    let u2 = i2 < vertCount ? vertToUnique[i2] : -1
                    if u0 >= 0 && u1 >= 0 { union(u0, u1) }
                    if u0 >= 0 && u2 >= 0 { union(u0, u2) }
                }
            }
        }

        // 3. Aggregate bounds per connected component and classify facial shells.
        var statsByRoot = [Int: ComponentStats]()
        for u in 0..<uniqueCount {
            let root = find(u)
            let p = uniquePos[u]
            var st = statsByRoot[root] ?? ComponentStats()
            st.uniqueCount += 1
            st.minP = simd_min(st.minP, p)
            st.maxP = simd_max(st.maxP, p)
            st.sumP += p
            statsByRoot[root] = st
        }

        var roleByRoot = [Int: FacialShellRole]()
        var foundFacialShells = 0
        var mouthStats: ComponentStats?

        for (root, st) in statsByRoot {
            let count = st.uniqueCount
            let minP = st.minP
            let maxP = st.maxP

            // Large head/body skin mesh
            if count > 800 {
                roleByRoot[root] = .headSkin
                continue
            }

            // Glasses rims, lenses, and bridge sit completely in front (minZ > 12.22, y > 140.5)
            if minP.z > 12.20 && maxP.y > 140.5 {
                roleByRoot[root] = .glasses
                continue
            }

            // Mouth line: centered across x = [-2.5, +2.5], y in [138.0, 139.6], z > 11.2
            if count >= 40 && count <= 260 &&
               minP.y >= 138.0 && maxP.y <= 139.6 &&
               minP.x >= -3.0 && maxP.x <= 3.0 &&
               minP.z >= 11.0 {
                roleByRoot[root] = .mouthLine
                mouthStats = st
                foundFacialShells += 1
                continue
            }

            // Eyebrows: y in [145.2, 147.2], |x| in [1.0, 6.5], z in [8.5, 12.1]
            if count >= 100 && count <= 500 &&
               minP.y >= 145.2 && maxP.y <= 147.2 &&
               minP.z >= 8.5 && maxP.z <= 12.1 {
                if minP.x > 1.0 && maxP.x <= 6.5 {
                    roleByRoot[root] = .leftBrow
                    foundFacialShells += 1
                    continue
                } else if maxP.x < -1.0 && minP.x >= -6.5 {
                    roleByRoot[root] = .rightBrow
                    foundFacialShells += 1
                    continue
                }
            }

            // Upper eyelashes: thin horizontal band y in [143.9, 145.0], |x| in [1.0, 6.5], z in [8.0, 12.0]
            if count >= 200 && count <= 500 &&
               minP.y >= 143.9 && maxP.y <= 145.0 &&
               (maxP.y - minP.y) < 0.7 &&
               minP.z >= 8.0 && maxP.z <= 12.0 {
                if minP.x > 1.0 && maxP.x <= 6.5 {
                    roleByRoot[root] = .leftUpperLash
                    foundFacialShells += 1
                    continue
                } else if maxP.x < -1.0 && minP.x >= -6.5 {
                    roleByRoot[root] = .rightUpperLash
                    foundFacialShells += 1
                    continue
                }
            }

            // Outer eyelash corners: narrow outer x band |x| in [4.0, 6.5], y in [143.0, 144.8], z in [8.0, 11.2]
            if count >= 140 && count <= 360 &&
               minP.y >= 143.0 && maxP.y <= 144.8 &&
               minP.z >= 8.0 && maxP.z <= 11.2 {
                if minP.x > 4.0 && maxP.x <= 6.5 {
                    roleByRoot[root] = .leftOuterLash
                    foundFacialShells += 1
                    continue
                } else if maxP.x < -4.0 && minP.x >= -6.5 {
                    roleByRoot[root] = .rightOuterLash
                    foundFacialShells += 1
                    continue
                }
            }

            // Eye surfaces (sclera + anime iris): y span > 1.2 cm inside [142.2, 145.4], |x| <= 6.5, z >= 8.0
            if count >= 60 && count <= 240 &&
               minP.y >= 142.2 && maxP.y <= 145.4 &&
               (maxP.y - minP.y) >= 1.2 &&
               minP.z >= 8.0 && maxP.z <= 12.0 {
                if minP.x > 1.0 && maxP.x <= 6.5 {
                    roleByRoot[root] = .leftEye
                    foundFacialShells += 1
                    continue
                } else if maxP.x < -1.0 && minP.x >= -6.5 {
                    roleByRoot[root] = .rightEye
                    foundFacialShells += 1
                    continue
                }
            }
        }

        // Require at least brows + eyes + mouth to confirm this is Mushroom's real facial mesh.
        guard foundFacialShells >= 5 else {
            return nil
        }

        // Map every expanded mesh vertex to its facial shell role.
        var vertRoles = [FacialShellRole](repeating: .none, count: vertCount)
        for i in 0..<vertCount {
            let u = vertToUnique[i]
            if u >= 0 {
                vertRoles[i] = roleByRoot[find(u)] ?? .none
            }
        }

        // 4. Synthesize all 9 ARKit additive blendshape targets!
        // In SceneKit `.additive` calculationMode, each morph target stores pure `(dx, dy, dz)` vertex
        // deltas, preserving the base mesh's smooth shading normals and composing all 9 weights cleanly!
        var targets: [SCNGeometry] = []
        targets.reserveCapacity(BlendshapeKey.allCases.count)

        for key in BlendshapeKey.allCases {
            var deltas = [Float](repeating: 0, count: vertCount * 3)
            for i in 0..<vertCount {
                let role = vertRoles[i]
                if role == .none || role == .glasses { continue }
                let d = computeDelta(for: key, role: role, pos: positions[i])
                if d.x != 0 || d.y != 0 || d.z != 0 {
                    deltas[i * 3] = d.x
                    deltas[i * 3 + 1] = d.y
                    deltas[i * 3 + 2] = d.z
                }
            }

            let deltaSource = deltas.withUnsafeBytes { bytes in
                SCNGeometrySource(
                    data: Data(bytes),
                    semantic: .vertex,
                    vectorCount: vertCount,
                    usesFloatComponents: true,
                    componentsPerVector: 3,
                    bytesPerComponent: MemoryLayout<Float>.size,
                    dataOffset: 0,
                    dataStride: MemoryLayout<Float>.size * 3
                )
            }
            let targetGeom = SCNGeometry(sources: [deltaSource], elements: nil)
            targetGeom.name = key.rawValue
            targets.append(targetGeom)
        }

        let morpher = SCNMorpher()
        morpher.calculationMode = .additive
        morpher.targets = targets
        for idx in 0..<targets.count {
            morpher.setWeight(0.0, forTargetAt: idx)
        }
        meshNode.morpher = morpher

        let mouthCenter: SIMD3<Float>?
        if let m = mouthStats, m.uniqueCount > 0 {
            mouthCenter = m.sumP / Float(m.uniqueCount)
        } else {
            mouthCenter = SIMD3<Float>(0.0, 138.82, 12.08)
        }

        return SynthesisResult(meshNode: meshNode, morpher: morpher, mouthCenterWorldCM: mouthCenter)
    }

    private static func computeDelta(
        for key: BlendshapeKey,
        role: FacialShellRole,
        pos p: SIMD3<Float>
    ) -> SIMD3<Float> {
        switch key {
        case .eyeBlinkLeft:
            return blinkDelta(role: role, pos: p, isLeft: true)
        case .eyeBlinkRight:
            return blinkDelta(role: role, pos: p, isLeft: false)
        case .browInnerUp:
            guard role == .leftBrow || role == .rightBrow else { return .zero }
            // Inner corner |x| ~ 1.8 lifts strongly; outer corner |x| ~ 6.0 lifts gently.
            let innerT = clamp01(1.0 - (abs(p.x) - 1.75) / 4.25)
            let lift = 0.25 + 0.72 * innerT
            // Forehead slopes slightly forward as y increases; nudge +Z so brow stays flush on skin.
            let zFollow = 0.14 + 0.24 * innerT
            return SIMD3<Float>(0, lift, zFollow)

        case .browDownLeft:
            guard role == .leftBrow else { return .zero }
            let innerT = clamp01(1.0 - (p.x - 1.75) / 4.25)
            return SIMD3<Float>(-0.22 * innerT, -(0.28 + 0.78 * innerT), 0.22 * innerT)

        case .browDownRight:
            guard role == .rightBrow else { return .zero }
            let innerT = clamp01(1.0 - (-p.x - 1.75) / 4.25)
            return SIMD3<Float>(0.22 * innerT, -(0.28 + 0.78 * innerT), 0.22 * innerT)

        case .mouthSmileLeft:
            guard role == .mouthLine else { return .zero }
            let t = clamp01((p.x + 0.15) / 2.08)
            let curve = t * t
            return SIMD3<Float>(0.42 * t, 0.78 * curve, -0.18 * curve)

        case .mouthSmileRight:
            guard role == .mouthLine else { return .zero }
            let t = clamp01((-p.x + 0.15) / 2.08)
            let curve = t * t
            return SIMD3<Float>(-0.42 * t, 0.78 * curve, -0.18 * curve)

        case .mouthFunnel:
            guard role == .mouthLine else { return .zero }
            let centerWeight = clamp01(1.0 - (abs(p.x) / 2.0))
            return SIMD3<Float>(-0.46 * p.x, 0.16 * centerWeight, 0.07 * centerWeight)

        case .jawOpen:
            if role == .mouthLine {
                // Lift center of the upper mouth outline subtly to frame the flush anime open-mouth interior.
                let centerWeight = clamp01(1.0 - (abs(p.x) / 2.1))
                return SIMD3<Float>(-0.10 * p.x, 0.14 * centerWeight, 0.04 * centerWeight)
            }
            if role == .headSkin {
                // Gentle lower-chin opening below mouth (y in [135.2, 138.2], |x| < 3.4, z > 9.0)
                if p.y >= 135.0 && p.y <= 138.3 && abs(p.x) < 3.5 && p.z > 8.8 {
                    let yW = smoothCosineFalloff(abs(p.y - 136.6) / 1.7)
                    let xW = smoothCosineFalloff(abs(p.x) / 3.5)
                    let zW = smoothCosineFalloff(max(0, (11.6 - p.z) / 2.8))
                    let w = yW * xW * zW
                    if w > 0 {
                        return SIMD3<Float>(0, -0.48 * w, -0.08 * w)
                    }
                }
            }
            return .zero
        }
    }

    private static func blinkDelta(role: FacialShellRole, pos p: SIMD3<Float>, isLeft: Bool) -> SIMD3<Float> {
        let upperLash: FacialShellRole = isLeft ? .leftUpperLash : .rightUpperLash
        let outerLash: FacialShellRole = isLeft ? .leftOuterLash : .rightOuterLash
        let eyeRole: FacialShellRole = isLeft ? .leftEye : .rightEye

        let closedY: Float = 143.30
        let eyeCenterX: Float = isLeft ? 4.0 : -4.0

        if role == upperLash {
            // Sweep upper eyelash smoothly downward into a cute curved closed-eye arc.
            let normX = min(1.0, abs(p.x - eyeCenterX) / 2.05)
            let archDip = 0.24 * (1.0 - normX * normX)
            let targetY = closedY - archDip
            // Keep eyelash flush on the slightly rounder lower cheek/lid contour (behind glasses at z=12.24).
            return SIMD3<Float>(0, targetY - p.y, 0.22 * (1.0 - 0.35 * normX))
        }

        if role == outerLash {
            return SIMD3<Float>(0, -0.72, 0.08)
        }

        if role == eyeRole {
            // Collapse sclera & iris vertically into the closed lash line and tuck cleanly behind face skin
            // so zero stray sclera edges peek out during full blink.
            let targetY = closedY + (p.y - closedY) * 0.03
            return SIMD3<Float>(0, targetY - p.y, -0.68)
        }

        return .zero
    }
}

// MARK: - Flush Hidden-When-Closed Anime Open-Mouth Overlay (For TTS Lip-Sync & Surprised)

/// Lightweight curved anime mouth-opening patch attached directly to `mixamorig_Head` at Mushroom's
/// exact calibrated mouth position. Completely hidden (`isHidden = true`) when mouth is closed
/// (`jawOpen < 0.03 && mouthFunnel < 0.12`), so her stock anime face is 100% pure at rest, and
/// opens seamlessly beneath her real painted mouth line during TTS lip-sync or `.surprised`!
final class FlushAnimeMouthOverlay {
    static let rootNodeName = "MushroomFlushMouthOverlay"

    let rootNode: SCNNode
    let cavityNode: SCNNode
    let tongueNode: SCNNode
    let rimNode: SCNNode

    private let baseLocalPosition: SIMD3<Float>
    private let baseLocalOrientation: simd_quatf

    init(mouthAnchorLocalPos: SIMD3<Float>, headLocalOrientation: simd_quatf) {
        self.baseLocalPosition = mouthAnchorLocalPos
        self.baseLocalOrientation = headLocalOrientation

        let root = SCNNode()
        root.name = Self.rootNodeName
        root.simdPosition = mouthAnchorLocalPos
        root.simdOrientation = headLocalOrientation
        root.isHidden = true
        self.rootNode = root

        // Curved, matte anime mouth interior (zero specular glare!)
        let rimMat = Self.makeMatteMaterial(
            color: NSColor(calibratedRed: 0.18, green: 0.07, blue: 0.09, alpha: 1.0)
        )
        let cavityMat = Self.makeMatteMaterial(
            color: NSColor(calibratedRed: 0.34, green: 0.11, blue: 0.15, alpha: 1.0)
        )
        let tongueMat = Self.makeMatteMaterial(
            color: NSColor(calibratedRed: 0.88, green: 0.48, blue: 0.54, alpha: 1.0)
        )

        // Build a gently curved thin ellipsoidal shell (conforms smoothly to Mushroom's lower face contour).
        let rimGeom = Self.makeCurvedMouthPatch(width: 1.0, height: 1.0, curveRadius: 8.5, material: rimMat)
        let rim = SCNNode(geometry: rimGeom)
        rim.name = "FaceRig_MouthRim"
        rim.simdPosition = SIMD3<Float>(0, 0, -0.01)
        root.addChildNode(rim)
        self.rimNode = rim

        let cavityGeom = Self.makeCurvedMouthPatch(width: 0.90, height: 0.88, curveRadius: 8.5, material: cavityMat)
        let cavity = SCNNode(geometry: cavityGeom)
        cavity.name = "FaceRig_MouthCavity"
        cavity.simdPosition = SIMD3<Float>(0, 0, 0.025)
        root.addChildNode(cavity)
        self.cavityNode = cavity

        let tongueGeom = Self.makeCurvedMouthPatch(width: 0.66, height: 0.44, curveRadius: 8.5, material: tongueMat)
        let tongue = SCNNode(geometry: tongueGeom)
        tongue.name = "FaceRig_Tongue"
        tongue.simdPosition = SIMD3<Float>(0, -0.22, 0.05)
        tongue.isHidden = true
        root.addChildNode(tongue)
        self.tongueNode = tongue
    }

    private static func makeMatteMaterial(color: NSColor) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = color
        mat.isDoubleSided = false
        return mat
    }

    /// Creates a flat-shaded-free, curved oval patch that wraps flush around the lower face surface
    /// (zero bulbous sphere protrusion in 3/4 side view!).
    private static func makeCurvedMouthPatch(
        width: Float,
        height: Float,
        curveRadius: Float,
        material: SCNMaterial
    ) -> SCNGeometry {
        let segments = 24
        var verts: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var indices: [UInt16] = []

        // Center vertex
        verts.append(SIMD3<Float>(0, 0, 0))
        normals.append(SIMD3<Float>(0, 0, 1))

        let rx = width * 0.5
        let ry = height * 0.5
        for i in 0..<segments {
            let theta = (Float(i) / Float(segments)) * 2.0 * Float.pi
            let x = cos(theta) * rx
            let y = sin(theta) * ry
            // Slight cylindrical wrap backward in -Z to match lower cheek curvature, plus gentle chin taper.
            let zWrap = -(x * x) / (2.0 * curveRadius) - max(0, -y) * 0.14
            verts.append(SIMD3<Float>(x, y, zWrap))
            normals.append(simd_normalize(SIMD3<Float>(x / curveRadius, 0.08, 1.0)))
        }

        for i in 0..<segments {
            let next = (i + 1) % segments
            indices.append(0)
            indices.append(UInt16(1 + i))
            indices.append(UInt16(1 + next))
        }

        let vSrc = verts.withUnsafeBytes { bytes in
            SCNGeometrySource(
                data: Data(bytes),
                semantic: .vertex,
                vectorCount: verts.count,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<SIMD3<Float>>.stride
            )
        }
        let nSrc = normals.withUnsafeBytes { bytes in
            SCNGeometrySource(
                data: Data(bytes),
                semantic: .normal,
                vectorCount: normals.count,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<SIMD3<Float>>.stride
            )
        }
        let el = indices.withUnsafeBytes { bytes in
            SCNGeometryElement(
                data: Data(bytes),
                primitiveType: .triangles,
                primitiveCount: segments,
                bytesPerIndex: MemoryLayout<UInt16>.size
            )
        }
        let geom = SCNGeometry(sources: [vSrc, nSrc], elements: [el])
        geom.materials = [material]
        return geom
    }

    func apply(weights: [BlendshapeKey: Float]) {
        let jaw = clamp01(weights[.jawOpen] ?? 0)
        let funnel = clamp01(weights[.mouthFunnel] ?? 0)
        let smile = 0.5 * (clamp01(weights[.mouthSmileLeft] ?? 0) + clamp01(weights[.mouthSmileRight] ?? 0))

        // Effective opening combines speech/surprised jawOpen + rounded funnel.
        let openAmount = max(jaw, funnel * 0.58)
        if openAmount < 0.08 {
            rootNode.isHidden = true
            return
        }

        rootNode.isHidden = false

        // Smooth anime proportions (cm): ~2.25 cm wide x up to ~1.50 cm tall when wide open,
        // narrowing to a cute ~1.25 cm round "o" when mouthFunnel is high.
        let widthCM = max(0.90, (2.25 + 0.40 * smile) * (1.0 - 0.42 * funnel))
        let heightCM = min(1.55, max(0.22, openAmount * 1.45 + funnel * 0.22))

        // Anchor top edge right beneath her painted mouth line (y expands downward along the chin contour).
        let centerDropY = -heightCM * 0.44
        let localDrop = baseLocalOrientation.act(SIMD3<Float>(0, centerDropY, 0.04))
        rootNode.simdPosition = baseLocalPosition + localDrop
        rootNode.simdScale = SIMD3<Float>(widthCM, heightCM, 1.0)

        let showTongue = openAmount > 0.28
        tongueNode.isHidden = !showTongue
        if showTongue {
            let tVis = clamp01((openAmount - 0.25) / 0.75)
            tongueNode.simdPosition = SIMD3<Float>(0, -0.22, 0.05)
            tongueNode.simdScale = SIMD3<Float>(0.85 + 0.15 * tVis, 0.65 + 0.35 * tVis, 1.0)
        }
    }
}

// MARK: - Minimal Procedural Fallback Rig (Only for Bare/Abstract Non-Mushroom Test Nodes)

/// Fallback rig used ONLY when attaching to a bare/primitive skeleton that has neither
/// authored `SCNMorpher` blendshapes nor Mushroom's facial mesh shells (or when explicitly forced).
final class ProceduralFaceRig {
    static let rootNodeName = "MushroomProceduralFaceRig"

    let rootNode: SCNNode
    let leftUpperEyelid: SCNNode
    let rightUpperEyelid: SCNNode
    let leftBrowNode: SCNNode
    let rightBrowNode: SCNNode
    let lowerLipNode: SCNNode

    private let leftBrowPos = SIMD3<Float>(3.1, 11.8, 10.6)
    private let rightBrowPos = SIMD3<Float>(-3.1, 11.8, 10.6)

    init() {
        let root = SCNNode()
        root.name = Self.rootNodeName
        self.rootNode = root

        let darkMat = SCNMaterial()
        darkMat.lightingModel = .constant
        darkMat.diffuse.contents = NSColor(calibratedRed: 0.20, green: 0.14, blue: 0.16, alpha: 1.0)

        let leftLid = SCNNode(geometry: SCNCapsule(capRadius: 0.18, height: 2.2))
        leftLid.name = "FaceRig_LeftUpperEyelid"
        leftLid.geometry?.materials = [darkMat]
        leftLid.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        leftLid.simdPosition = SIMD3<Float>(3.2, 10.2, 10.5)
        root.addChildNode(leftLid)
        self.leftUpperEyelid = leftLid

        let rightLid = SCNNode(geometry: SCNCapsule(capRadius: 0.18, height: 2.2))
        rightLid.name = "FaceRig_RightUpperEyelid"
        rightLid.geometry?.materials = [darkMat]
        rightLid.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        rightLid.simdPosition = SIMD3<Float>(-3.2, 10.2, 10.5)
        root.addChildNode(rightLid)
        self.rightUpperEyelid = rightLid

        let leftBrow = SCNNode(geometry: SCNCapsule(capRadius: 0.16, height: 2.2))
        leftBrow.name = "FaceRig_LeftBrow"
        leftBrow.geometry?.materials = [darkMat]
        leftBrow.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        leftBrow.simdPosition = leftBrowPos
        root.addChildNode(leftBrow)
        self.leftBrowNode = leftBrow

        let rightBrow = SCNNode(geometry: SCNCapsule(capRadius: 0.16, height: 2.2))
        rightBrow.name = "FaceRig_RightBrow"
        rightBrow.geometry?.materials = [darkMat]
        rightBrow.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        rightBrow.simdPosition = rightBrowPos
        root.addChildNode(rightBrow)
        self.rightBrowNode = rightBrow

        let lowerLip = SCNNode(geometry: SCNCapsule(capRadius: 0.18, height: 2.4))
        lowerLip.name = "FaceRig_LowerLip"
        lowerLip.geometry?.materials = [darkMat]
        lowerLip.simdOrientation = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 0, 1))
        lowerLip.simdPosition = SIMD3<Float>(0, 5.2, 11.8)
        root.addChildNode(lowerLip)
        self.lowerLipNode = lowerLip
    }

    func apply(weights: [BlendshapeKey: Float]) {
        let blinkL = clamp01(weights[.eyeBlinkLeft] ?? 0)
        let blinkR = clamp01(weights[.eyeBlinkRight] ?? 0)
        let jaw = clamp01(weights[.jawOpen] ?? 0)
        let browUp = clamp01(weights[.browInnerUp] ?? 0)
        let browDownL = clamp01(weights[.browDownLeft] ?? 0)
        let browDownR = clamp01(weights[.browDownRight] ?? 0)

        leftUpperEyelid.simdPosition = SIMD3<Float>(3.2, 10.2 - 1.0 * blinkL, 10.5)
        rightUpperEyelid.simdPosition = SIMD3<Float>(-3.2, 10.2 - 1.0 * blinkR, 10.5)
        leftBrowNode.simdPosition = SIMD3<Float>(leftBrowPos.x, leftBrowPos.y + 0.9 * browUp - 0.7 * browDownL, leftBrowPos.z)
        rightBrowNode.simdPosition = SIMD3<Float>(rightBrowPos.x, rightBrowPos.y + 0.9 * browUp - 0.7 * browDownR, rightBrowPos.z)
        lowerLipNode.simdPosition = SIMD3<Float>(0, 5.2 - 1.2 * jaw, 11.8)
    }
}

// MARK: - FaceExpressionController

/// Phase 3 facial animation controller for Mushroom:
/// - Drives existing SceneKit `SCNMorpher` ARKit/VRM blendshapes when present on the loaded character.
/// - On morph-less Mushroom (`assets/mushroom/character.dae`), automatically synthesizes real runtime
///   additive `SCNMorpher` blendshapes directly onto her actual anime brows, eyelashes, eye shells,
///   and mouth line (leaving her glasses 100% untouched!) + attaches a flush hidden-when-closed anime
///   open-mouth interior to `mixamorig_Head` for expressive TTS lip-sync with zero floating geometry.
/// - Runs natural automatic blinking (2.5–5.5 s randomized intervals, double-blinks, 120 ms curve),
///   a smooth 7-state emotion expression machine, and real-time TTS audio lip-sync (RMS + `AVAudioPCMBuffer`).
///
/// Thread-safe (`@unchecked Sendable`): `setEmotion`, `triggerBlink`, `updateAudioAmplitude`, and
/// `updateAudioBuffer` can be invoked from any thread while `update(deltaTime:)` runs on SceneKit's render loop.
public final class FaceExpressionController: @unchecked Sendable {
    private struct MorphTargetBinding {
        let morpher: SCNMorpher
        let targetIndex: Int
    }

    private enum BlinkPhase {
        case waiting(remainingSec: Float)
        case blinking(elapsedSec: Float, pendingDouble: Bool)
        case doubleGap(remainingSec: Float)
    }

    public let config: FaceExpressionConfig

    private let lock = NSLock()
    private var rng: SplitMix64RNG

    // SceneKit bindings
    private var morphBindings: [BlendshapeKey: [MorphTargetBinding]] = [:]
    private var usesSynthesizedMorphTargets: Bool = false
    private weak var synthesizedMorphMeshNode: SCNNode?
    private var flushMouthOverlay: FlushAnimeMouthOverlay?
    private var proceduralRig: ProceduralFaceRig?
    private weak var attachedHeadNode: SCNNode?
    private var eyeGazeOffset: SIMD2<Float> = .zero

    // Emotion state machine
    private var targetEmotion: FacialEmotion = .neutral
    private var targetEmotionIntensity: Float = 1.0
    private var currentEmotionWeights: [BlendshapeKey: Float] = FaceExpressionController.zeroWeightDict()

    // Automatic blink state machine
    private var blinkPhase: BlinkPhase
    private var currentBlinkWeight: Float = 0.0
    public private(set) var completedBlinkCount: Int = 0
    public private(set) var doubleBlinkCount: Int = 0

    // Real-time TTS lip-sync envelope follower
    private var targetAudioRMS: Float = 0.0
    private var targetSpectralBrightness: Float = 0.45
    private var timeSinceLastAudioUpdate: Float = 999.0
    private var lipSyncEnvelope: Float = 0.0
    private var smoothedBrightness: Float = 0.45
    private var currentVisemes = VisemeWeights()

    // Latest evaluated full snapshot
    private var lastSnapshot: FaceExpressionSnapshot

    public init(config: FaceExpressionConfig = .default) {
        self.config = config
        let seed = config.randomSeed ?? UInt64.random(in: 1...UInt64.max)
        var generator = SplitMix64RNG(seed: seed)
        let firstInterval = generator.nextFloat(in: config.minBlinkIntervalSec...config.maxBlinkIntervalSec)
        self.rng = generator
        self.blinkPhase = .waiting(remainingSec: firstInterval)
        self.lastSnapshot = FaceExpressionSnapshot(
            weights: FaceExpressionController.zeroWeightDict(),
            visemes: VisemeWeights(),
            activeEmotion: .neutral,
            emotionIntensity: 1.0,
            blinkWeight: 0.0,
            isBlinking: false,
            lipSyncEnvelope: 0.0,
            isSpeaking: false,
            boundMorphTargetCount: 0,
            usesProceduralFaceRig: false,
            usesSynthesizedMorphTargets: false
        )
    }

    public convenience init(
        characterRoot: SCNNode,
        headBoneName: String = "mixamorig_Head",
        config: FaceExpressionConfig = .default
    ) {
        self.init(config: config)
        _ = attach(to: characterRoot, headBoneName: headBoneName)
    }

    // MARK: - SceneKit Attachment

    /// Inspects `characterRoot` for ARKit-compatible `SCNMorpher` blendshapes.
    /// If none are authored yet, automatically synthesizes runtime `SCNMorpher` ARKit blendshapes directly
    /// onto Mushroom's real facial mesh shells (`Ch29Mesh`) + attaches a flush hidden-when-closed anime
    /// mouth interior onto `mixamorig_Head` (falling back to a minimal procedural rig only on bare test nodes).
    @discardableResult
    public func attach(
        to characterRoot: SCNNode,
        headBoneName: String = "mixamorig_Head",
        forceProceduralFallback: Bool = false
    ) -> FaceAttachmentResult {
        lock.lock()
        defer { lock.unlock() }

        detachLocked()

        // 1. Locate `mixamorig_Head` (or fall back to `characterRoot` if absent).
        let headNode = characterRoot.childNode(withName: headBoneName, recursively: true)
            ?? (characterRoot.name == headBoneName ? characterRoot : nil)
        self.attachedHeadNode = headNode

        // 2. Scan hierarchy for any pre-authored SCNMorpher with matching ARKit/VRM blendshape targets.
        var bindings = Self.discoverMorphBindings(in: characterRoot)

        // 3. If no pre-authored morph targets exist (e.g. stock `assets/mushroom/character.dae`),
        // synthesize real runtime additive SCNMorpher blendshapes directly on Mushroom's facial shells!
        if bindings.isEmpty && !forceProceduralFallback {
            if let synth = MushroomMorphSynthesizer.synthesizeIfSupported(on: characterRoot) {
                self.usesSynthesizedMorphTargets = true
                self.synthesizedMorphMeshNode = synth.meshNode
                bindings = Self.discoverMorphBindings(in: characterRoot)

                // Attach the flush, hidden-when-closed anime mouth interior directly at Mushroom's real mouth.
                if let parentHead = headNode ?? synth.meshNode.parent,
                   let mouthWorldCM = synth.mouthCenterWorldCM {
                    parentHead.childNode(withName: FlushAnimeMouthOverlay.rootNodeName, recursively: false)?
                        .removeFromParentNode()

                    // Use SCNSkinner's exact `boneInverseBindTransforms * baseGeometryBindTransform` so
                    // the flush mouth overlay sits at 0.0 mm offset directly on top of the skinned face
                    // surface across every head pose and camera angle!
                    let meshToHeadBind: simd_float4x4
                    if let skinner = synth.meshNode.skinner,
                       let boneIdx = skinner.bones.firstIndex(where: { $0 === parentHead || $0.name == parentHead.name }),
                       let ibms = skinner.boneInverseBindTransforms,
                       boneIdx < ibms.count {
                        let headIBM = simd_float4x4(ibms[boneIdx].scnMatrix4Value)
                        let baseBind = simd_float4x4(skinner.baseGeometryBindTransform)
                        meshToHeadBind = headIBM * baseBind
                    } else {
                        meshToHeadBind = Self.relativeTransform(of: parentHead, relativeTo: characterRoot).inverse
                    }

                    let mouthH = meshToHeadBind * SIMD4<Float>(mouthWorldCM.x, mouthWorldCM.y - 0.04, mouthWorldCM.z + 0.06, 1.0)
                    let mouthLocal = SIMD3<Float>(mouthH.x, mouthH.y, mouthH.z)
                    let rot3 = simd_float3x3(
                        SIMD3<Float>(meshToHeadBind.columns.0.x, meshToHeadBind.columns.0.y, meshToHeadBind.columns.0.z),
                        SIMD3<Float>(meshToHeadBind.columns.1.x, meshToHeadBind.columns.1.y, meshToHeadBind.columns.1.z),
                        SIMD3<Float>(meshToHeadBind.columns.2.x, meshToHeadBind.columns.2.y, meshToHeadBind.columns.2.z)
                    )
                    let headLocalFacing = simd_normalize(simd_quatf(rot3))
                    let overlay = FlushAnimeMouthOverlay(
                        mouthAnchorLocalPos: mouthLocal,
                        headLocalOrientation: headLocalFacing
                    )
                    parentHead.addChildNode(overlay.rootNode)
                    self.flushMouthOverlay = overlay
                }
            }
        }

        self.morphBindings = bindings

        // 4. Only attach minimal procedural fallback if no morph targets exist at all (or forced).
        if bindings.isEmpty || forceProceduralFallback {
            let parentNode = headNode ?? characterRoot
            parentNode.childNode(withName: ProceduralFaceRig.rootNodeName, recursively: false)?.removeFromParentNode()
            let rig = ProceduralFaceRig()
            parentNode.addChildNode(rig.rootNode)
            self.proceduralRig = rig
        }

        let summaryCounts = bindings.mapValues { $0.count }
        applyCurrentWeightsToSceneLocked(weights: lastSnapshot.weights)

        return FaceAttachmentResult(
            boundMorphTargets: summaryCounts,
            attachedHeadNodeName: headNode?.name,
            usesProceduralFaceRig: proceduralRig != nil,
            usesSynthesizedMorphTargets: usesSynthesizedMorphTargets
        )
    }

    /// Removes any attached flush mouth overlay, procedural face rig, and synthesized morpher bindings.
    public func detach() {
        lock.lock()
        defer { lock.unlock() }
        detachLocked()
    }

    private func detachLocked() {
        flushMouthOverlay?.rootNode.removeFromParentNode()
        flushMouthOverlay = nil
        proceduralRig?.rootNode.removeFromParentNode()
        proceduralRig = nil
        if usesSynthesizedMorphTargets {
            synthesizedMorphMeshNode?.morpher = nil
        }
        synthesizedMorphMeshNode = nil
        usesSynthesizedMorphTargets = false
        morphBindings.removeAll()
        attachedHeadNode = nil
    }

    private static func discoverMorphBindings(in root: SCNNode) -> [BlendshapeKey: [MorphTargetBinding]] {
        var bindings: [BlendshapeKey: [MorphTargetBinding]] = [:]
        root.enumerateHierarchy { node, _ in
            guard let morpher = node.morpher, !morpher.targets.isEmpty else { return }
            // Enforce at most ONE winning target per (morpher, BlendshapeKey) using exact-name
            // then alias priority order, preventing 2x/4x additive over-driving when an avatar
            // carries both ARKit keys (e.g. `jawOpen`, `mouthFunnel`) and Oculus/VRM viseme
            // aliases (`viseme_aa`, `mouthPucker`, `viseme_O`, `viseme_U`) on the same mesh!
            var bestForMorpher: [BlendshapeKey: (priority: Int, targetIndex: Int)] = [:]
            for (idx, targetGeom) in morpher.targets.enumerated() {
                guard let rawName = targetGeom.name, !rawName.isEmpty else { continue }
                if let match = Self.matchBlendshapeKeyWithPriority(name: rawName) {
                    if let existing = bestForMorpher[match.key], existing.priority <= match.priority {
                        continue
                    }
                    bestForMorpher[match.key] = (priority: match.priority, targetIndex: idx)
                }
            }
            for (key, best) in bestForMorpher {
                bindings[key, default: []].append(MorphTargetBinding(morpher: morpher, targetIndex: best.targetIndex))
            }
        }
        return bindings
    }

    private static func relativeTransform(of node: SCNNode, relativeTo ancestor: SCNNode) -> simd_float4x4 {
        var chain: [SCNNode] = []
        var cur: SCNNode? = node
        while let c = cur, c !== ancestor {
            chain.append(c)
            cur = c.parent
        }
        var m = matrix_identity_float4x4
        for c in chain.reversed() {
            m = m * c.simdTransform
        }
        return m
    }

    // MARK: - Emotion Control

    /// Sets the target facial emotion and optional intensity in [0, 1].
    /// Blendshape weights interpolate smoothly toward the new emotion over subsequent `update(deltaTime:)` calls.
    public func setEmotion(_ emotion: FacialEmotion, intensity: Float = 1.0) {
        lock.lock()
        defer { lock.unlock() }
        targetEmotion = emotion
        targetEmotionIntensity = clamp01(intensity)
    }

    /// Convenience helper accepting style strings (e.g. `"excited"`, `"thinking"`, `"curious"`).
    public func setEmotion(style: String, intensity: Float = 1.0) {
        setEmotion(FacialEmotion.from(style: style), intensity: intensity)
    }

    /// Optional normalized eye gaze offset in [-1, 1] x [-1, 1].
    public func setEyeGazeOffset(_ offset: SIMD2<Float>) {
        lock.lock()
        defer { lock.unlock() }
        eyeGazeOffset = SIMD2<Float>(
            min(1, max(-1, offset.x)),
            min(1, max(-1, offset.y))
        )
    }

    // MARK: - Blink Control

    /// Manually triggers a natural blink (or double-blink), e.g. on rapid gaze shift or startle.
    public func triggerBlink(double: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        blinkPhase = .blinking(elapsedSec: 0, pendingDouble: double)
    }

    // MARK: - Real-Time TTS Audio Lip-Sync

    /// Feeds a real-time RMS audio amplitude (typically in [0, 1]) from TTS playback or microphone tap.
    /// Preserves the most recent spectral brightness estimate so callers may wire both
    /// `updateAudioBuffer(_:)` and `updateAudioAmplitude(rms:)` simultaneously without clobbering visemes.
    public func updateAudioAmplitude(rms: Float) {
        lock.lock()
        defer { lock.unlock() }
        targetAudioRMS = rms.isFinite ? max(0, rms) : 0
        timeSinceLastAudioUpdate = 0
    }

    /// Feeds a live `AVAudioPCMBuffer` from TTS playback (float32, int16, or int32),
    /// computing RMS amplitude and lightweight zero-crossing spectral brightness for viseme shaping.
    public func updateAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else {
            updateAudioFeatures(rms: 0, spectralBrightness: 0.45)
            return
        }

        let channelCount = max(1, Int(buffer.format.channelCount))
        var sumSquares: Double = 0
        var totalSamples: Int = 0
        var zeroCrossings: Int = 0

        if let floatData = buffer.floatChannelData {
            for ch in 0..<channelCount {
                let ptr = floatData[ch]
                var prev = ptr[0]
                for i in 0..<frameLength {
                    let s = ptr[i]
                    sumSquares += Double(s * s)
                    if ch == 0 && i > 0 {
                        if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) {
                            zeroCrossings += 1
                        }
                        prev = s
                    }
                }
                totalSamples += frameLength
            }
        } else if let int16Data = buffer.int16ChannelData {
            let scale = 1.0 / Float(Int16.max)
            for ch in 0..<channelCount {
                let ptr = int16Data[ch]
                var prev = Float(ptr[0]) * scale
                for i in 0..<frameLength {
                    let s = Float(ptr[i]) * scale
                    sumSquares += Double(s * s)
                    if ch == 0 && i > 0 {
                        if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) {
                            zeroCrossings += 1
                        }
                        prev = s
                    }
                }
                totalSamples += frameLength
            }
        } else if let int32Data = buffer.int32ChannelData {
            let scale = 1.0 / Float(Int32.max)
            for ch in 0..<channelCount {
                let ptr = int32Data[ch]
                var prev = Float(ptr[0]) * scale
                for i in 0..<frameLength {
                    let s = Float(ptr[i]) * scale
                    sumSquares += Double(s * s)
                    if ch == 0 && i > 0 {
                        if (s >= 0 && prev < 0) || (s < 0 && prev >= 0) {
                            zeroCrossings += 1
                        }
                        prev = s
                    }
                }
                totalSamples += frameLength
            }
        }

        guard totalSamples > 0 else {
            updateAudioFeatures(rms: 0, spectralBrightness: 0.45)
            return
        }

        let rms = Float(sqrt(sumSquares / Double(totalSamples)))
        let sampleRate = max(8000.0, buffer.format.sampleRate)
        let zcrHz = (Double(zeroCrossings) / Double(max(1, frameLength - 1))) * (sampleRate * 0.5)
        let brightness = clamp01(Float((zcrHz - 350.0) / 2800.0))

        updateAudioFeatures(rms: rms, spectralBrightness: brightness)
    }

    /// Immediately silences lip-sync target amplitude (e.g. when TTS playback finishes or is cancelled).
    public func resetAudioLipSync() {
        lock.lock()
        defer { lock.unlock() }
        targetAudioRMS = 0
        timeSinceLastAudioUpdate = config.lipSyncHoldTimeoutSec + 1.0
    }

    private func updateAudioFeatures(rms: Float, spectralBrightness: Float) {
        lock.lock()
        defer { lock.unlock() }
        targetAudioRMS = rms.isFinite ? max(0, rms) : 0
        targetSpectralBrightness = clamp01(spectralBrightness.isFinite ? spectralBrightness : 0.45)
        timeSinceLastAudioUpdate = 0
    }

    // MARK: - Frame Update

    /// Advances blinking, emotion interpolation, and lip-sync envelope following by `dt` seconds,
    /// pushes final weights to any bound `SCNMorpher`s, flush mouth overlay, and/or fallback rig.
    @discardableResult
    public func update(deltaTime rawDt: Float) -> FaceExpressionSnapshot {
        let dt = rawDt.isFinite ? min(0.1, max(0.0, rawDt)) : 0.0

        lock.lock()
        defer { lock.unlock() }

        stepBlinkLocked(dt: dt)
        stepEmotionLocked(dt: dt)
        stepLipSyncLocked(dt: dt)

        let finalWeights = compositeWeightsLocked()
        applyCurrentWeightsToSceneLocked(weights: finalWeights)

        let totalMorphs = morphBindings.values.reduce(0) { $0 + $1.count }
        let snapshot = FaceExpressionSnapshot(
            weights: finalWeights,
            visemes: currentVisemes,
            activeEmotion: targetEmotion,
            emotionIntensity: targetEmotionIntensity,
            blinkWeight: currentBlinkWeight,
            isBlinking: currentBlinkWeight > 0.01,
            lipSyncEnvelope: lipSyncEnvelope,
            isSpeaking: lipSyncEnvelope > 0.04,
            boundMorphTargetCount: totalMorphs,
            usesProceduralFaceRig: proceduralRig != nil,
            usesSynthesizedMorphTargets: usesSynthesizedMorphTargets
        )
        lastSnapshot = snapshot
        return snapshot
    }

    /// Returns the most recently evaluated facial snapshot without advancing simulation time.
    public var currentSnapshot: FaceExpressionSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return lastSnapshot
    }

    // MARK: - Internal State Machine Steps

    private func stepBlinkLocked(dt: Float) {
        guard dt > 0 else { return }

        switch blinkPhase {
        case .waiting(let remaining):
            let next = remaining - dt
            if next <= 0 {
                let doDouble = rng.nextUnitFloat() < config.doubleBlinkProbability
                blinkPhase = .blinking(elapsedSec: -next, pendingDouble: doDouble)
                currentBlinkWeight = Self.evaluateBlinkCurve(elapsed: -next, duration: config.blinkDurationSec)
            } else {
                blinkPhase = .waiting(remainingSec: next)
                currentBlinkWeight = 0
            }

        case .blinking(let elapsed, let pendingDouble):
            let nextElapsed = elapsed + dt
            if nextElapsed >= config.blinkDurationSec {
                completedBlinkCount += 1
                currentBlinkWeight = 0
                if pendingDouble {
                    doubleBlinkCount += 1
                    blinkPhase = .doubleGap(remainingSec: config.doubleBlinkGapSec)
                } else {
                    let nextInterval = rng.nextFloat(in: config.minBlinkIntervalSec...config.maxBlinkIntervalSec)
                    blinkPhase = .waiting(remainingSec: nextInterval)
                }
            } else {
                blinkPhase = .blinking(elapsedSec: nextElapsed, pendingDouble: pendingDouble)
                currentBlinkWeight = Self.evaluateBlinkCurve(elapsed: nextElapsed, duration: config.blinkDurationSec)
            }

        case .doubleGap(let remaining):
            let next = remaining - dt
            if next <= 0 {
                blinkPhase = .blinking(elapsedSec: -next, pendingDouble: false)
                currentBlinkWeight = Self.evaluateBlinkCurve(elapsed: -next, duration: config.blinkDurationSec)
            } else {
                blinkPhase = .doubleGap(remainingSec: next)
                currentBlinkWeight = 0
            }
        }
    }

    /// Asymmetric smooth 120 ms blink curve: fast close (~42%), brief closed peak (~12%), smooth open (~46%).
    static func evaluateBlinkCurve(elapsed: Float, duration: Float) -> Float {
        guard duration > 0 else { return 0 }
        let u = clamp01(elapsed / duration)
        if u < 0.42 {
            let t = u / 0.42
            return smoothstep(t)
        } else if u < 0.54 {
            return 1.0
        } else {
            let t = (u - 0.54) / 0.46
            return 1.0 - smoothstep(t)
        }
    }

    private func stepEmotionLocked(dt: Float) {
        let preset = Self.emotionPreset(for: targetEmotion)
        let alpha = dt > 0 ? (1.0 - exp(-config.emotionBlendRate * dt)) : 0.0
        for key in BlendshapeKey.allCases {
            let desired = (preset[key] ?? 0) * targetEmotionIntensity
            let prev = currentEmotionWeights[key] ?? 0
            currentEmotionWeights[key] = prev + (desired - prev) * alpha
        }
    }

    private func stepLipSyncLocked(dt: Float) {
        timeSinceLastAudioUpdate += dt
        let activeRMS: Float = (timeSinceLastAudioUpdate <= config.lipSyncHoldTimeoutSec) ? targetAudioRMS : 0.0

        let aboveFloor = max(0, activeRMS - config.lipSyncNoiseFloorRMS)
        let rawTarget = aboveFloor * config.lipSyncGain
        let targetEnv = clamp01(tanh(rawTarget))

        let tau = (targetEnv > lipSyncEnvelope) ? config.lipSyncAttackSec : config.lipSyncReleaseSec
        let alpha = dt > 0 ? (1.0 - exp(-dt / max(1e-4, tau))) : 0.0
        lipSyncEnvelope = clamp01(lipSyncEnvelope + (targetEnv - lipSyncEnvelope) * alpha)
        if lipSyncEnvelope < 0.002 && targetEnv == 0 {
            lipSyncEnvelope = 0
        }

        let bAlpha = dt > 0 ? (1.0 - exp(-dt / 0.06)) : 0.0
        smoothedBrightness = clamp01(smoothedBrightness + (targetSpectralBrightness - smoothedBrightness) * bAlpha)

        if lipSyncEnvelope < 0.02 {
            currentVisemes = VisemeWeights(aa: 0, oo: 0, ee: 0, sil: 1.0)
        } else {
            let ooBias = clamp01(1.0 - smoothedBrightness * 1.65)
            let eeBias = clamp01((smoothedBrightness - 0.45) * 1.8)
            let aaBias = clamp01(1.0 - 0.55 * ooBias - 0.55 * eeBias)
            currentVisemes = VisemeWeights(
                aa: clamp01(lipSyncEnvelope * (0.45 + 0.55 * aaBias)),
                oo: clamp01(lipSyncEnvelope * ooBias * 0.85),
                ee: clamp01(lipSyncEnvelope * eeBias * 0.70),
                sil: clamp01(1.0 - lipSyncEnvelope)
            )
        }
    }

    private func compositeWeightsLocked() -> [BlendshapeKey: Float] {
        var out = currentEmotionWeights

        let baseBlinkL = out[.eyeBlinkLeft] ?? 0
        let baseBlinkR = out[.eyeBlinkRight] ?? 0
        out[.eyeBlinkLeft] = clamp01(max(baseBlinkL, currentBlinkWeight))
        out[.eyeBlinkRight] = clamp01(max(baseBlinkR, currentBlinkWeight))

        let lipJaw = clamp01(lipSyncEnvelope * 0.92)
        let baseJaw = out[.jawOpen] ?? 0
        out[.jawOpen] = clamp01(max(baseJaw, lipJaw))

        let baseFunnel = out[.mouthFunnel] ?? 0
        out[.mouthFunnel] = clamp01(baseFunnel + currentVisemes.oo * 0.65)

        let smileDamp = 1.0 - 0.35 * lipJaw
        let eeSpread = currentVisemes.ee * 0.25
        out[.mouthSmileLeft] = clamp01((out[.mouthSmileLeft] ?? 0) * smileDamp + eeSpread)
        out[.mouthSmileRight] = clamp01((out[.mouthSmileRight] ?? 0) * smileDamp + eeSpread)

        return out
    }

    private func applyCurrentWeightsToSceneLocked(weights: [BlendshapeKey: Float]) {
        if !morphBindings.isEmpty {
            for (key, targets) in morphBindings {
                let w = CGFloat(clamp01(weights[key] ?? 0))
                for binding in targets {
                    binding.morpher.setWeight(w, forTargetAt: binding.targetIndex)
                }
            }
        }

        flushMouthOverlay?.apply(weights: weights)
        proceduralRig?.apply(weights: weights)
    }

    // MARK: - Emotion Presets & Helpers

    static func emotionPreset(for emotion: FacialEmotion) -> [BlendshapeKey: Float] {
        switch emotion {
        case .neutral:
            return [
                .mouthSmileLeft: 0.06,
                .mouthSmileRight: 0.06,
            ]
        case .happy:
            return [
                .mouthSmileLeft: 0.90,
                .mouthSmileRight: 0.90,
                .browInnerUp: 0.22,
            ]
        case .curious:
            return [
                .browInnerUp: 0.58,
                .browDownRight: 0.14,
                .mouthFunnel: 0.24,
                .mouthSmileLeft: 0.18,
            ]
        case .surprised:
            return [
                .browInnerUp: 0.92,
                .jawOpen: 0.48,
                .mouthFunnel: 0.36,
            ]
        case .sleepy:
            return [
                .eyeBlinkLeft: 0.48,
                .eyeBlinkRight: 0.48,
                .browDownLeft: 0.18,
                .browDownRight: 0.18,
            ]
        case .focused:
            return [
                .browDownLeft: 0.62,
                .browDownRight: 0.62,
                .eyeBlinkLeft: 0.12,
                .eyeBlinkRight: 0.12,
            ]
        case .proud:
            return [
                .mouthSmileLeft: 0.76,
                .mouthSmileRight: 0.54,
                .browInnerUp: 0.32,
                .eyeBlinkLeft: 0.14,
                .eyeBlinkRight: 0.14,
            ]
        }
    }

    static func matchBlendshapeKey(name: String) -> BlendshapeKey? {
        matchBlendshapeKeyWithPriority(name: name)?.key
    }

    static func matchBlendshapeKeyWithPriority(name: String) -> (key: BlendshapeKey, priority: Int)? {
        let normalized = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "_")
        let leaf = normalized.split(separator: ".").last.map(String.init) ?? normalized

        for key in BlendshapeKey.allCases {
            if leaf == key.rawValue.lowercased() {
                return (key, 0)
            }
            if let aliasIdx = key.aliases.firstIndex(of: leaf) {
                return (key, aliasIdx + 1)
            }
        }
        return nil
    }

    private static func zeroWeightDict() -> [BlendshapeKey: Float] {
        var dict: [BlendshapeKey: Float] = [:]
        for key in BlendshapeKey.allCases {
            dict[key] = 0
        }
        return dict
    }
}

@inline(__always)
private func clamp01(_ value: Float) -> Float {
    min(1.0, max(0.0, value))
}

@inline(__always)
private func smoothstep(_ t: Float) -> Float {
    let x = clamp01(t)
    return x * x * (3.0 - 2.0 * x)
}

@inline(__always)
private func smoothCosineFalloff(_ normDist: Float) -> Float {
    if normDist >= 1.0 { return 0.0 }
    if normDist <= 0.0 { return 1.0 }
    return 0.5 * (1.0 + cos(Float.pi * normDist))
}
