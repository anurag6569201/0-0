import CoreGraphics

/// Sole-to-surface contact and gait matching.
/// Clip speeds are measured contact speeds from the retargeted Ch29 Mixamo clips
/// (model centimeters per second). Travel at scale `s` should be `clip * sqrt(s)`
/// with playback `travel / (clip * s)` so feet do not slide.
enum SurfaceContactGeometry {
    static let walkSpeed: CGFloat = 148
    static let textingWalkSpeed: CGFloat = 111
    static let slowRunSpeed: CGFloat = 330
    static let runSpeed: CGFloat = 523
    /// Measured hand-pull travel speed per second of `climbing-mid-in-place.dae` on Ch29.
    static let wallClimbClipSpeed: CGFloat = 54.1
    /// World travel implied by one rope-climb cycle on Ch29 (shorter arms than Akai).
    static let ropeClipSpeed: CGFloat = 36.0

    static func playbackRate(travelSpeed: CGFloat, clipSpeed: CGFloat, scale: CGFloat) -> CGFloat {
        let denom = clipSpeed * max(scale, 0.05)
        guard denom > 0.0001 else { return 1 }
        return travelSpeed / denom
    }

    static func verticalCorrection(soleY: CGFloat, rootY: CGFloat, surfaceY: CGFloat, scale: CGFloat) -> CGFloat {
        (surfaceY - rootY) / max(scale, 0.05) - soleY
    }

    static func supportCorrection(
        hand: CGPoint,
        soleY: CGFloat,
        edgeX: CGFloat,
        topY: CGFloat,
        feetWeight: CGFloat,
        pinHandY: Bool
    ) -> CGPoint {
        let t = min(max(feetWeight, 0), 1)
        let handDelta = CGPoint(x: edgeX - hand.x, y: pinHandY ? (topY - hand.y) : 0)
        let footDelta = CGPoint(x: 0, y: topY - soleY)
        return CGPoint(
            x: handDelta.x + (footDelta.x - handDelta.x) * t,
            y: handDelta.y + (footDelta.y - handDelta.y) * t
        )
    }
}
