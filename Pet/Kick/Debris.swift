import SceneKit
import simd

/// Glass that has come loose. It tumbles through the air, bounces, and ends up lying flat on the floor.
final class Debris {
    private struct Piece {
        let node: SCNNode
        /// Only larger pieces have one.
        let shadow: SCNNode?
        let owner: Int
        let corners: [simd_float3]
        var position: CGPoint
        var velocity: CGVector
        var orientation: simd_quatf
        /// Radians per second around each axis.
        var spin: simd_float3
        let gravity: CGFloat
        var hasLanded = false
        /// Seconds left before it has faded, once the wreck is cleared away.
        var fade: CGFloat?
    }

    private let scene: SCNScene
    private var pieces: [Piece] = []
    private let chipShapes: [SCNGeometry]
    private let chipCorners: [[simd_float3]]
    private let spot = KickArtwork.sprite(KickArtwork.softSpot())
    private static let mostPieces = 260

    init(scene: SCNScene) {
        self.scene = scene
        // Splinters too small to show any of the picture.
        let material = Glass.material(NSColor(srgbRed: 0.88, green: 0.94, blue: 0.98, alpha: 0.85), isPane: false)
        var shapes: [SCNGeometry] = [], corners: [[simd_float3]] = []
        for _ in 0..<6 {
            var outline: [CGPoint] = []
            for index in 0..<3 {
                let angle = (CGFloat(index) + .random(in: -0.3...0.3)) / 3 * 2 * .pi, radius = CGFloat.random(in: 3...7)
                outline.append(CGPoint(x: cos(angle) * radius, y: sin(angle) * radius))
            }
            let piece = GlassPiece(outline: outline), center = piece.center
            let shape = Glass.shard(piece, size: CGSize(width: 1000, height: 1000))
            shape.materials = [material]
            shapes.append(shape)
            corners.append(outline.map { simd_float3(Float($0.x - center.x), Float($0.y - center.y), 0) })
        }
        chipShapes = shapes
        chipCorners = corners
    }

    /// A window's pieces stay until `clear(owner:)` is called for it.
    func add(_ loose: GlassPane.Loose, owner: Int, position: CGPoint, velocity: CGVector, angle: CGFloat, spin: simd_float3, gravity: CGFloat) {
        guard pieces.count < Self.mostPieces else { return }
        add(loose.node, corners: loose.corners, owner: owner, position: position, velocity: velocity, angle: angle, spin: spin, gravity: gravity)
    }

    /// Splinters that fly off where the glass is hit.
    func splinters(at point: CGPoint, owner: Int, count: Int, velocity: CGVector, spread: CGFloat, gravity: CGFloat) {
        for _ in 0..<min(count, Self.mostPieces - pieces.count) {
            let index = Int.random(in: 0..<chipShapes.count), node = SCNNode(geometry: chipShapes[index])
            node.renderingOrder = 10
            let size = Float.random(in: 0.35...1.1), direction = CGFloat.random(in: 0...(2 * .pi)), speed = spread * sqrt(.random(in: 0...1))
            node.simdScale = simd_float3(repeating: size)
            add(
                node, corners: chipCorners[index].map { $0 * size }, owner: owner,
                position: CGPoint(x: point.x + .random(in: -5...5), y: point.y + .random(in: -5...5)),
                velocity: CGVector(dx: velocity.dx * .random(in: 0.2...1.2) + cos(direction) * speed, dy: velocity.dy + sin(direction) * speed),
                angle: direction, spin: simd_float3(.random(in: -16...16), .random(in: -16...16), .random(in: -9...9)), gravity: gravity
            )
        }
    }

