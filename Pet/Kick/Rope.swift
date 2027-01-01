import SceneKit
import simd

/// A rope with a grappling hook: one stretch between the pet's hands and the hook, a coil that runs out as the
/// hook flies, and a loose end that piles up on the floor when the rope is pulled in.
final class Rope {
    /// What takes a while to make. It is made once and used for every rope.
    struct Kit {
        let rope: SCNMaterial
        /// Too thin for the shadow map, so the rope brings a soft shadow of its own.
        let shade: SCNMaterial
        let hook: SCNNode
        let coil: SCNNode

        init(scale: CGFloat) {
            rope = KickArtwork.sprite(KickArtwork.ropePattern())
            rope.diffuse.wrapT = .repeat
            rope.readsFromDepthBuffer = true
            rope.writesToDepthBuffer = true
            shade = KickArtwork.sprite(KickArtwork.softLine())
            hook = Rope.grapple(scale: scale)
            coil = Rope.coil(rope, scale: scale)
        }
    }

    private var main: RopeChain
    private var tail: RopeChain
    private let mainNode = SCNNode()
    private let tailNode = SCNNode()
    private let mainShadow = SCNNode()
    private let tailShadow = SCNNode()
    private let hook: SCNNode
    private let coil: SCNNode
    private let material: SCNMaterial
    private let shade: SCNMaterial
    private let scale: CGFloat
    private static let width: CGFloat = 4.6

    init(kit: Kit, scene: SCNScene, hand: CGPoint, hookAt end: CGPoint, tailLength: CGFloat, scale: CGFloat) {
        main = RopeChain(from: hand, to: end, length: hypot(end.x - hand.x, end.y - hand.y))
        tail = RopeChain(from: hand, to: CGPoint(x: hand.x, y: hand.y - tailLength), length: tailLength, links: 16)
        self.scale = scale
        material = kit.rope
        shade = kit.shade
        hook = kit.hook.clone()
        coil = kit.coil.clone()
        for node in nodes { scene.rootNode.addChildNode(node) }
        for node in [mainNode, tailNode, mainShadow, tailShadow] { node.castsShadow = false }
        for node in [mainShadow, tailShadow] { node.renderingOrder = -39 }
    }

    private var nodes: [SCNNode] { [mainNode, tailNode, mainShadow, tailShadow, hook, coil] }

    /// The climber's weight keeps the line above the hands taut. Let the
    /// free end swing from the waist so changing grips doesn't whip it up.
    func climb(anchor: CGPoint, top: CGPoint, bottom: CGPoint, waist: CGPoint, depth: CGFloat, deltaTime: CGFloat) {
        tail.update(start: waist, end: nil, gravity: KickPlan.gravity(scale: scale), floor: 2.5, deltaTime: deltaTime)
        let fraction = min(1, 24 * scale / max(anchor.y - top.y, 1))
        let above = CGPoint(x: top.x + (anchor.x - top.x) * fraction, y: top.y + (anchor.y - top.y) * fraction)
        let path = Array(tail.points.reversed()) + [bottom, top, above, anchor]
        mainNode.geometry = Self.ribbon(path, width: Self.width, material: material)
        mainShadow.geometry = Self.ribbon(path, width: 17, material: shade)
        let shift = PetLighting.shadowShift(depth: depth)
        mainNode.position.z = depth
        mainShadow.position = SCNVector3(shift.dx, shift.dy, PetLighting.wallDepth)
        hook.position = SCNVector3(anchor.x, anchor.y, depth)
        coil.isHidden = true
    }

