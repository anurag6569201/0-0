import SceneKit
import simd

/// Two bones and the joint at their end, such as a leg.
///
/// Changes are made after the animation has set the pose and before it is drawn, so they show in the same
/// frame and are gone in the next one.
final class Limb {
    private let upper: SCNNode
    private let lower: SCNNode
    private let end: SCNNode
    private let writer = BoneWriter()

    init?(in body: SCNNode, upper: String, lower: String, end: String) {
        guard let upper = body.childNode(withName: upper, recursively: true),
              let lower = body.childNode(withName: lower, recursively: true),
              let end = body.childNode(withName: end, recursively: true) else { return nil }
        self.upper = upper
        self.lower = lower
        self.end = end
    }

    var rootPosition: simd_float3 { upper.presentation.simdWorldPosition }
    var endPosition: simd_float3 { end.presentation.simdWorldPosition }

    /// Bends the limb until its end is at `target`, or as near as it can get. The end keeps pointing the way
    /// the animation had it, apart from `turn`. `fold` is the way a knee points when the limb is straight.
    func reach(_ target: simd_float3, turn: simd_quatf, fold: simd_float3) {
        let a = rootPosition, b = lower.presentation.simdWorldPosition, c = endPosition
        let upperLength = simd_distance(a, b), lowerLength = simd_distance(b, c)
        let toEnd = c - a, toTarget = target - a
        guard upperLength > 0.01, lowerLength > 0.01, simd_length(toEnd) > 0.01, simd_length(toTarget) > 0.01 else { return }

        // Swing the whole limb towards the target, so the knee keeps pointing the same way.
        let swing = simd_quatf(from: simd_normalize(toEnd), to: simd_normalize(toTarget))
        let direction = simd_normalize(toTarget)
        let swungKnee = swing.act(b - a)
        var side = swungKnee - simd_dot(swungKnee, direction) * direction
        if simd_length(side) < upperLength * 0.01 { side = fold - simd_dot(fold, direction) * direction }
        guard simd_length(side) > 0.001 else { return }
        side = simd_normalize(side)

        let distance = min(max(simd_length(toTarget), abs(upperLength - lowerLength) * 1.05), (upperLength + lowerLength) * 0.9995)
        let cosine = (upperLength * upperLength + distance * distance - lowerLength * lowerLength) / (2 * upperLength * distance)
        let along = min(max(cosine, -1), 1)
        let knee = (direction * along + side * sqrt(1 - along * along)) * upperLength

        let parent = upper.parent?.presentation.simdWorldOrientation ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        let endOrientation = end.presentation.simdWorldOrientation
        let upperTurn = simd_quatf(from: simd_normalize(swungKnee), to: simd_normalize(knee)) * swing
        let lowerTurn = simd_quatf(from: simd_normalize(upperTurn.act(c - b)), to: simd_normalize(direction * distance - knee)) * upperTurn
        let newUpper = upperTurn * upper.presentation.simdWorldOrientation
        let newLower = lowerTurn * lower.presentation.simdWorldOrientation
        writer.write([
            (upper, parent.inverse * newUpper),
            (lower, newUpper.inverse * newLower),
            (end, newLower.inverse * turn * endOrientation),
        ])
    }
}

/// Writes bone rotations on top of a running animation.
///
/// This must not be wrapped in an `SCNTransaction`: the change would only arrive with the next frame, after
/// the animation has replaced it. SceneKit also skips a write when the value is the same as last time, even though the animation has replaced it
/// in between. The same rotation can be written with either sign, so using them in turn is never skipped.
final class BoneWriter {
    private var isFlipped = false

    func write(_ rotations: [(node: SCNNode, rotation: simd_quatf)]) {
        isFlipped.toggle()
        for (node, rotation) in rotations where rotation.vector.x.isFinite && rotation.vector.w.isFinite {
            let q = simd_normalize(rotation)
            let positive = q.real < 0 ? simd_quatf(vector: -q.vector) : q
            node.simdOrientation = isFlipped ? simd_quatf(vector: -positive.vector) : positive
        }
    }
}

/// A value that settles on its target like a well damped spring, without overshooting.
struct Spring {
    var value: CGFloat = 0
    var velocity: CGFloat = 0

    /// A higher `stiffness` settles faster: it has covered most of the way after `2 / stiffness` seconds.
    mutating func settle(on target: CGFloat, stiffness: CGFloat, deltaTime: CGFloat) {
        let offset = value - target
        let pull = velocity + stiffness * offset
        let fade = exp(-stiffness * deltaTime)
        value = target + (offset + pull * deltaTime) * fade
        velocity = (velocity - stiffness * pull * deltaTime) * fade
    }
}