    private func add(
        _ node: SCNNode, corners: [simd_float3], owner: Int, position: CGPoint, velocity: CGVector, angle: CGFloat, spin: simd_float3, gravity: CGFloat
    ) {
        node.castsShadow = false
        let size = CGFloat(corners.map(simd_length).max() ?? 0)
        var shadow: SCNNode?
        if size > 17 {
            let plane = SCNPlane(width: size * 2.1, height: size * 2.1)
            plane.materials = [spot]
            shadow = SCNNode(geometry: plane)
            shadow?.renderingOrder = -38
            shadow?.castsShadow = false
            shadow.map(scene.rootNode.addChildNode)
        }
        let piece = Piece(
            node: node, shadow: shadow, owner: owner, corners: corners, position: position, velocity: velocity,
            orientation: simd_quatf(angle: Float(angle), axis: simd_float3(0, 0, 1)), spin: spin, gravity: gravity
        )
        node.position = SCNVector3(position.x, position.y, .random(in: -26...18))
        node.simdOrientation = piece.orientation
        scene.rootNode.addChildNode(node)
        pieces.append(piece)
    }

    /// Sweeps up what is left of a window.
    func clear(owner: Int) {
        for index in pieces.indices where pieces[index].owner == owner { pieces[index].fade = pieces[index].fade ?? .random(in: 0.25...0.7) }
    }

    func update(deltaTime dt: CGFloat) {
        for index in pieces.indices { move(&pieces[index], by: dt) }
        pieces.removeAll { piece in
            let isGone = (piece.fade ?? 1) <= 0
            if isGone {
                piece.node.removeFromParentNode()
                piece.shadow?.removeFromParentNode()
            }
            return isGone
        }
    }

    private func move(_ piece: inout Piece, by dt: CGFloat) {
        if let fade = piece.fade {
            piece.fade = fade - dt
            piece.node.opacity = min(max(fade / 0.25, 0), 1)
            piece.shadow?.opacity = piece.node.opacity
        }
        let isStill = piece.hasLanded && abs(piece.velocity.dx) < 1 && piece.velocity.dy == 0 && simd_length(piece.spin) < 0.02
        guard !isStill else { return }

        if piece.hasLanded {
            // Lies down on whichever side is nearer, seen slightly from above.
            let normal = piece.orientation.act(simd_float3(0, 0, 1)), up = simd_float3(0, 0.965, 0.262)
            let toFlat = simd_quatf(from: simd_dot(normal, up) < 0 ? -normal : normal, to: up)
            piece.orientation = simd_normalize(simd_slerp(simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), toFlat, Float(1 - exp(-11 * dt))) * piece.orientation)
            piece.spin *= Float(exp(-9 * dt))
            piece.velocity.dx *= exp(-5 * dt)
        } else {
            let turn = simd_length(piece.spin)
            if turn > 0.001 { piece.orientation = simd_normalize(simd_quatf(angle: turn * Float(dt), axis: piece.spin / turn) * piece.orientation) }
        }
        piece.velocity.dy -= piece.gravity * dt
        piece.position.x += piece.velocity.dx * dt
        piece.position.y += piece.velocity.dy * dt

        let lowest = CGFloat(piece.corners.map { piece.orientation.act($0).y }.min() ?? 0)
        if piece.position.y + lowest < 1.5 {
            piece.position.y = 1.5 - lowest
            if piece.velocity.dy < -230, !piece.hasLanded {
                // A corner hits first, which sets the piece spinning another way.
                piece.velocity.dy *= -.random(in: 0.16...0.34)
                piece.velocity.dx = piece.velocity.dx * 0.62 + .random(in: -45...45)
                piece.spin = piece.spin * 0.5 + simd_float3(.random(in: -7...7), .random(in: -5...5), .random(in: -5...5))
            } else {
                piece.velocity.dy = 0
                piece.hasLanded = true
            }
        }
        piece.node.position = SCNVector3(piece.position.x, piece.position.y, piece.node.position.z)
        piece.node.simdOrientation = piece.orientation
        if let shadow = piece.shadow {
            let shift = PetLighting.shadowShift(depth: piece.node.position.z)
            shadow.position = SCNVector3(piece.position.x + shift.dx, piece.position.y + shift.dy, PetLighting.wallDepth)
            // A piece that is seen from the side has a thin shadow.
            shadow.scale.y = max(abs(CGFloat(piece.orientation.act(simd_float3(0, 0, 1)).z)), 0.3)
        }
    }
}