    /// Call once the hands are where they belong for this frame. `hands` is nil after the pet has let go, and
    /// `depth` is how far in front of the desktop the rope is.
    /// `coilLeft` is how much of the coil in the other hand has not run out yet, from 0 to 1.
    func update(
        hands: (front: CGPoint, back: CGPoint)?, hookAt end: CGPoint, length: CGFloat?, tailLength: CGFloat, coilLeft: CGFloat,
        gravity: CGFloat, depth: CGFloat, deltaTime: CGFloat
    ) {
        if let length { main.length = length }
        // It slides through the hands. Changing it all at once would make it crack like a whip.
        let slide = 130 * scale * deltaTime
        tail.length += min(max(tailLength - tail.length, -slide), slide)
        main.update(start: hands?.front, end: end, gravity: gravity, floor: 2.5, deltaTime: deltaTime)
        // Once dropped, the loose end still hangs on to the rest.
        tail.update(start: hands?.back ?? main.points[0], end: nil, gravity: gravity, floor: 2.5, deltaTime: deltaTime)
        let path = (hands.map { [$0.back] } ?? []) + main.points
        mainNode.geometry = Self.ribbon(path, width: Self.width, material: material)
        mainShadow.geometry = Self.ribbon(path, width: 17, material: shade)
        tailNode.isHidden = tail.length < 14 * scale
        tailShadow.isHidden = tailNode.isHidden
        if !tailNode.isHidden {
            tailNode.geometry = Self.ribbon(tail.points, width: Self.width, material: material)
            tailShadow.geometry = Self.ribbon(tail.points, width: 17, material: shade)
        }
        let shift = PetLighting.shadowShift(depth: depth)
        for node in [mainShadow, tailShadow] { node.position = SCNVector3(shift.dx, shift.dy, PetLighting.wallDepth) }
        coil.isHidden = coilLeft < 0.06 || hands == nil
        if let hand = hands?.back {
            coil.position = SCNVector3(hand.x, hand.y, depth - 6)
            coil.scale = SCNVector3(0.6 + 0.4 * coilLeft, 0.6 + 0.4 * coilLeft, 1)
        }
        let before = main.points[main.points.count - 3]
        mainNode.position.z = depth
        tailNode.position.z = depth - 3
        hook.position = SCNVector3(end.x, end.y, depth)
        hook.eulerAngles.z = atan2(end.y - before.y, end.x - before.x) - .pi / 2
    }

    /// Draws a rope too small to see, both solid and see-through, so the graphics card knows how to.
    static func warmUp(_ kit: Kit, in scene: SCNScene) {
        let rope = Rope(kit: kit, scene: scene, hand: CGPoint(x: 3, y: 5), hookAt: CGPoint(x: 5, y: 5), tailLength: 2, scale: 0.03)
        rope.update(
            hands: (CGPoint(x: 3, y: 5), CGPoint(x: 3, y: 5)), hookAt: CGPoint(x: 5, y: 5), length: 2, tailLength: 2, coilLeft: 1,
            gravity: 1, depth: -28, deltaTime: 1.0 / 60
        )
        for node in [rope.hook, rope.coil] { node.scale = SCNVector3(0.02, 0.02, 0.02) }
        // What is off the screen is not drawn, and the shadow would be below its edge.
        for node in [rope.mainShadow, rope.tailShadow] { node.position = SCNVector3(0, 0, -30) }
        for node in rope.nodes { KickEffects.showBriefly(node, in: scene) }
    }

    func fade(_ opacity: CGFloat) {
        for node in nodes where node !== hook { node.opacity = opacity }
        // See-through metal takes the graphics card a while to prepare, so the hook gets smaller instead.
        hook.scale = SCNVector3(opacity, opacity, opacity)
    }

    func remove() {
        for node in nodes { node.removeFromParentNode() }
    }

    /// A flat band along a smooth curve through the points, always facing the viewer. With `rise`, every bit lies
    /// on top of the one before it.
    private static func ribbon(_ path: [CGPoint], width: CGFloat, material: SCNMaterial, rise: CGFloat = 0) -> SCNGeometry {
        var curve: [CGPoint] = []
        for index in 0..<(path.count - 1) {
            let a = path[max(index - 1, 0)], b = path[index], c = path[index + 1], d = path[min(index + 2, path.count - 1)]
            for part in 0..<3 {
                let t = CGFloat(part) / 3
                func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    b + t / 2 * ((c - a) + t * ((2 * a - 5 * b + 4 * c - d) + t * (3 * (b - c) + d - a)))
                }
                curve.append(CGPoint(x: mix(a.x, b.x, c.x, d.x), y: mix(a.y, b.y, c.y, d.y)))
            }
        }
        curve.append(path[path.count - 1])

