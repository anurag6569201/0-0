import Foundation
import simd

/// Canonical 22-joint pose frame produced at 30–60 Hz by ANY motor backend
/// (CoreML MacMotorNet, MuJoCo Stage 2 physics body, or live test stream).
public struct PoseFrame: Sendable {
    public var rootPositionMeters: SIMD3<Float>
    public var rootYawRadians: Float
    /// 22 canonical SMPL local joint quaternions (index 0 = pelvis .. 21 = right_wrist).
    public var smplQuaternions: [simd_quatf]
    /// Contact probabilities [L_ankle, L_toe, R_ankle, R_toe] in [0, 1].
    public var footContacts: SIMD4<Float>

    public static func neutralTpose(pelvisHeight: Float = 0.95) -> PoseFrame {
        PoseFrame(
            rootPositionMeters: SIMD3<Float>(0, pelvisHeight, 0),
            rootYawRadians: 0,
            smplQuaternions: Array(repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: 22),
            footContacts: SIMD4<Float>(1, 1, 1, 1)
        )
    }
}

public enum SurfaceMode: String, Codable, Sendable {
    case floor
    case windowTop = "window_top"
    case windowEdgeClimb = "window_edge_climb"
    case airborneJump = "airborne_jump"
    case inPlace = "in_place"

    public var oneHot: SIMD4<Float> {
        switch self {
        case .floor, .inPlace: return SIMD4<Float>(1, 0, 0, 0)
        case .windowTop: return SIMD4<Float>(0, 1, 0, 0)
        case .windowEdgeClimb: return SIMD4<Float>(0, 0, 1, 0)
        case .airborneJump: return SIMD4<Float>(0, 0, 0, 1)
        }
    }
}

public struct JointConstraint: Codable, Sendable, Equatable {
    public let joint: String
    /// Pelvis-local meters: +X left, +Y up, +Z forward.
    public let local_xyz: [Float]

    public init(joint: String, local_xyz: [Float]) {
        self.joint = joint
        self.local_xyz = local_xyz
    }
}

public struct MotorGoal: Sendable {
    public var motionPrompt: String
    public var style: String
    public var targetWorldMeters: SIMD3<Float>?
    public var surfaceMode: SurfaceMode
    /// Optional MaskedMimic-style sparse 3D body-part targets (e.g. custom yoga, ground swimming, exact pointing).
    public var jointConstraints: [JointConstraint]

    public init(
        motionPrompt: String,
        style: String = "neutral",
        targetWorldMeters: SIMD3<Float>? = nil,
        surfaceMode: SurfaceMode = .floor,
        jointConstraints: [JointConstraint] = []
    ) {
        self.motionPrompt = motionPrompt
        self.style = style
        self.targetWorldMeters = targetWorldMeters
        self.surfaceMode = surfaceMode
        self.jointConstraints = jointConstraints
    }
}

public protocol MotorBackend: AnyObject {
    func setGoal(_ goal: MotorGoal)
    func step(deltaTime: Float) -> PoseFrame
}

/// Day-0 zero-dependency procedural SMPL-22 backend so the app renders and responds
/// to Holo3.1 commands immediately even before CoreML weights are copied from MI300X.
public final class ProceduralSMPLBackend: MotorBackend {
    private var elapsed: Float = 0
    private var pelvisHeight: Float
    private var currentPos: SIMD3<Float>
    private var currentYaw: Float = 0
    private var goal = MotorGoal(motionPrompt: "neutral idle", surfaceMode: .inPlace)

    public init(pelvisHeight: Float = 0.95) {
        self.pelvisHeight = pelvisHeight
        self.currentPos = SIMD3<Float>(0, pelvisHeight, 0)
    }

    public func setGoal(_ goal: MotorGoal) {
        self.goal = goal
    }

    public func step(deltaTime dt: Float) -> PoseFrame {
        elapsed += dt
        var quats = Array(repeating: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), count: 22)

        // Relaxed natural arms-down offset from SMPL T-pose
        let relaxArm: Float = 1.15
        quats[16] = simd_quatf(angle: -relaxArm, axis: SIMD3<Float>(0, 0, 1))
        quats[17] = simd_quatf(angle:  relaxArm, axis: SIMD3<Float>(0, 0, 1))

        let prompt = goal.motionPrompt.lowercased()
        let isRunning = prompt.contains("run") || prompt.contains("jog") || prompt.contains("walk")
        let isJumping = prompt.contains("jump") || prompt.contains("leap")
        let isWaving = prompt.contains("wave") || prompt.contains("point")
        let isClimbing = prompt.contains("climb")

        // Subtle alive breathing on spine2/spine3
        let breath = sin(elapsed * 2.2) * 0.035
        quats[6] = simd_quatf(angle: breath, axis: SIMD3<Float>(1, 0, 0))
        quats[9] = simd_quatf(angle: breath * 0.8, axis: SIMD3<Float>(1, 0, 0))

        var contacts = SIMD4<Float>(1, 1, 1, 1)

