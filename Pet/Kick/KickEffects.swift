import SceneKit

/// Broken glass and dust. Both obey the same gravity as everything else in a kick.
final class KickEffects {
    private struct Puff {
        let node: SCNNode
        var velocity: CGVector
        let size: CGFloat
        let opacity: CGFloat
        let lifetime: CGFloat
        var age: CGFloat = 0
    }

    let debris: Debris
    let ropeKit = Rope.Kit(scale: PetConfig.characterScale.x)
    private let scene: SCNScene
    private var puffs: [Puff] = []
    private let puffMaterial = KickArtwork.sprite(KickArtwork.puff())

    /// Once the graphics card has seen everything, other scenes can do without the samples.
    init(scene: SCNScene, showsSamples: Bool = true) {
        self.scene = scene
        debris = Debris(scene: scene)
        if showsSamples { prepareGraphics() }
    }

    /// Shows every kind of thing once, too small to see. The graphics card prepares each kind the first time it
    /// is drawn, which would otherwise cause a stutter in the middle of the first kick.
    private func prepareGraphics() {
        let piece = Fracture.pane(size: CGSize(width: 2, height: 2)), size = CGSize(width: 2, height: 2)
        let picture = KickArtwork.standardColors(KickArtwork.puff())
        guard let texture = Glass.texture(picture) else { return }
        let pane = Glass.pane([piece], size: size), shard = Glass.shard(piece, size: size)
        pane.materials = [Glass.material(texture, isPane: true)]
        shard.materials = [Glass.material(texture, isPane: false)]
        let puff = SCNPlane(width: 1, height: 1)
        puff.materials = [puffMaterial]
        let shadow = Glass.shadow(of: [piece], size: size) ?? puff
        for (geometry, order) in [(pane, -20), (shadow, -39), (shard, -12), (puff, -15)] as [(SCNGeometry, Int)] {
            let sample = SCNNode(geometry: geometry)
            sample.position = SCNVector3(3, 3, -30)
            sample.renderingOrder = order
            Self.showBriefly(sample, in: scene)
        }
        Rope.warmUp(ropeKit, in: scene)
        // Many at once, because pieces of the same shape are drawn together, which is yet another kind.
        debris.splinters(at: CGPoint(x: 3, y: 3), owner: -1, count: 30, velocity: .zero, spread: 0, gravity: 1)
        debris.clear(owner: -1)
    }

    /// Shows something solid and see-through at the same time, which the graphics card prepares separately.
    static func showBriefly(_ node: SCNNode, in scene: SCNScene) {
        // A shape of its own, because things that share one are drawn together, in yet another way.
        let faint = node.clone()
        faint.geometry = node.geometry?.copy() as? SCNGeometry
        faint.opacity = 0.3
        for sample in [node, faint] {
            sample.castsShadow = false
            scene.rootNode.addChildNode(sample)
            sample.runAction(.sequence([.wait(duration: 0.4), .removeFromParentNode()]))
        }
    }

    /// A low cloud that spreads along the floor. `strength` runs from 0 to 1.
    func dust(at point: CGPoint, strength: CGFloat) {
        guard strength > 0.12, puffs.count < 60 else { return }
        for _ in 0..<Int(3 + strength * 7) {
            let size = CGFloat.random(in: 26...60) * (0.6 + strength * 0.8)
            let plane = SCNPlane(width: size, height: size * 0.7)
            plane.materials = [puffMaterial]
            let node = SCNNode(geometry: plane)
            node.position = SCNVector3(point.x + .random(in: -14...14), point.y + size * 0.16, -34)
            node.renderingOrder = -15
            node.castsShadow = false
            node.opacity = 0
            scene.rootNode.addChildNode(node)
            puffs.append(Puff(
                node: node, velocity: CGVector(dx: .random(in: -170...170) * strength, dy: .random(in: 6...38) * strength),
                size: size, opacity: 0.16 + 0.2 * strength, lifetime: .random(in: 0.55...1)
            ))
        }
    }

    func update(deltaTime: CGFloat) {
        debris.update(deltaTime: deltaTime)
        for index in puffs.indices {
            puffs[index].age += deltaTime
            // Dust is light: the air stops it almost at once.
            puffs[index].velocity.dx *= exp(-3.2 * deltaTime)
            let puff = puffs[index], t = min(puff.age / puff.lifetime, 1)
            puff.node.position.x += puff.velocity.dx * deltaTime
            puff.node.position.y += puff.velocity.dy * deltaTime
            let growth = 0.55 + 0.75 * sqrt(t)
            puff.node.scale = SCNVector3(growth, growth, 1)
            puff.node.opacity = puff.opacity * min(t / 0.12, 1) * (1 - t)
        }
        puffs.removeAll { puff in
            if puff.age >= puff.lifetime { puff.node.removeFromParentNode() }
            return puff.age >= puff.lifetime
        }
    }
}
