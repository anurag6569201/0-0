import SceneKit
import simd

/// The picture of a window, as glass that can break. Everything slow happens in the background, while the pet
/// is still running up or the window is still falling.
nonisolated final class GlassPane: @unchecked Sendable {
    /// A piece that is no longer part of the window.
    struct Loose {
        let node: SCNNode
        /// Where it came from, measured from the middle of the window.
        let center: CGPoint
        /// Its corners, measured from its own middle.
        let corners: [simd_float3]
    }

    struct Damage {
        let shape: SCNGeometry
        let shadow: SCNGeometry?
        /// The outline of what is left in the window.
        let outline: [CGPoint]
        var loose: [Loose]
    }

    private let size: CGSize
    private let queue = DispatchQueue(label: "pet.window-glass", qos: .userInitiated)
    private let lock = NSLock()
    /// Only used on `queue`.
    private var pieces: [GlassPiece]
    private var paneMaterial: SCNMaterial?
    private var shardMaterial: SCNMaterial?
    /// Guarded by `lock`.
    private var nodes: (pane: SCNNode, shadow: SCNNode)?
    private var newDamage: Damage?

    init(_ picture: CGImage, size: CGSize) {
        self.size = size
        pieces = [Fracture.pane(size: size)]
        queue.async { [self] in
            guard let texture = Glass.texture(KickArtwork.standardColors(picture)) else { return }
            paneMaterial = Glass.material(texture, isPane: true)
            shardMaterial = Glass.material(texture, isPane: false)
            let pane = SCNNode(geometry: shape()), shadow = SCNNode(geometry: Glass.shadow(of: pieces, size: size))
            pane.renderingOrder = -20
            shadow.renderingOrder = -39
            for node in [pane, shadow] { node.castsShadow = false }
            Self.commit()
            lock.withLock { nodes = (pane, shadow) }
        }
    }

    /// The finished pane and its shadow, or nil when they are not ready yet.
    var finished: (pane: SCNNode, shadow: SCNNode)? {
        lock.withLock { nodes }
    }

    /// Works out how the glass breaks. Nothing shows until `showNewDamage` is called.
    func crack(_ impact: Fracture.Impact) {
        change { pieces in
            var random = SystemRandomNumberGenerator()
            return Fracture.shatter(pieces, by: impact, using: &random)
        }
    }

    /// Shakes out pieces around `point` that hardly held on.
    func shake(at point: CGPoint, reach: CGFloat, force: CGFloat) {
        change { Fracture.shake($0, at: point, reach: reach, force: force) }
    }

    private func change(_ work: @escaping ([GlassPiece]) -> (left: [GlassPiece], loose: [GlassPiece])) {
        queue.async { [self] in
            let (left, loose) = work(pieces)
            pieces = left
            let damage = Damage(shape: shape(), shadow: Glass.shadow(of: left, size: size), outline: Fracture.hull(of: left), loose: loose.map(fallen))
            Self.commit()
            lock.withLock {
                let earlier = newDamage?.loose ?? []
                newDamage = damage
                newDamage?.loose += earlier
            }
        }
    }

    /// Finishes what was set up on this queue. SceneKit only does that by itself on the main thread. Without it, a
    /// new shape is drawn without its material for one frame.
    private static func commit() {
        SCNTransaction.flush()
    }

    private func shape() -> SCNGeometry {
        let geometry = Glass.pane(pieces, size: size)
        geometry.materials = [paneMaterial].compactMap { $0 }
        return geometry
    }

    private func fallen(_ piece: GlassPiece) -> Loose {
        let geometry = Glass.shard(piece, size: size), center = piece.center
        geometry.materials = [shardMaterial].compactMap { $0 }
        let node = SCNNode(geometry: geometry)
        node.renderingOrder = -12
        return Loose(
            node: node, center: CGPoint(x: center.x + piece.shift.dx, y: center.y + piece.shift.dy),
            corners: piece.outline.map { simd_float3(Float($0.x - center.x), Float($0.y - center.y), 0) }
        )
    }

    /// Shows whatever broke since the last call, and hands over the pieces that came loose.
    func showNewDamage() -> Damage? {
        let (nodes, damage) = lock.withLock {
            let result = (nodes, newDamage)
            newDamage = nil
            return result
        }
        if let nodes, let damage {
            nodes.pane.geometry = damage.shape
            nodes.shadow.geometry = damage.shadow
        }
        return damage
    }

    /// Leans the pane towards or away from the viewer (dx) and to the side (dy), in radians.
    func lean(_ tilt: CGVector) {
        let value = NSValue(scnVector3: SCNVector3(tilt.dx, tilt.dy, 0))
        guard let nodes = finished else { return }
        for node in [nodes.pane, nodes.shadow] { node.geometry?.firstMaterial?.setValue(value, forKey: "tilt") }
    }
}
