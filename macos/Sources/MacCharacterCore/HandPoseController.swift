import Foundation
import SceneKit
import simd

/// Left or right hand selector for independent hand pose control.
public enum HandSide: String, CaseIterable, Codable, Sendable {
    case left = "Left"
    case right = "Right"
}

/// The five digits of each hand matching Mixamo naming in `assets/mushroom/character.dae`.
public enum Finger: String, CaseIterable, Codable, Sendable {
    case thumb = "Thumb"
    case index = "Index"
    case middle = "Middle"
    case ring = "Ring"
    case pinky = "Pinky"
}

/// Expressive hand pose presets smoothly interpolated across all 40 finger bones.
public enum HandPreset: String, CaseIterable, Codable, Sendable {
    case relaxed
    case point
    case grabLedge
    case wave
    case fist
    case peace
    case openPalm
}

/// Per-finger curl deltas (radians around local +X, verified palm-inward on both hands in `character.dae`),
/// plus knuckle splay (radians around local +Z, mirrored cleanly across left/right) and axial twist (local +Y).
public struct FingerPose: Sendable, Equatable {
    /// Proximal phalanx (`*1`) curl delta in radians (+ curls inward toward palm, - extends straighter).
    public var curl1: Float
    /// Middle phalanx (`*2`) curl delta in radians.
    public var curl2: Float
    /// Distal phalanx (`*3`) curl delta in radians.
    public var curl3: Float
    /// Distal tip (`*4`) micro-curl delta in radians.
    public var curl4: Float
    /// MCP abduction/splay delta in radians (+ moves toward thumb side on both hands after side mirroring).
    public var splay: Float
    /// MCP axial roll/opposition delta in radians (primarily for thumb opposition).
    public var twist: Float

    public init(
        curl1: Float = 0,
        curl2: Float = 0,
        curl3: Float = 0,
        curl4: Float = 0,
        splay: Float = 0,
        twist: Float = 0
    ) {
        self.curl1 = curl1
        self.curl2 = curl2
        self.curl3 = curl3
        self.curl4 = curl4
        self.splay = splay
        self.twist = twist
    }

    public func curl(forSegment segment: Int) -> Float {
        switch segment {
        case 1: return curl1
        case 2: return curl2
        case 3: return curl3
        case 4: return curl4
        default: return 0
        }
    }

    public static let zero = FingerPose()
}

/// Complete 5-finger pose configuration for one hand (20 bones).
public struct HandConfiguration: Sendable, Equatable {
    public var thumb: FingerPose
    public var index: FingerPose
    public var middle: FingerPose
    public var ring: FingerPose
    public var pinky: FingerPose

    public init(
        thumb: FingerPose = .zero,
        index: FingerPose = .zero,
        middle: FingerPose = .zero,
        ring: FingerPose = .zero,
        pinky: FingerPose = .zero
    ) {
        self.thumb = thumb
        self.index = index
        self.middle = middle
        self.ring = ring
        self.pinky = pinky
    }

    public func pose(for finger: Finger) -> FingerPose {
        switch finger {
        case .thumb: return thumb
        case .index: return index
        case .middle: return middle
        case .ring: return ring
        case .pinky: return pinky
        }
    }