        var corners: [SCNVector3] = [], coordinates: [CGPoint] = [], indices: [UInt16] = [], along: CGFloat = 0
        for index in curve.indices {
            let before = curve[max(index - 1, 0)], after = curve[min(index + 1, curve.count - 1)]
            let length = max(hypot(after.x - before.x, after.y - before.y), 0.001)
            let side = CGPoint(x: -(after.y - before.y) / length * width / 2, y: (after.x - before.x) / length * width / 2)
            if index > 0 { along += hypot(curve[index].x - curve[index - 1].x, curve[index].y - curve[index - 1].y) }
            corners.append(SCNVector3(curve[index].x + side.x, curve[index].y + side.y, CGFloat(index) * rise))
            corners.append(SCNVector3(curve[index].x - side.x, curve[index].y - side.y, CGFloat(index) * rise))
            coordinates.append(CGPoint(x: 0, y: along / 14))
            coordinates.append(CGPoint(x: 1, y: along / 14))
            if index > 0 {
                let n = UInt16(index * 2)
                indices += [n - 2, n - 1, n, n, n - 1, n + 1]
            }
        }
        let geometry = SCNGeometry(
            sources: [SCNGeometrySource(vertices: corners), SCNGeometrySource(textureCoordinates: coordinates)],
            elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
        )
        geometry.materials = [material]
        return geometry
    }

    /// A few loops that hang from a hand, each a little different.
    private static func coil(_ material: SCNMaterial, scale: CGFloat) -> SCNNode {
        let path = (0...96).map { index -> CGPoint in
            let angle = CGFloat(index) / 24 * 2 * .pi, loop = CGFloat(index) / 24, drop = (1 - cos(angle)) / 2
            let wide = (6.4 + 1.3 * sin(loop * 2.3)) * scale, high = (15 + 1.7 * sin(loop * 1.7 + 1) + loop) * scale
            return CGPoint(x: sin(angle) * wide + (loop - 1.8) * 2.4 * scale * drop, y: -drop * high)
        }
        return SCNNode(geometry: ribbon(path, width: width, material: material, rise: 0.05))
    }

    /// Three curved prongs on a short shaft, pointing up.
    private static func grapple(scale: CGFloat) -> SCNNode {
        let steel = SCNMaterial()
        steel.lightingModel = .physicallyBased
        steel.diffuse.contents = NSColor(srgbRed: 0.34, green: 0.35, blue: 0.38, alpha: 1)
        steel.metalness.contents = NSNumber(value: 0.85)
        steel.roughness.contents = NSNumber(value: 0.38)
        let hook = SCNNode(), cm = scale
        func rod(from a: simd_float3, to b: simd_float3, radius: CGFloat) {
            let capsule = SCNCapsule(capRadius: radius, height: CGFloat(simd_distance(a, b)) + radius * 2)
            capsule.radialSegmentCount = 10
            capsule.capSegmentCount = 5
            capsule.materials = [steel]
            let node = SCNNode(geometry: capsule)
            node.simdPosition = (a + b) / 2
            node.simdOrientation = simd_quatf(from: simd_float3(0, 1, 0), to: simd_normalize(b - a))
            hook.addChildNode(node)
        }
        rod(from: simd_float3(0, Float(-9 * cm), 0), to: simd_float3(0, Float(1 * cm), 0), radius: 0.8 * cm)
        for arm in 0..<3 {
            let around = Float(arm) / 3 * 2 * .pi + 0.35
            var before = simd_float3(0, Float(1 * cm), 0)
            for step in 1...5 {
                // Up and out, then back down to a point.
                let angle = Float(step) / 5 * 2.5, out = Float(4.6 * cm) * (1 - cos(angle)), up = Float(1 * cm) + Float(4.2 * cm) * sin(angle)
                let next = simd_float3(cos(around) * out, up, sin(around) * out)
                rod(from: before, to: next, radius: (0.75 - CGFloat(step) * 0.09) * cm)
                before = next
            }
        }
        return hook.flattenedClone()
    }
}
