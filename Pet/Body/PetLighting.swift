import SceneKit

/// Lights the pet like something solid that stands just in front of the desktop, and lets it cast a soft shadow
/// on whatever is behind it.
final class PetLighting {
    /// How far things are from the desktop behind them, in points. Closer things have tighter shadows.
    static let wallDepth: CGFloat = -58
    static let windowDepth: CGFloat = -30

    nonisolated static let shadowStrength: CGFloat = 0.42

    /// Only the wall is lit by the light that makes the shadows on it, so nothing else gets brighter.
    private static let wallCategory = 1 << 6

    /// How far the shadow on the desktop is from something at `depth`.
    static func shadowShift(depth: CGFloat) -> CGVector {
        let reach = (depth - wallDepth) / cos(angles.y)
        return CGVector(dx: -tan(angles.y) * (depth - wallDepth), dy: tan(angles.x) * reach)
    }

    private let key = SCNNode()
    private let wallLight = SCNNode()
    private let wall: SCNNode
    private static let wallSize: CGFloat = 520
    /// Light comes from above the left shoulder of whoever looks at the screen, as it does for macOS windows.
    private static let angles = SCNVector3(-0.78, -0.3, 0)

    init(scene: SCNScene) {
        scene.lightingEnvironment.contents = Self.studio()
        scene.lightingEnvironment.intensity = 1.25

        let sun = SCNLight()
        sun.type = .directional
        // The wall has a light of its own, or shadows near the pet would be drawn twice.
        sun.categoryBitMask = ~Self.wallCategory
        sun.intensity = 760
        sun.color = NSColor(srgbRed: 1, green: 0.965, blue: 0.91, alpha: 1)
        Self.castShadows(sun, mapSize: 1024, strength: 0.34)
        sun.orthographicScale = 230
        sun.shadowRadius = 5
        key.light = sun
        key.eulerAngles = Self.angles
        scene.rootNode.addChildNode(key)

        // A cool light from behind picks out the edge of the body, so it stands out from any wallpaper.
        let rim = SCNLight()
        rim.type = .directional
        rim.categoryBitMask = ~Self.wallCategory
        rim.intensity = 420
        rim.color = NSColor(srgbRed: 0.78, green: 0.87, blue: 1, alpha: 1)
        let rimNode = SCNNode()
        rimNode.light = rim
        rimNode.eulerAngles = SCNVector3(-0.35, 2.5, 0)
        scene.rootNode.addChildNode(rimNode)

        let shade = SCNLight()
        shade.type = .directional
        shade.categoryBitMask = Self.wallCategory
        // Coarse on purpose. With a finer map, the blur would have to skip over parts of it and show streaks.
        Self.castShadows(shade, mapSize: 256, strength: Self.shadowStrength)
        shade.orthographicScale = Self.wallSize * 0.56
        shade.shadowRadius = 4.2
        wallLight.light = shade
        wallLight.eulerAngles = Self.angles
        scene.rootNode.addChildNode(wallLight)

        let material = SCNMaterial()
        material.lightingModel = .shadowOnly
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        let shape = SCNPlane(width: Self.wallSize, height: Self.wallSize)
        shape.materials = [material]
        wall = SCNNode(geometry: shape)
        wall.name = "shadowWall"
        wall.castsShadow = false
        wall.categoryBitMask = Self.wallCategory
        wall.renderingOrder = -40
        scene.rootNode.addChildNode(wall)
    }

    /// Keeps the light and the shadow around the pet. The shadow is worked out for every pixel of the wall, so
    /// covering the whole screen would take five times as long as everything else together.
    func follow(_ pet: CGPoint) {
        aim(key, at: SCNVector3(pet.x, pet.y + 150, 0))
        wall.position = SCNVector3(pet.x, pet.y + 200, Self.wallDepth)
        aim(wallLight, at: SCNVector3(pet.x, pet.y + 200, 0))
    }

    private func aim(_ node: SCNNode, at target: SCNVector3) {
        let front = node.worldFront, distance: CGFloat = 1400
        node.position = SCNVector3(target.x - front.x * distance, target.y - front.y * distance, target.z - front.z * distance)
    }

    private static func castShadows(_ light: SCNLight, mapSize: CGFloat, strength: CGFloat) {
        light.castsShadow = true
        light.shadowMode = .forward
        light.shadowMapSize = CGSize(width: mapSize, height: mapSize)
        light.shadowSampleCount = 28
        light.shadowColor = NSColor(srgbRed: 0.03, green: 0.03, blue: 0.08, alpha: strength)
        light.automaticallyAdjustsShadowProjection = false
        light.zNear = 1
        light.zFar = 3200
        light.shadowBias = 3
    }

    /// A bright room: soft light from above and in front, and a little warmth coming up from the floor.
    private static func studio() -> CGImage {
        let width = 512, height = 256
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let room = CGGradient(colorsSpace: space, colors: [
            CGColor(srgbRed: 0.66, green: 0.57, blue: 0.54, alpha: 1),
            CGColor(srgbRed: 0.76, green: 0.76, blue: 0.8, alpha: 1),
            CGColor(srgbRed: 0.97, green: 0.98, blue: 1, alpha: 1),
        ] as CFArray, locations: [0, 0.48, 1])!
        context.drawLinearGradient(room, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        // Two large lamps, which show up as highlights in anything shiny.
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 70, y: 150, width: 74, height: 56))
        context.fill(CGRect(x: 330, y: 160, width: 50, height: 44))
        return context.makeImage()!
    }
}