    /// Canonical anatomical configurations tuned across Mixamo (`mushroom`) and PBR (`human_v2`) rigs.
    public static func preset(_ preset: HandPreset) -> HandConfiguration {
        switch preset {
        case .relaxed:
            // Natural anatomical resting hand cascade (index lightly curved -> pinky most curved,
            // thumb resting softly forward/inward beside the index — zero stiff flat "paddle hands").
            return HandConfiguration(
                thumb:  FingerPose(curl1: 0.14, curl2: 0.20, curl3: 0.14, curl4: 0.02, splay: -0.08, twist: 0.24),
                index:  FingerPose(curl1: 0.20, curl2: 0.28, curl3: 0.16, curl4: 0.02, splay:  0.03, twist: 0.00),
                middle: FingerPose(curl1: 0.28, curl2: 0.38, curl3: 0.22, curl4: 0.03, splay:  0.00, twist: 0.00),
                ring:   FingerPose(curl1: 0.36, curl2: 0.46, curl3: 0.28, curl4: 0.04, splay: -0.03, twist: 0.00),
                pinky:  FingerPose(curl1: 0.44, curl2: 0.54, curl3: 0.34, curl4: 0.05, splay: -0.06, twist: 0.00)
            )

        case .point:
            // Index fully extended straight; middle, ring, pinky curled tightly; thumb folded against middle
            return HandConfiguration(
                thumb:  FingerPose(curl1:  0.52, curl2:  0.62, curl3:  0.48, curl4: 0.05, splay: -0.32, twist: 0.42),
                index:  FingerPose(curl1: -0.20, curl2: -0.30, curl3: -0.14, curl4: 0.00, splay:  0.02, twist: 0.00),
                middle: FingerPose(curl1:  1.10, curl2:  1.25, curl3:  0.85, curl4: 0.10, splay: -0.02, twist: 0.00),
                ring:   FingerPose(curl1:  1.15, curl2:  1.28, curl3:  0.90, curl4: 0.10, splay: -0.04, twist: 0.00),
                pinky:  FingerPose(curl1:  1.15, curl2:  1.25, curl3:  0.90, curl4: 0.10, splay: -0.06, twist: 0.00)
            )

        case .grabLedge:
            // Strong gripping hook on all 4 fingers with opposed clamping thumb
            return HandConfiguration(
                thumb:  FingerPose(curl1:  0.42, curl2:  0.55, curl3:  0.45, curl4: 0.05, splay:  0.18, twist: 0.35),
                index:  FingerPose(curl1:  0.55, curl2:  1.05, curl3:  0.92, curl4: 0.12, splay:  0.08, twist: 0.00),
                middle: FingerPose(curl1:  0.58, curl2:  1.08, curl3:  0.95, curl4: 0.12, splay:  0.02, twist: 0.00),
                ring:   FingerPose(curl1:  0.60, curl2:  1.08, curl3:  0.95, curl4: 0.12, splay: -0.04, twist: 0.00),
                pinky:  FingerPose(curl1:  0.62, curl2:  1.05, curl3:  0.92, curl4: 0.12, splay: -0.10, twist: 0.00)
            )

        case .wave:
            // Friendly open hand with extended, comfortably fanned fingers (natural un-hyperextended thumb)
            return HandConfiguration(
                thumb:  FingerPose(curl1: -0.04, curl2: -0.04, curl3: -0.02, curl4: 0.00, splay:  0.14, twist: -0.05),
                index:  FingerPose(curl1: -0.16, curl2: -0.26, curl3: -0.14, curl4: 0.00, splay:  0.20, twist:  0.00),
                middle: FingerPose(curl1: -0.20, curl2: -0.26, curl3: -0.24, curl4: 0.00, splay:  0.04, twist:  0.00),
                ring:   FingerPose(curl1: -0.24, curl2: -0.28, curl3: -0.24, curl4: 0.00, splay: -0.10, twist:  0.00),
                pinky:  FingerPose(curl1: -0.28, curl2: -0.24, curl3: -0.22, curl4: 0.00, splay: -0.24, twist:  0.00)
            )

        case .fist:
            // All four fingers tightly curled into palm with thumb tucked snugly across index/middle knuckles
            return HandConfiguration(
                thumb:  FingerPose(curl1:  0.72, curl2:  0.88, curl3:  0.72, curl4: 0.08, splay:  0.12, twist: 0.52),
                index:  FingerPose(curl1:  1.15, curl2:  1.30, curl3:  0.95, curl4: 0.12, splay:  0.00, twist: 0.00),
                middle: FingerPose(curl1:  1.18, curl2:  1.32, curl3:  0.98, curl4: 0.12, splay:  0.00, twist: 0.00),
                ring:   FingerPose(curl1:  1.20, curl2:  1.32, curl3:  0.98, curl4: 0.12, splay:  0.00, twist: 0.00),
                pinky:  FingerPose(curl1:  1.20, curl2:  1.30, curl3:  0.95, curl4: 0.12, splay:  0.00, twist: 0.00)
            )

        case .peace:
            // Index & middle extended in a V spread; ring & pinky tightly curled; thumb tucked over ring
            return HandConfiguration(
                thumb:  FingerPose(curl1:  0.58, curl2:  0.68, curl3:  0.52, curl4: 0.05, splay: -0.10, twist: 0.42),
                index:  FingerPose(curl1: -0.20, curl2: -0.30, curl3: -0.14, curl4: 0.00, splay:  0.24, twist: 0.00),
                middle: FingerPose(curl1: -0.22, curl2: -0.30, curl3: -0.26, curl4: 0.00, splay: -0.20, twist: 0.00),
                ring:   FingerPose(curl1:  1.15, curl2:  1.28, curl3:  0.90, curl4: 0.10, splay: -0.04, twist: 0.00),
                pinky:  FingerPose(curl1:  1.15, curl2:  1.25, curl3:  0.90, curl4: 0.10, splay: -0.06, twist: 0.00)
            )

        case .openPalm:
            // All five digits cleanly straightened and evenly spread (natural un-hyperextended thumb)
            return HandConfiguration(
                thumb:  FingerPose(curl1: -0.06, curl2: -0.05, curl3: -0.02, curl4: 0.00, splay:  0.20, twist: -0.06),
                index:  FingerPose(curl1: -0.18, curl2: -0.28, curl3: -0.16, curl4: 0.00, splay:  0.16, twist:  0.00),
                middle: FingerPose(curl1: -0.24, curl2: -0.28, curl3: -0.28, curl4: 0.00, splay:  0.02, twist:  0.00),
                ring:   FingerPose(curl1: -0.30, curl2: -0.32, curl3: -0.28, curl4: 0.00, splay: -0.10, twist:  0.00),
                pinky:  FingerPose(curl1: -0.34, curl2: -0.28, curl3: -0.26, curl4: 0.00, splay: -0.22, twist:  0.00)
            )
        }
    }
}

