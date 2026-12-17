import AppKit
import CoreGraphics
import Foundation
import os
import SceneKit
import simd

/// Target mode for Mushroom's 60 Hz procedural Neck/Head gaze controller.
public enum GazeTarget: Sendable, Equatable {
    /// Follow the live macOS mouse cursor (`NSEvent.mouseLocation`).
    case cursor
    /// Look at an explicit 3D world-space point (meters, Y-up, +Z toward viewer).
    case worldPoint(SIMD3<Float>)
    /// Look at an explicit macOS AppKit screen point (bottom-left display coordinates).
    case screenPoint(CGPoint)
    /// Look at a Holo3.1 normalized `[0, 1000]` screen point (top-left origin).
    case normalizedScreenPoint(SIMD2<Float>)
    /// Direct target gaze angles (radians: +yaw looks left/+X, +pitch looks up/+Y).
    case angles(yawRadians: Float, pitchRadians: Float)
    /// Smoothly relax back to neutral forward gaze (0, 0).
    case neutral
}

/// Anatomical yaw, pitch, and roll limits for `mixamorig_Neck` + `mixamorig_Head`.
public struct GazeLimits: Sendable, Equatable {
    /// Maximum combined horizontal yaw magnitude (radians, default ±70°).
    public var maxYawRadians: Float
    /// Minimum combined vertical pitch (radians, negative = looking down, default -40°).
    public var minPitchRadians: Float
    /// Maximum combined vertical pitch (radians, positive = looking up, default +45°).
    public var maxPitchRadians: Float
    /// Fraction of total gaze carried by `mixamorig_Neck` (remainder goes to `mixamorig_Head`).
    public var neckShare: Float
    /// Maximum subtle ear-to-shoulder roll tilt coupled with horizontal gaze (radians, default ±8°).
    public var maxRollRadians: Float
    /// Roll coupling ratio relative to horizontal yaw.
    public var rollCoupling: Float
    /// Maximum gaze slew rate in radians/second to keep fast cursor flicks organic.
    public var maxAngularSpeedRadPerSec: Float

    public init(
        maxYawRadians: Float = 70.0 * .pi / 180.0,
        minPitchRadians: Float = -40.0 * .pi / 180.0,
        maxPitchRadians: Float = 45.0 * .pi / 180.0,
        neckShare: Float = 0.40,
        maxRollRadians: Float = 8.0 * .pi / 180.0,
        rollCoupling: Float = 0.10,
        maxAngularSpeedRadPerSec: Float = 8.0
    ) {
        self.maxYawRadians = abs(maxYawRadians)
        self.minPitchRadians = min(minPitchRadians, maxPitchRadians)
        self.maxPitchRadians = max(minPitchRadians, maxPitchRadians)
        self.neckShare = min(0.85, max(0.0, neckShare))
        self.maxRollRadians = abs(maxRollRadians)
        self.rollCoupling = rollCoupling
        self.maxAngularSpeedRadPerSec = max(0.1, maxAngularSpeedRadPerSec)
    }

    public var headShare: Float { 1.0 - neckShare }
    public var maxNeckYawRadians: Float { maxYawRadians * neckShare }
    public var maxHeadYawRadians: Float { maxYawRadians * headShare }
    public var minNeckPitchRadians: Float { minPitchRadians * neckShare }
    public var maxNeckPitchRadians: Float { maxPitchRadians * neckShare }
    public var minHeadPitchRadians: Float { minPitchRadians * headShare }
    public var maxHeadPitchRadians: Float { maxPitchRadians * headShare }
}

/// Snapshot of the current smoothed gaze angles and local delta quaternions.
public struct GazeState: Sendable, Equatable {
    public var totalYawRadians: Float
    public var totalPitchRadians: Float
    public var neckYawRadians: Float
    public var neckPitchRadians: Float
    public var neckRollRadians: Float
    public var headYawRadians: Float
    public var headPitchRadians: Float
    public var headRollRadians: Float
    public var neckDeltaQuat: simd_quatf
    public var headDeltaQuat: simd_quatf

