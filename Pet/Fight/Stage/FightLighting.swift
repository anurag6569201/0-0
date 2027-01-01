import SceneKit
import simd

/// Lights two fighters in front of the desktop, and lets both cast a shadow on it.
///
/// Like `PetLighting`, which follows one body. Here every fighter has a strip of the desktop to cast a shadow on, and the two
/// strips meet halfway, so that no shadow is drawn twice.
final class FightLighting {
    private static let angles = SCNVector3(-0.78, -0.3, 0)
    private static let height: CGFloat = 620
    private static let walls = [1 << 6, 1 << 7]
    /// Everything but the walls that only catch shadows.
    static let bodies = ~(walls[0] | walls[1])
    private let key = SCNNode()
    private var strips: [(light: SCNNode, wall: SCNNode)] = []
    private let rim = SCNLight()
    private let sun = SCNLight()
    private let scene: SCNScene

    /// `scale` is how many points a centimetre takes up.
    init(scene: SCNScene, scale: CGFloat) {
        self.scene = scene
        scene.lightingEnvironment.contents = PetLighting.studio()
        scene.lightingEnvironment.intensity = 1.25
        let walls = Self.walls, bodies = Self.bodies

        sun.type = .directional
        sun.categoryBitMask = bodies
        sun.intensity = 760
        sun.color = NSColor(srgbRed: 1, green: 0.965, blue: 0.91, alpha: 1)
        Self.castShadows(sun, mapSize: 2048, strength: 0.34, samples: 20)
        sun.shadowRadius = 5
        key.light = sun
        key.eulerAngles = Self.angles
        scene.rootNode.addChildNode(key)

        rim.type = .directional
        rim.categoryBitMask = bodies
        rim.intensity = 420
        rim.color = NSColor(srgbRed: 0.78, green: 0.87, blue: 1, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rim
        rimNode.eulerAngles = SCNVector3(-0.35, 2.5, 0)
        scene.rootNode.addChildNode(rimNode)

        for category in walls {
            let shade = SCNLight()
            shade.type = .directional
            shade.categoryBitMask = category
            Self.castShadows(shade, mapSize: 256, strength: PetLighting.shadowStrength, samples: 28)
            shade.orthographicScale = Self.height * 0.56 * scale / 1.75
            shade.shadowRadius = 4.2
            let light = SCNNode()
            light.light = shade
            light.eulerAngles = Self.angles
            scene.rootNode.addChildNode(light)

            let material = SCNMaterial()
            material.lightingModel = .shadowOnly
            material.writesToDepthBuffer = false
            material.readsFromDepthBuffer = false
            // What falls from far up or flies far out gets its shadow little by little, and not at the edge of this strip.
            let out = category == walls[0] ? "_surface.diffuseTexcoord.x" : "(1.0 - _surface.diffuseTexcoord.x)"
            material.shaderModifiers = [.fragment: "_output.color *= smoothstep(0.02, 0.3, _surface.diffuseTexcoord.y) * smoothstep(0.0, 0.12, \(out));"]
            let shape = SCNPlane(width: 1, height: Self.height * scale / 1.75)
            shape.materials = [material]
            let wall = SCNNode(geometry: shape)
            wall.castsShadow = false
            wall.categoryBitMask = category
            wall.renderingOrder = -40
            scene.rootNode.addChildNode(wall)
            strips.append((light, wall))
        }
        self.scale = scale
    }
    private let scale: CGFloat

    /// Keeps the light on both. Places are in points, and the one on the left comes first.
    func follow(_ left: CGPoint, _ right: CGPoint) {
        let size = scale / 1.75, half = Self.height * size / 2, meet = (left.x + right.x) / 2, apart = abs(right.x - left.x)
        let middle = CGPoint(x: meet, y: max((left.y + right.y) / 2, 0) + 150 * size)
        sun.orthographicScale = max(230 * size, apart / 2 + 190 * size)
        aim(key, at: SCNVector3(middle.x, middle.y, 0))
        for (index, body) in [left, right].enumerated() {
            // To the outer side there is always room for a shadow. To the inner one it ends where the other begins.
            let from = index == 0 ? body.x - half : max(meet, body.x - half), to = index == 0 ? min(meet, body.x + half) : body.x + half
            let (light, wall) = strips[index], width = max(to - from, 1)
            wall.scale = SCNVector3(width, 1, 1)
            wall.position = SCNVector3((from + to) / 2, body.y * 0.6 + 200 * size, PetLighting.wallDepth)
            aim(light, at: SCNVector3(body.x, body.y * 0.6 + 200 * size, 0))
        }
    }

    /// 0 is a normal day. At 1 the lights are out, and only the edges of the bodies can be seen.
    func darken(_ share: CGFloat) {
        scene.lightingEnvironment.intensity = 1.25 * (1 - 0.93 * share)
        sun.intensity = 760 * (1 - 0.96 * share)
        rim.intensity = 420 + 2300 * share
    }

    private func aim(_ node: SCNNode, at target: SCNVector3) {
        let front = node.worldFront, distance: CGFloat = 1500
        node.position = SCNVector3(target.x - front.x * distance, target.y - front.y * distance, target.z - front.z * distance)
    }

    private static func castShadows(_ light: SCNLight, mapSize: CGFloat, strength: CGFloat, samples: Int) {
        light.castsShadow = true
        light.shadowMode = .forward
        light.shadowMapSize = CGSize(width: mapSize, height: mapSize)
        light.shadowSampleCount = samples
        light.shadowColor = NSColor(srgbRed: 0.03, green: 0.03, blue: 0.08, alpha: strength)
        light.automaticallyAdjustsShadowProjection = false
        light.zNear = 1
        light.zFar = 3600
        light.shadowBias = 3
    }
}