/// Identifies one of the 40 Mixamo finger bones in `assets/mushroom/character.dae`.
public struct FingerBoneKey: Hashable, Sendable {
    public let side: HandSide
    public let finger: Finger
    /// Segment index in `1...4`.
    public let segment: Int

    public init(side: HandSide, finger: Finger, segment: Int) {
        self.side = side
        self.finger = finger
        self.segment = segment
    }

    public var mixamoBoneName: String {
        "mixamorig_\(side.rawValue)Hand\(finger.rawValue)\(segment)"
    }

    /// Canonical rig-agnostic key (e.g. `"LeftHandIndex1"`) used in `SkeletonContract.finger_bones`.
    public var canonicalName: String {
        "\(side.rawValue)Hand\(finger.rawValue)\(segment)"
    }

    /// Candidate bone names across Mixamo, Ready Player Me / GLB / USDZ, VRM, and Unity Humanoid rigs.
    public var candidateBoneNames: [String] {
        let s = side.rawValue // "Left" / "Right"
        let sShort = (side == .left) ? "L" : "R"
        let f = finger.rawValue // "Thumb", "Index", "Middle", "Ring", "Pinky"
        let fVRM = (finger == .pinky) ? "Little" : f
        let segWord: String = {
            switch segment {
            case 1: return "Proximal"
            case 2: return "Intermediate"
            case 3: return "Distal"
            default: return "Tip"
            }
        }()
        return [
            "mixamorig_\(s)Hand\(f)\(segment)",
            "mixamorig:\(s)Hand\(f)\(segment)",
            "\(s)Hand\(f)\(segment)",
            "\(s)\(f)\(segment)",
            "\(s)\(fVRM)\(segWord)",
            "J_Bip_\(sShort)_\(fVRM)\(segment)",
            "\(f.lowercased())_0\(segment)_\(sShort.lowercased())",
            "\(s.lowercased())_\(f.lowercased())_\(segment)",
        ]
    }
}

/// Configurable finger hinge axes so `HandPoseController` works identically across Mixamo, RPM, VRM, and USDZ rigs.
public struct FingerAxisProfile: Sendable, Equatable {
    public var curlAxis: SIMD3<Float>
    public var splayAxis: SIMD3<Float>
    public var twistAxis: SIMD3<Float>
    public var leftCurlSign: Float
    public var rightCurlSign: Float
    public var leftSplaySign: Float
    public var rightSplaySign: Float

    public static let mixamoDefault = FingerAxisProfile(
        curlAxis: SIMD3<Float>(1, 0, 0),
        splayAxis: SIMD3<Float>(0, 0, 1),
        twistAxis: SIMD3<Float>(0, 1, 0),
        leftCurlSign: 1.0,
        rightCurlSign: 1.0,
        leftSplaySign: 1.0,
        rightSplaySign: -1.0
    )