    public static let neutral = GazeState(
        totalYawRadians: 0,
        totalPitchRadians: 0,
        neckYawRadians: 0,
        neckPitchRadians: 0,
        neckRollRadians: 0,
        headYawRadians: 0,
        headPitchRadians: 0,
        headRollRadians: 0,
        neckDeltaQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1),
        headDeltaQuat: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    )
}

/// 60 Hz procedural Neck (`mixamorig_Neck`) & Head (`mixamorig_Head`) gaze controller.
/// Tracks either the live macOS cursor (`NSEvent.mouseLocation`) or an explicit alert/UI
/// target point, layering smooth anatomically clamped deltas onto the base body pose.
public final class GazeController: @unchecked Sendable {
    public static let neckBoneName = "mixamorig_Neck"
    public static let headBoneName = "mixamorig_Head"
    public static let smplNeckJointIndex = 12
    public static let smplHeadJointIndex = 15

    public struct Config: Sendable {
        public var limits: GazeLimits
        /// Exponential smoothing time constant in seconds (default 0.085s for responsive, organic eye/head tracking).
        public var smoothingTimeConstant: Float
        /// Screen points per world meter (matches `WindowWorldModel.pointsPerMeter`).
        public var pointsPerMeter: CGFloat
        /// Virtual Z-depth (meters in front of Mushroom) where the desktop cursor/screen plane sits.
        public var screenPlaneZ: Float
        /// Height of Mushroom's eyes above pelvis root in meters (~0.45m on `character.dae`).
        public var eyeHeightAbovePelvisMeters: Float

        public init(
            limits: GazeLimits = GazeLimits(),
            smoothingTimeConstant: Float = 0.085,
            pointsPerMeter: CGFloat = 110.0,
            screenPlaneZ: Float = 1.6,
            eyeHeightAbovePelvisMeters: Float = 0.45
        ) {
            self.limits = limits
            self.smoothingTimeConstant = smoothingTimeConstant
            self.pointsPerMeter = pointsPerMeter
            self.screenPlaneZ = screenPlaneZ
            self.eyeHeightAbovePelvisMeters = eyeHeightAbovePelvisMeters
        }
    }

    private struct InternalState {
        var config: Config
        var target: GazeTarget
        var isEnabled: Bool
        var blendWeight: Float
        var currentYaw: Float
        var currentPitch: Float
        var currentState: GazeState
    }

    private let stateLock: OSAllocatedUnfairLock<InternalState>
    private let cursorLocationProvider: @Sendable () -> CGPoint
    private let screenBoundsProvider: @Sendable () -> CGRect

    public init(
        config: Config = Config(),
        initialTarget: GazeTarget = .cursor,
        cursorLocationProvider: (@Sendable () -> CGPoint)? = nil,
        screenBoundsProvider: (@Sendable () -> CGRect)? = nil
    ) {
        self.cursorLocationProvider = cursorLocationProvider ?? { NSEvent.mouseLocation }
        self.screenBoundsProvider = screenBoundsProvider ?? { CGDisplayBounds(CGMainDisplayID()) }
        self.stateLock = OSAllocatedUnfairLock(initialState: InternalState(
            config: config,
            target: initialTarget,
            isEnabled: true,
            blendWeight: 1.0,
            currentYaw: 0,
            currentPitch: 0,
            currentState: .neutral
        ))
    }

    /// Sets the active gaze target (`.cursor`, `.worldPoint`, `.screenPoint`, `.normalizedScreenPoint`, `.angles`, or `.neutral`).
    public func setTarget(_ target: GazeTarget) {
        stateLock.withLock { st in
            st.target = target
        }
    }

    /// Returns the active gaze target.
    public var target: GazeTarget {
        stateLock.withLock { $0.target }
    }

    /// Enables or disables gaze layering (when disabled, smoothly returns to neutral).
    public var isEnabled: Bool {
        get { stateLock.withLock { $0.isEnabled } }
        set { stateLock.withLock { $0.isEnabled = newValue } }
    }