        if isRunning {
            let freq: Float = prompt.contains("fast") || prompt.contains("sprint") ? 10.0 : 6.5
            let stride: Float = prompt.contains("walk") ? 0.42 : 0.72
            let s = sin(elapsed * freq)
            let c = cos(elapsed * freq)
            quats[1] = simd_quatf(angle:  s * stride, axis: SIMD3<Float>(1, 0, 0))
            quats[2] = simd_quatf(angle: -s * stride, axis: SIMD3<Float>(1, 0, 0))
            quats[4] = simd_quatf(angle: max(0, -c) * 0.9, axis: SIMD3<Float>(1, 0, 0))
            quats[5] = simd_quatf(angle: max(0,  c) * 0.9, axis: SIMD3<Float>(1, 0, 0))
            quats[16] = simd_quatf(angle: -relaxArm, axis: SIMD3<Float>(0, 0, 1)) * simd_quatf(angle: -s * 0.55, axis: SIMD3<Float>(1, 0, 0))
            quats[17] = simd_quatf(angle:  relaxArm, axis: SIMD3<Float>(0, 0, 1)) * simd_quatf(angle:  s * 0.55, axis: SIMD3<Float>(1, 0, 0))
            currentPos.y = pelvisHeight + abs(s) * 0.05
            contacts = SIMD4<Float>(s > 0 ? 0 : 1, s > 0 ? 0 : 1, s > 0 ? 1 : 0, s > 0 ? 1 : 0)
        } else if isJumping {
            let phase = (elapsed * 1.4).truncatingRemainder(dividingBy: 1.0)
            let arc = max(0, sin(phase * .pi))
            currentPos.y = pelvisHeight + arc * 0.45
            let tuck = arc * 0.65
            quats[1] = simd_quatf(angle: -tuck, axis: SIMD3<Float>(1, 0, 0))
            quats[2] = simd_quatf(angle: -tuck, axis: SIMD3<Float>(1, 0, 0))
            quats[4] = simd_quatf(angle: tuck * 1.4, axis: SIMD3<Float>(1, 0, 0))
            quats[5] = simd_quatf(angle: tuck * 1.4, axis: SIMD3<Float>(1, 0, 0))
            quats[16] = simd_quatf(angle: -0.35 + arc * 0.7, axis: SIMD3<Float>(0, 0, 1))
            quats[17] = simd_quatf(angle:  0.35 - arc * 0.7, axis: SIMD3<Float>(0, 0, 1))
            contacts = arc > 0.1 ? SIMD4<Float>(0, 0, 0, 0) : SIMD4<Float>(1, 1, 1, 1)
        } else if isClimbing {
            let s = sin(elapsed * 5.0)
            quats[16] = simd_quatf(angle: -0.25, axis: SIMD3<Float>(0, 0, 1)) * simd_quatf(angle: -1.4 + s * 0.45, axis: SIMD3<Float>(1, 0, 0))
            quats[17] = simd_quatf(angle:  0.25, axis: SIMD3<Float>(0, 0, 1)) * simd_quatf(angle: -1.4 - s * 0.45, axis: SIMD3<Float>(1, 0, 0))
            quats[1] = simd_quatf(angle: -0.7 - s * 0.35, axis: SIMD3<Float>(1, 0, 0))
            quats[2] = simd_quatf(angle: -0.7 + s * 0.35, axis: SIMD3<Float>(1, 0, 0))
            quats[4] = simd_quatf(angle: 1.0, axis: SIMD3<Float>(1, 0, 0))
            quats[5] = simd_quatf(angle: 1.0, axis: SIMD3<Float>(1, 0, 0))
            contacts = SIMD4<Float>(0, 0, 0, 0)
        } else if isWaving {
            let w = sin(elapsed * 8.0) * 0.35
            quats[17] = simd_quatf(angle: -0.9, axis: SIMD3<Float>(0, 0, 1))
            quats[19] = simd_quatf(angle: -0.6 + w, axis: SIMD3<Float>(0, 0, 1))
        } else {
            currentPos.y = pelvisHeight + breath * 0.15
        }

        // Smoothly steer toward targetWorldMeters if provided
        if let target = goal.targetWorldMeters {
            let delta = target - currentPos
            let horiz = SIMD2<Float>(delta.x, delta.z)
            let dist = simd_length(horiz)
            if dist > 0.03 {
                let speed: Float = isRunning ? 1.4 : 0.75
                let stepLen = min(dist, speed * dt)
                let dir = horiz / dist
                currentPos.x += dir.x * stepLen
                currentPos.z += dir.y * stepLen
                currentYaw = atan2(dir.x, dir.y)
            }
        }
        quats[0] = simd_quatf(angle: currentYaw, axis: SIMD3<Float>(0, 1, 0))

        return PoseFrame(
            rootPositionMeters: currentPos,
            rootYawRadians: currentYaw,
            smplQuaternions: quats,
            footContacts: contacts
        )
    }
}