    public static func from(contract: SkeletonContract?) -> FingerAxisProfile {
        guard let contract else { return .mixamoDefault }
        var p = FingerAxisProfile.mixamoDefault
        if let ca = contract.finger_curl_axis, ca.count == 3 {
            let v = SIMD3<Float>(ca[0], ca[1], ca[2])
            if simd_length(v) > 1e-4 { p.curlAxis = simd_normalize(v) }
        }
        if let sa = contract.finger_splay_axis, sa.count == 3 {
            let v = SIMD3<Float>(sa[0], sa[1], sa[2])
            if simd_length(v) > 1e-4 { p.splayAxis = simd_normalize(v) }
        }
        if let lcs = contract.finger_left_curl_sign { p.leftCurlSign = lcs }
        if let rcs = contract.finger_right_curl_sign { p.rightCurlSign = rcs }
        if let lss = contract.finger_left_splay_sign { p.leftSplaySign = lss }
        if let rss = contract.finger_right_splay_sign { p.rightSplaySign = rss }
        return p
    }
}

/// Drives all 40 finger bones in `assets/mushroom/character.dae` with smooth 60 Hz slerp
/// transitions between expressive presets, independently controllable per left/right hand.
public final class HandPoseController: @unchecked Sendable {
    /// Anatomical safety bounds for finger curl deltas (radians relative to bind pose).
    public static let fingerCurlRange: ClosedRange<Float> = -0.60...1.60
    /// Anatomical safety bounds for thumb curl deltas (radians relative to bind pose).
    public static let thumbCurlRange: ClosedRange<Float> = -0.65...1.35
    /// Anatomical safety bounds for MCP splay deltas (radians).
    public static let splayRange: ClosedRange<Float> = -0.75...0.75
    /// Anatomical safety bounds for MCP axial twist deltas (radians).
    public static let twistRange: ClosedRange<Float> = -0.85...0.85

    /// All 40 canonical finger bone keys (20 left + 20 right).
    public static let allBoneKeys: [FingerBoneKey] = {
        var keys: [FingerBoneKey] = []
        keys.reserveCapacity(40)
        for side in HandSide.allCases {
            for finger in Finger.allCases {
                for seg in 1...4 {
                    keys.append(FingerBoneKey(side: side, finger: finger, segment: seg))
                }
            }
        }
        return keys
    }()

    /// All 40 exact Mixamo bone names in `assets/mushroom/character.dae`.
    public static let allBoneNames: [String] = allBoneKeys.map(\.mixamoBoneName)

    private struct BoundBone {
        let key: FingerBoneKey
        let node: SCNNode?
        let restOrientation: simd_quatf
    }

    private struct HandState {
        var preset: HandPreset = .relaxed
        var configuration: HandConfiguration = .preset(.relaxed)
        var transitionTau: Float = 0.08
    }

    private let lock = NSLock()
    private var axisProfile: FingerAxisProfile = .mixamoDefault
    /// Scales `.relaxed` curl deltas cleanly for rigs whose bind pose is already partially curved (e.g. Mixamo Mushroom)
    /// vs flat-hand bind poses (e.g. `human_v2`, where scale = 1.0 gives the full anatomical cascade).
    private var relaxedCurlScale: Float = 1.0
    private var leftHand: HandState
    private var rightHand: HandState
    private var currentDeltas: [FingerBoneKey: simd_quatf]
    private var targetDeltas: [FingerBoneKey: simd_quatf]
    private var boundBones: [FingerBoneKey: BoundBone] = [:]
    private var _boundCount: Int = 0

    /// Creates a `HandPoseController`, optionally binding immediately to `characterRoot`.
    public init(
        characterRoot: SCNNode? = nil,
        contract: SkeletonContract? = nil,
        defaultTransitionTimeConstant: Float = 0.08
    ) {
        let profile = FingerAxisProfile.from(contract: contract)
        let relaxedConfig = HandConfiguration.preset(.relaxed)
        var initialDeltas: [FingerBoneKey: simd_quatf] = [:]
        initialDeltas.reserveCapacity(40)
        for key in Self.allBoneKeys {
            initialDeltas[key] = Self.computeLocalDeltaQuat(
                side: key.side,
                finger: key.finger,
                segment: key.segment,
                pose: relaxedConfig.pose(for: key.finger),
                profile: profile
            )
        }

        var left = HandState()
        left.transitionTau = max(0.0, defaultTransitionTimeConstant)
        var right = HandState()
        right.transitionTau = max(0.0, defaultTransitionTimeConstant)

        self.axisProfile = profile
        self.leftHand = left
        self.rightHand = right
        self.currentDeltas = initialDeltas
        self.targetDeltas = initialDeltas

        if let root = characterRoot {
            bind(to: root, contract: contract)
        }
    }