    /// Overall layering blend weight in `[0, 1]`.
    public var blendWeight: Float {
        get { stateLock.withLock { $0.blendWeight } }
        set { stateLock.withLock { $0.blendWeight = min(1.0, max(0.0, newValue)) } }
    }

    /// Active anatomical limits.
    public var limits: GazeLimits {
        get { stateLock.withLock { $0.config.limits } }
        set { stateLock.withLock { $0.config.limits = newValue } }
    }

    /// Most recent computed `GazeState`.
    public var currentState: GazeState {
        stateLock.withLock { $0.currentState }
    }

    /// Resets smoothed gaze angles immediately to neutral forward.
    public func resetToNeutral() {
        stateLock.withLock { st in
            st.currentYaw = 0
            st.currentPitch = 0
            st.currentState = .neutral
        }
    }

    /// Computes anatomically clamped `(yaw, pitch)` in radians for a 3D world target relative to the character's head.
    public static func computeClampedAngles(
        targetWorld: SIMD3<Float>,
        characterRootPos: SIMD3<Float>,
        characterRootYaw: Float,
        eyeHeightAbovePelvis: Float,
        limits: GazeLimits
    ) -> (yaw: Float, pitch: Float) {
        let eyeOrigin = SIMD3<Float>(
            characterRootPos.x,
            characterRootPos.y + eyeHeightAbovePelvis,
            characterRootPos.z
        )
        let deltaWorld = targetWorld - eyeOrigin

        // Rotate world delta into character-local frame (+X left, +Y up, +Z forward)
        let cy = cos(-characterRootYaw)
        let sy = sin(-characterRootYaw)
        let localX = cy * deltaWorld.x + sy * deltaWorld.z
        let localZ = -sy * deltaWorld.x + cy * deltaWorld.z
        let localY = deltaWorld.y

        let horizDist = hypot(localX, localZ)
        let rawYaw: Float
        if horizDist < 1e-5 {
            rawYaw = 0
        } else {
            rawYaw = atan2(localX, localZ)
        }

        let rawPitch: Float
        if horizDist < 1e-5 && abs(localY) < 1e-5 {
            rawPitch = 0
        } else {
            rawPitch = atan2(localY, max(1e-4, horizDist))
        }

        let clampedYaw = min(limits.maxYawRadians, max(-limits.maxYawRadians, rawYaw))
        let clampedPitch = min(limits.maxPitchRadians, max(limits.minPitchRadians, rawPitch))
        return (clampedYaw, clampedPitch)
    }