    /// Resolves finger bone `SCNNode`s under `characterRoot` (auto-discovering Mixamo, Ready Player Me,
    /// VRM, or explicit `SkeletonContract.finger_bones`), strips embedded animations, and captures bind rest poses.
    @discardableResult
    public func bind(to characterRoot: SCNNode, contract: SkeletonContract? = nil) -> Int {
        // Index all descendant nodes once (case-insensitive fallback) for fast universal discovery
        var nodesByExactName: [String: SCNNode] = [:]
        var nodesByLowerName: [String: SCNNode] = [:]
        characterRoot.enumerateHierarchy { node, _ in
            guard let name = node.name, !name.isEmpty else { return }
            if nodesByExactName[name] == nil { nodesByExactName[name] = node }
            let low = name.lowercased()
            if nodesByLowerName[low] == nil { nodesByLowerName[low] = node }
        }

        let explicitMap = contract?.finger_bones
        let newProfile = FingerAxisProfile.from(contract: contract)
        var resolved: [FingerBoneKey: BoundBone] = [:]
        resolved.reserveCapacity(40)
        var count = 0
        var bindMidCurlSumRad: Float = 0
        var bindMidCurlSamples: Int = 0

        for key in Self.allBoneKeys {
            var matchedNode: SCNNode? = nil
            if let explicitName = explicitMap?[key.canonicalName] ?? explicitMap?[key.mixamoBoneName] {
                matchedNode = nodesByExactName[explicitName] ?? nodesByLowerName[explicitName.lowercased()]
            }
            if matchedNode == nil {
                for candidate in key.candidateBoneNames {
                    if let hit = nodesByExactName[candidate] ?? nodesByLowerName[candidate.lowercased()] {
                        matchedNode = hit
                        break
                    }
                }
            }
            matchedNode?.removeAllAnimations()
            let rest = matchedNode.map { simd_normalize($0.simdOrientation) } ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            if matchedNode != nil {
                count += 1
                // Measure natural pre-existing bind curl on PIP (*2) joints of Index/Middle/Ring
                if key.segment == 2, (key.finger == .index || key.finger == .middle || key.finger == .ring) {
                    let ang = 2.0 * acos(min(1.0, max(-1.0, abs(rest.real))))
                    bindMidCurlSumRad += ang
                    bindMidCurlSamples += 1
                }
            }
            resolved[key] = BoundBone(key: key, node: matchedNode, restOrientation: rest)
        }

        // Flat-hand rigs (avg bind PIP < 6 deg, e.g. human_v2) get full 1.0 relaxed cascade;
        // Pre-curled Mixamo rigs (avg bind PIP ~18 deg, e.g. Mushroom) get gentle 0.30 refining cascade.
        let avgBindPipDeg: Float = bindMidCurlSamples > 0
            ? (bindMidCurlSumRad / Float(bindMidCurlSamples)) * 180.0 / .pi
            : 0
        let computedRelaxedScale = min(1.0, max(0.28, 1.0 - max(0, avgBindPipDeg - 5.0) / 18.0))

        lock.lock()
        self.axisProfile = newProfile
        self.relaxedCurlScale = computedRelaxedScale
        self.boundBones = resolved
        self._boundCount = count
        // Recompute target deltas against the updated axis profile & bind-pose relaxed scale
        for hand in HandSide.allCases {
            let handState = (hand == .left) ? leftHand : rightHand
            let cfg = Self.adjustedConfig(handState.configuration, preset: handState.preset, relaxedScale: computedRelaxedScale)
            for finger in Finger.allCases {
                let fp = cfg.pose(for: finger)
                for seg in 1...4 {
                    let key = FingerBoneKey(side: hand, finger: finger, segment: seg)
                    let q = Self.computeLocalDeltaQuat(
                        side: hand,
                        finger: finger,
                        segment: seg,
                        pose: fp,
                        profile: newProfile
                    )
                    targetDeltas[key] = q
                    // Start cleanly in the calibrated resting hand pose on initial bind
                    if handState.preset == .relaxed {
                        currentDeltas[key] = q
                    }
                }
            }
        }
        lock.unlock()
        return count
    }

    /// Number of finger bones successfully resolved on the SceneKit rig (40/40 on `character.dae`).
    public var boundBoneCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _boundCount
    }

    /// Names of any finger bones that failed to resolve on the bound rig.
    public var missingBoneNames: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Self.allBoneKeys.compactMap { key in
            boundBones[key]?.node == nil ? key.mixamoBoneName : nil
        }
    }

    /// Returns the currently targeted preset for `hand`.
    public func currentPreset(for hand: HandSide) -> HandPreset {
        lock.lock()
        defer { lock.unlock() }
        return hand == .left ? leftHand.preset : rightHand.preset
    }

    /// Sets the target preset for a single hand independently.
    public func setPreset(_ preset: HandPreset, for hand: HandSide, transitionTimeConstant: Float? = nil) {
        let config = HandConfiguration.preset(preset)
        setConfiguration(config, presetTag: preset, for: hand, transitionTimeConstant: transitionTimeConstant)
    }

    /// Sets both hands' presets in one call.
    public func setPresets(left: HandPreset, right: HandPreset, transitionTimeConstant: Float? = nil) {
        setPreset(left, for: .left, transitionTimeConstant: transitionTimeConstant)
        setPreset(right, for: .right, transitionTimeConstant: transitionTimeConstant)
    }

    /// Applies a custom `HandConfiguration` to a single hand independently.
    public func setConfiguration(
        _ config: HandConfiguration,
        for hand: HandSide,
        transitionTimeConstant: Float? = nil
    ) {
        let current = currentPreset(for: hand)
        setConfiguration(config, presetTag: current, for: hand, transitionTimeConstant: transitionTimeConstant)
    }

    private func setConfiguration(
        _ config: HandConfiguration,
        presetTag: HandPreset,
        for hand: HandSide,
        transitionTimeConstant: Float?
    ) {
        lock.lock()
        defer { lock.unlock() }
        switch hand {
        case .left:
            leftHand.preset = presetTag
            leftHand.configuration = config
            if let tau = transitionTimeConstant {
                leftHand.transitionTau = max(0, tau)
            }
        case .right:
            rightHand.preset = presetTag
            rightHand.configuration = config
            if let tau = transitionTimeConstant {
                rightHand.transitionTau = max(0, tau)
            }
        }

        let effectiveConfig = Self.adjustedConfig(config, preset: presetTag, relaxedScale: relaxedCurlScale)
        for finger in Finger.allCases {
            let fp = effectiveConfig.pose(for: finger)
            for seg in 1...4 {
                let key = FingerBoneKey(side: hand, finger: finger, segment: seg)
                targetDeltas[key] = Self.computeLocalDeltaQuat(
                    side: hand,
                    finger: finger,
                    segment: seg,
                    pose: fp,
                    profile: axisProfile
                )
            }
        }
    }

    private static func adjustedConfig(
        _ config: HandConfiguration,
        preset: HandPreset,
        relaxedScale: Float
    ) -> HandConfiguration {
        guard preset == .relaxed, relaxedScale < 0.999 else { return config }
        func scaleFinger(_ f: FingerPose) -> FingerPose {
            FingerPose(
                curl1: f.curl1 * relaxedScale,
                curl2: f.curl2 * relaxedScale,
                curl3: f.curl3 * relaxedScale,
                curl4: f.curl4 * relaxedScale,
                splay: f.splay * relaxedScale,
                twist: f.twist * relaxedScale
            )
        }
        return HandConfiguration(
            thumb: scaleFinger(config.thumb),
            index: scaleFinger(config.index),
            middle: scaleFinger(config.middle),
            ring: scaleFinger(config.ring),
            pinky: scaleFinger(config.pinky)
        )
    }

    /// Returns the current smoothed local delta quaternion for a specific finger bone.
    public func currentDeltaQuat(for side: HandSide, finger: Finger, segment: Int) -> simd_quatf {
        let key = FingerBoneKey(side: side, finger: finger, segment: segment)
        lock.lock()
        defer { lock.unlock() }
        return currentDeltas[key] ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    /// Returns the target local delta quaternion for a specific finger bone.
    public func targetDeltaQuat(for side: HandSide, finger: Finger, segment: Int) -> simd_quatf {
        let key = FingerBoneKey(side: side, finger: finger, segment: segment)
        lock.lock()
        defer { lock.unlock() }
        return targetDeltas[key] ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    }

    /// Snaps all 40 finger bones immediately to their active target presets without smoothing.
    public func applyImmediate() {
        var updates: [(SCNNode, simd_quatf)] = []
        updates.reserveCapacity(40)

        lock.lock()
        for key in Self.allBoneKeys {
            let target = targetDeltas[key] ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            currentDeltas[key] = target
            if let bound = boundBones[key], let node = bound.node {
                updates.append((node, simd_normalize(bound.restOrientation * target)))
            }
        }
        lock.unlock()

        for (node, orientation) in updates {
            node.simdOrientation = orientation
        }
    }

    /// Smoothly slerps all 40 finger bones toward their respective left/right target presets
    /// and writes the resulting local orientations to the bound SceneKit nodes.
    public func update(deltaTime dt: Float) {
        let safeDt = max(0, min(dt, 0.25))
        var updates: [(SCNNode, simd_quatf)] = []
        updates.reserveCapacity(40)

        lock.lock()
        let leftAlpha = Self.smoothingAlpha(dt: safeDt, tau: leftHand.transitionTau)
        let rightAlpha = Self.smoothingAlpha(dt: safeDt, tau: rightHand.transitionTau)

        for key in Self.allBoneKeys {
            let alpha = (key.side == .left) ? leftAlpha : rightAlpha
            let cur = currentDeltas[key] ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let dst = targetDeltas[key] ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            let next = Self.slerpShortest(cur, dst, t: alpha)
            currentDeltas[key] = next

            if let bound = boundBones[key], let node = bound.node {
                updates.append((node, simd_normalize(bound.restOrientation * next)))
            }
        }
        lock.unlock()

        for (node, orientation) in updates {
            node.simdOrientation = orientation
        }
    }

    /// Computes the anatomically clamped local delta quaternion for one finger segment.
    /// Verified directly on `assets/mushroom/character.dae`:
    /// - Local `+X` curls inward into the palm on BOTH Left and Right hands.
    /// - Local `+Z` splays toward thumb on Left hand and toward pinky on Right hand (mirrored by `sideSign`).
    /// - Local `+Y` twists along the bone axis (mirrored across Left/Right).
    public static func computeLocalDeltaQuat(
        side: HandSide,
        finger: Finger,
        segment: Int,
        pose: FingerPose,
        profile: FingerAxisProfile = .mixamoDefault
    ) -> simd_quatf {
        let curlBounds = (finger == .thumb) ? thumbCurlRange : fingerCurlRange
        let curlSign: Float = (side == .left) ? profile.leftCurlSign : profile.rightCurlSign
        let clampedCurl = min(curlBounds.upperBound, max(curlBounds.lowerBound, pose.curl(forSegment: segment))) * curlSign
        let qCurl = simd_quatf(angle: clampedCurl, axis: profile.curlAxis)

        guard segment == 1 else {
            return simd_normalize(qCurl)
        }

        let splaySign: Float = (side == .left) ? profile.leftSplaySign : profile.rightSplaySign
        let clampedSplay = min(splayRange.upperBound, max(splayRange.lowerBound, pose.splay)) * splaySign
        let clampedTwist = min(twistRange.upperBound, max(twistRange.lowerBound, pose.twist)) * splaySign

        let qSplay = simd_quatf(angle: clampedSplay, axis: profile.splayAxis)
        let qTwist = simd_quatf(angle: clampedTwist, axis: profile.twistAxis)
        return simd_normalize(qTwist * qSplay * qCurl)
    }

    @inline(__always)
    private static func smoothingAlpha(dt: Float, tau: Float) -> Float {
        if tau <= 1e-5 || dt <= 0 { return 1.0 }
        return min(1.0, max(0.0, 1.0 - exp(-dt / tau)))
    }

    @inline(__always)
    private static func slerpShortest(_ q0: simd_quatf, _ q1: simd_quatf, t: Float) -> simd_quatf {
        if t >= 0.9999 { return q1 }
        if t <= 0.0001 { return q0 }
        var target = q1
        if simd_dot(q0.vector, target.vector) < 0 {
            target = simd_quatf(vector: -target.vector)
        }
        return simd_normalize(simd_slerp(q0, target, t))
    }
}