    /// Steps the 60 Hz gaze controller and returns the updated `GazeState`.
    @discardableResult
    public func update(
        deltaTime dt: Float,
        characterRootPos: SIMD3<Float> = SIMD3<Float>(0, 0.95433, 0),
        characterRootYaw: Float = 0
    ) -> GazeState {
        let safeDt = max(0, min(dt, 0.25))

        let (cfg, activeTarget, enabled, weight) = stateLock.withLock { st in
            (st.config, st.target, st.isEnabled, st.blendWeight)
        }

        let desired: (yaw: Float, pitch: Float)
        if !enabled || weight <= 1e-4 {
            desired = (0, 0)
        } else {
            switch activeTarget {
            case .neutral:
                desired = (0, 0)

            case let .angles(yawRadians, pitchRadians):
                let y = min(cfg.limits.maxYawRadians, max(-cfg.limits.maxYawRadians, yawRadians.isFinite ? yawRadians : 0))
                let p = min(cfg.limits.maxPitchRadians, max(cfg.limits.minPitchRadians, pitchRadians.isFinite ? pitchRadians : 0))
                desired = (y, p)

            case let .worldPoint(worldPt):
                desired = Self.computeClampedAngles(
                    targetWorld: worldPt,
                    characterRootPos: characterRootPos,
                    characterRootYaw: characterRootYaw,
                    eyeHeightAbovePelvis: cfg.eyeHeightAbovePelvisMeters,
                    limits: cfg.limits
                )

            case .cursor:
                let pt = cursorLocationProvider()
                let bounds = screenBoundsProvider()
                let worldPt = Self.appKitScreenPointToWorld(
                    pt,
                    screenBounds: bounds,
                    pointsPerMeter: cfg.pointsPerMeter,
                    planeZ: characterRootPos.z + cfg.screenPlaneZ
                )
                desired = Self.computeClampedAngles(
                    targetWorld: worldPt,
                    characterRootPos: characterRootPos,
                    characterRootYaw: characterRootYaw,
                    eyeHeightAbovePelvis: cfg.eyeHeightAbovePelvisMeters,
                    limits: cfg.limits
                )

            case let .screenPoint(pt):
                let bounds = screenBoundsProvider()
                let worldPt = Self.appKitScreenPointToWorld(
                    pt,
                    screenBounds: bounds,
                    pointsPerMeter: cfg.pointsPerMeter,
                    planeZ: characterRootPos.z + cfg.screenPlaneZ
                )
                desired = Self.computeClampedAngles(
                    targetWorld: worldPt,
                    characterRootPos: characterRootPos,
                    characterRootYaw: characterRootYaw,
                    eyeHeightAbovePelvis: cfg.eyeHeightAbovePelvisMeters,
                    limits: cfg.limits
                )

            case let .normalizedScreenPoint(normXY):
                let bounds = screenBoundsProvider()
                let px = bounds.minX + CGFloat(normXY.x / 1000.0) * bounds.width
                // Holo3.1 normalized Y is top-left (0 = top, 1000 = bottom); convert to AppKit bottom-left Y.
                let py = bounds.maxY - CGFloat(normXY.y / 1000.0) * bounds.height
                let worldPt = Self.appKitScreenPointToWorld(
                    CGPoint(x: px, y: py),
                    screenBounds: bounds,
                    pointsPerMeter: cfg.pointsPerMeter,
                    planeZ: characterRootPos.z + cfg.screenPlaneZ
                )
                desired = Self.computeClampedAngles(
                    targetWorld: worldPt,
                    characterRootPos: characterRootPos,
                    characterRootYaw: characterRootYaw,
                    eyeHeightAbovePelvis: cfg.eyeHeightAbovePelvisMeters,
                    limits: cfg.limits
                )
            }
        }

        let weightedYaw = desired.yaw * weight
        let weightedPitch = desired.pitch * weight

        return stateLock.withLock { st in
            let limits = st.config.limits
            let tau = st.config.smoothingTimeConstant
            let alpha: Float = (tau <= 1e-5 || safeDt <= 0) ? 1.0 : min(1.0, 1.0 - exp(-safeDt / tau))
            let maxStep = limits.maxAngularSpeedRadPerSec * max(safeDt, 1.0 / 120.0)

            let rawYawStep = (weightedYaw - st.currentYaw) * alpha
            let rawPitchStep = (weightedPitch - st.currentPitch) * alpha

            let nextYaw = st.currentYaw + min(maxStep, max(-maxStep, rawYawStep))
            let nextPitch = st.currentPitch + min(maxStep, max(-maxStep, rawPitchStep))

            // Hard anatomical clamp invariant
            let clampedYaw = min(limits.maxYawRadians, max(-limits.maxYawRadians, nextYaw))
            let clampedPitch = min(limits.maxPitchRadians, max(limits.minPitchRadians, nextPitch))

            st.currentYaw = clampedYaw
            st.currentPitch = clampedPitch

            let state = Self.buildGazeState(yaw: clampedYaw, pitch: clampedPitch, limits: limits)
            st.currentState = state
            return state
        }
    }

    /// Layers the smoothed neck & head gaze deltas directly onto a canonical SMPL-22 `PoseFrame`
    /// (joint 12 = `mixamorig_Neck`, joint 15 = `mixamorig_Head`).
    public func apply(to pose: inout PoseFrame) {
        let state = currentState
        if pose.smplQuaternions.count > Self.smplNeckJointIndex {
            pose.smplQuaternions[Self.smplNeckJointIndex] = simd_normalize(
                pose.smplQuaternions[Self.smplNeckJointIndex] * state.neckDeltaQuat
            )
        }
        if pose.smplQuaternions.count > Self.smplHeadJointIndex {
            pose.smplQuaternions[Self.smplHeadJointIndex] = simd_normalize(
                pose.smplQuaternions[Self.smplHeadJointIndex] * state.headDeltaQuat
            )
        }
    }

    /// Layers the smoothed neck & head gaze deltas directly onto SceneKit `mixamorig_Neck` and `mixamorig_Head` nodes
    /// (intended to be called right after the base body pose sets their orientations for the current frame).
    public func applyToNodes(neckNode: SCNNode?, headNode: SCNNode?) {
        let state = currentState
        if let neck = neckNode {
            neck.simdOrientation = simd_normalize(neck.simdOrientation * state.neckDeltaQuat)
        }
        if let head = headNode {
            head.simdOrientation = simd_normalize(head.simdOrientation * state.headDeltaQuat)
        }
    }

    /// Converts an AppKit screen point (bottom-left origin) into 3D world meters matching `CharacterRuntime`.
    public static func appKitScreenPointToWorld(
        _ pt: CGPoint,
        screenBounds: CGRect,
        pointsPerMeter: CGFloat,
        planeZ: Float
    ) -> SIMD3<Float> {
        let safeScale = max(1.0, pointsPerMeter)
        let xMeters = Float((pt.x - screenBounds.midX) / safeScale)
        let yMeters = Float((pt.y - screenBounds.minY) / safeScale)
        return SIMD3<Float>(xMeters, max(0, yMeters), planeZ)
    }

    private static func buildGazeState(yaw: Float, pitch: Float, limits: GazeLimits) -> GazeState {
        let neckYaw = min(limits.maxNeckYawRadians, max(-limits.maxNeckYawRadians, yaw * limits.neckShare))
        let headYaw = min(limits.maxHeadYawRadians, max(-limits.maxHeadYawRadians, yaw * limits.headShare))

        let neckPitch = min(limits.maxNeckPitchRadians, max(limits.minNeckPitchRadians, pitch * limits.neckShare))
        let headPitch = min(limits.maxHeadPitchRadians, max(limits.minHeadPitchRadians, pitch * limits.headShare))

        let totalRoll = min(limits.maxRollRadians, max(-limits.maxRollRadians, -yaw * limits.rollCoupling))
        let neckRoll = totalRoll * limits.neckShare
        let headRoll = totalRoll * limits.headShare

        // Verified on character.dae:
        // Neck/Head local +X = left, +Y = up, +Z = forward.
        // +yaw around +Y turns +Z toward +X (left/screen-right).
        // -pitch around +X tilts +Z toward +Y (looking UP).
        let neckDelta = makeLocalDeltaQuat(yaw: neckYaw, pitch: neckPitch, roll: neckRoll)
        let headDelta = makeLocalDeltaQuat(yaw: headYaw, pitch: headPitch, roll: headRoll)

        return GazeState(
            totalYawRadians: neckYaw + headYaw,
            totalPitchRadians: neckPitch + headPitch,
            neckYawRadians: neckYaw,
            neckPitchRadians: neckPitch,
            neckRollRadians: neckRoll,
            headYawRadians: headYaw,
            headPitchRadians: headPitch,
            headRollRadians: headRoll,
            neckDeltaQuat: neckDelta,
            headDeltaQuat: headDelta
        )
    }

    @inline(__always)
    private static func makeLocalDeltaQuat(yaw: Float, pitch: Float, roll: Float) -> simd_quatf {
        let qYaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: -pitch, axis: SIMD3<Float>(1, 0, 0))
        let qRoll = simd_quatf(angle: roll, axis: SIMD3<Float>(0, 0, 1))
        return simd_normalize(qYaw * qPitch * qRoll)
    }
}
