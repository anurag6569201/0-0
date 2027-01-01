import AppKit
import SceneKit
import simd

/// What is seen when the edge of the screen breaks: cracks that stay, thick glass that bursts, and the next desktop behind it.
///
/// It is only for the eye. Where the pieces fly is up to chance, and no two times look the same.
final class EdgeView {
    /// A piece of the edge in the air or on the floor, in centimetres on the old desktop.
    private struct Shard {
        let node: SCNNode
        var place: simd_float3, velocity: simd_float3, spin: simd_float3, turn: simd_quatf
        var size: Float
        var isFree = false
    }

    private let scale: Float, size: CGSize, half: Float
    /// What lies behind the fighters is seen a little smaller, and has to reach the edge all the same.
    private static let behind: Float = 1 + 56 / 3000
    private let root = SCNNode()
    /// Left and right.
    private var cracks: [SCNNode] = [], reach: [Float] = [0, 0]
    private var shards: [Shard] = []
    /// What is left of the glass in the edge, above and below the hole.
    private let frame = SCNNode()
    private let desktop: SCNNode
    private var hole: Float?
    private var settled: Float = 0
    /// Whether the real desktops move. If they cannot, a made-up one comes in.
    var isReal = false
    /// Once it is there it stays until the fight is over.
    var isMadeUp: Bool { !desktop.isHidden }

    init(scene: SCNScene, scale: Float, size: CGSize) {
        (self.scale, self.size, half) = (scale, size, Float(size.width) / scale / 2)
        scene.rootNode.addChildNode(root)
        desktop = Self.makeDesktop(size)
        desktop.isHidden = true
        root.addChildNode(desktop)
        let picture = Self.crackPicture()
        for side in 0..<2 {
            let wide = CGFloat(half * 1.5 * scale), plane = SCNPlane(width: wide, height: wide), material = SCNMaterial()
            material.diffuse.contents = picture
            material.lightingModel = .constant
            material.blendMode = .alpha
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            material.shaderModifiers = [.surface: """
            #pragma arguments
            float reach;
            #pragma transparent
            #pragma body
            float far = distance(_surface.diffuseTexcoord, float2(0.5, 0.5));
            float edge = _surface.diffuseTexcoord.x > 0.5 ? 0.0 : 1.0 - smoothstep(reach * 0.82, reach, far);
            _surface.diffuse *= edge;
            _surface.transparent.a *= edge;
            """]
            material.setValue(Float(0), forKey: "reach")
            plane.materials = [material]
            let node = SCNNode(geometry: plane)
            node.castsShadow = false
            node.renderingOrder = -30
            node.position = SCNVector3(CGFloat((side == 0 ? -half : half) * scale * Self.behind), CGFloat(125 * scale), -56)
            node.scale.x = side == 0 ? -1 : 1
            node.isHidden = true
            root.addChildNode(node)
            cracks.append(node)
        }
        let glass = Self.glass(), rim = Self.rim()
        var shapes: [SCNGeometry] = []
        for _ in 0..<14 {
            let corners = Int.random(in: 3...5), start = CGFloat.random(in: 0...6), path = NSBezierPath()
            for k in 0..<corners {
                let angle = start + (CGFloat(k) + .random(in: -0.28...0.28)) / CGFloat(corners) * 2 * .pi, far = CGFloat(scale) * .random(in: 0.6...1)
                let point = CGPoint(x: cos(angle) * far, y: sin(angle) * far)
                if k == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            path.close()
            let shape = SCNShape(path: path, extrusionDepth: CGFloat(scale) * 0.14)
            shape.materials = [glass, glass, rim]
            shapes.append(shape)
        }
        for n in 0..<130 {
            let node = SCNNode(geometry: shapes[n % shapes.count])
            node.isHidden = true
            root.addChildNode(node)
            shards.append(Shard(node: node, place: .zero, velocity: .zero, spin: .zero, turn: .still, size: 1))
        }
        let clear = glass.copy() as? SCNMaterial ?? glass, edge = rim.copy() as? SCNMaterial ?? rim
        // What still stands is clear, and only its broken edges catch the light.
        clear.transparency = 0.09
        edge.transparency = 0.3
        buildFrame(clear, edge)
        frame.isHidden = true
        root.addChildNode(frame)
    }

    /// One of everything, for the graphics card to get ready.
    var samples: [SCNGeometry] {
        var all = cracks.compactMap(\.geometry) + [shards[0].node.geometry, desktop.geometry].compactMap { $0 }
        frame.enumerateHierarchy { node, _ in if let shape = node.geometry { all.append(shape) } }
        return all
    }

    // MARK: Every picture

    /// The pieces that burst, all at once. `way` is 1 for the right edge.
    func burst(_ way: Float) {
        for n in shards.indices {
            // Most of them go along with the body, and some spring back.
            let height = Float.random(in: 8...235), near = exp(-pow((height - 115) / 70, 2)), isBack = Float.random(in: 0...1) < 0.22
            shards[n].size = Float.random(in: 0...1) < 0.12 ? .random(in: 11...19) : .random(in: 2...8.5)
            shards[n].place = simd_float3(way * half + .random(in: -5...5), height, .random(in: -48...60))
            shards[n].velocity = simd_float3(way * (isBack ? -.random(in: 60...260) : .random(in: 170...420) + 330 * near), .random(in: -60...200) + (height - 115) * 1.2, .random(in: -70...110))
            shards[n].spin = simd_float3(.random(in: -9...9), .random(in: -9...9), .random(in: -9...9))
            shards[n].turn = simd_quatf(angle: .random(in: 0...6), axis: simd_normalize(simd_float3(.random(in: -1...1), .random(in: -1...1), 0.3)))
            shards[n].isFree = true
            shards[n].node.isHidden = false
            shards[n].node.opacity = 1
        }
        settled = 0
    }

    /// A few more that are shaken loose, where somebody hits the edge or comes through it.
    func crumble(_ way: Float, _ count: Int) {
        for n in shards.indices.shuffled().prefix(count) {
            shards[n].size = .random(in: 1.2...4.5)
            shards[n].place = simd_float3(way * (half - 2), .random(in: 60...215), .random(in: -30...40))
            shards[n].velocity = simd_float3(-way * .random(in: 10...150), .random(in: -20...120), .random(in: -40...60))
            shards[n].spin = simd_float3(.random(in: -8...8), .random(in: -8...8), .random(in: -8...8))
            shards[n].isFree = true
            shards[n].node.isHidden = false
            shards[n].node.opacity = 1
        }
        settled = 0
    }

    /// The desktop has changed. Everything that flew is measured from the new one.
    private func rebase(by way: Float) { for n in shards.indices { shards[n].place.x -= way } }
    private var lastShift: Float = 0

    /// `seconds` pass for whoever is watching, and `flow` in the fight.
    func show(_ arena: Arena, shift: Float, seconds: Float, flow: Float) {
        // The match goes on from the new desktop. Here only the numbers change, and nothing moves.
        if abs(lastShift) > half, shift == 0 { rebase(by: lastShift > 0 ? half * 2 : -half * 2) }
        lastShift = shift
        for side in 0..<2 {
            let isHit = arena.breach.map { ($0.way > 0) == (side == 1) && ($0.stage == .wall || $0.stage == .burst || $0.stage == .pan) } ?? false
            let wish: Float = isHit ? 0.72 : [0, 0.13, 0.22][min(arena.cracks[side], 2)]
            // They race outwards, and then they stay.
            reach[side] = wish < reach[side] ? wish : reach[side] + (wish - reach[side]) * (1 - exp(-seconds * (isHit ? 9 : 22)))
            cracks[side].isHidden = reach[side] < 0.004
            if !cracks[side].isHidden {
                cracks[side].geometry?.firstMaterial?.setValue(reach[side], forKey: "reach")
                cracks[side].position.x = CGFloat(((side == 0 ? -half : half) - shift) * scale * Self.behind)
            }
        }
        // The edge with its hole goes past with the old desktop, and then stands at the other side.
        if let breach = arena.breach, breach.stage == .burst || breach.stage == .pan {
            frame.isHidden = false
            frame.opacity = 1
            frame.position.x = CGFloat((breach.way * half - shift) * scale)
            desktop.isHidden = isReal || hole == nil && breach.stage == .burst
            desktop.position.x = CGFloat(breach.way * half * 2 - shift) * CGFloat(scale)
            hole = -breach.way
        } else if let side = arena.hole {
            frame.isHidden = false
            frame.position.x = CGFloat(side * half * scale)
            desktop.position.x = 0
        } else if !frame.isHidden {
            frame.opacity -= CGFloat(seconds * 1.4)
            if frame.opacity <= 0.01 { frame.isHidden = true; hole = nil }
        }
        move(shift, seconds, flow)
    }

    private func move(_ shift: Float, _ seconds: Float, _ flow: Float) {
        guard shards.contains(where: { !$0.node.isHidden }) else { return }
        settled += seconds
        for n in shards.indices where !shards[n].node.isHidden {
            if shards[n].isFree {
                shards[n].velocity.y -= 981 * flow
                shards[n].place += shards[n].velocity * flow
                let pace = simd_length(shards[n].spin)
                if pace > 0.01 { shards[n].turn = simd_normalize(simd_quatf(angle: pace * flow, axis: shards[n].spin / pace) * shards[n].turn) }
                if shards[n].place.y < 0.8, shards[n].velocity.y < 0 {
                    shards[n].place.y = 0.8
                    if shards[n].velocity.y < -70 {
                        shards[n].velocity *= simd_float3(0.55, -0.24, 0.55)
                        shards[n].spin *= 0.5
                    } else {
                        // Comes to rest lying flat.
                        shards[n].isFree = false
                        shards[n].turn = simd_quatf(angle: .pi / 2, axis: simd_float3(1, 0, 0)) * simd_quatf(angle: .random(in: 0...6), axis: simd_float3(0, 0, 1))
                    }
                }
            }
            let x = (shards[n].place.x - shift) * scale
            shards[n].node.simdPosition = simd_float3(x, shards[n].place.y * scale, min(max(shards[n].place.z, -54), 90) * scale)
            shards[n].node.simdOrientation = shards[n].turn
            shards[n].node.simdScale = simd_float3(repeating: shards[n].size)
            if settled > 9 { shards[n].node.opacity = CGFloat(max(1 - (settled - 9) / 1.2, 0)) }
            if settled > 10.3 || abs(x) > Float(size.width) * 1.5 { shards[n].node.isHidden = true }
        }
    }

    // MARK: How it is made

    /// Jagged glass as thick as a wall, above and below where a body goes through.
    private func buildFrame(_ glass: SCNMaterial, _ rim: SCNMaterial) {
        let wide = CGFloat(9 * scale), top = size.height, unit = CGFloat(scale)
        func slab(_ from: CGFloat, _ to: CGFloat, jagged isTop: Bool) {
            for (depth, off) in [(CGFloat(4), CGFloat(-30)), (4, 0), (4, 30)] {
                let path = NSBezierPath(), steps = 5
                path.move(to: CGPoint(x: -wide / 2, y: isTop ? to : from))
                path.line(to: CGPoint(x: wide / 2, y: isTop ? to : from))
                for k in 0...steps {
                    let x = wide / 2 - wide * CGFloat(k) / CGFloat(steps), tooth = CGFloat.random(in: 0...1) * 26 * unit
                    path.line(to: CGPoint(x: x, y: isTop ? from + tooth : to - tooth))
                }
                path.close()
                let shape = SCNShape(path: path, extrusionDepth: depth * unit)
                shape.materials = [glass, glass, rim]
                let node = SCNNode(geometry: shape)
                node.position.z = off * unit
                node.castsShadow = false
                frame.addChildNode(node)
            }
        }
        slab(CGFloat(205) * unit, max(top + 20, 260 * unit), jagged: true)
        slab(-20, CGFloat(26) * unit, jagged: false)
    }

    private static func glass() -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.6, blue: 0.72, alpha: 1)
        material.metalness.contents = NSNumber(value: 0.12)
        material.roughness.contents = NSNumber(value: 0.06)
        material.transparency = 0.3
        material.transparencyMode = .dualLayer
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        return material
    }

    /// Broken glass is bright where it is cut.
    private static func rim() -> SCNMaterial {
        let material = SCNMaterial()
        material.writesToDepthBuffer = false
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: 0.66, green: 0.84, blue: 0.9, alpha: 1)
        material.emission.contents = NSColor(srgbRed: 0.1, green: 0.15, blue: 0.17, alpha: 1)
        material.roughness.contents = NSNumber(value: 0.12)
        material.transparency = 0.62
        return material
    }

    private static func crackPicture() -> CGImage? {
        let side = 1536, middle = CGPoint(x: side / 2, y: side / 2)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var rays: [[CGPoint]] = []
        for k in 0..<24 {
            var angle = CGFloat(k) / 24 * 2 * .pi + .random(in: -0.13...0.13), points = [middle], far: CGFloat = 0
            let length = CGFloat(side) / 2 * .random(in: 0.3...1)
            while far < length {
                let step = CGFloat.random(in: 14...74)
                far += step
                angle += .random(in: -0.24...0.24)
                points.append(CGPoint(x: points.last!.x + cos(angle) * step, y: points.last!.y + sin(angle) * step))
            }
            rays.append(points)
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ strength: CGFloat) {
            // A dark side and a bright one, as a cut in thick glass has.
            for (off, color) in [(CGFloat(1.6), CGColor(gray: 0, alpha: 0.55 * strength)), (0, CGColor(srgbRed: 0.93, green: 0.97, blue: 1, alpha: strength))] {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.move(to: CGPoint(x: a.x + off, y: a.y - off))
                context.addLine(to: CGPoint(x: b.x + off, y: b.y - off))
                context.strokePath()
            }
        }
        context.setLineCap(.round)
        for ray in rays {
            for n in 1..<ray.count {
                let share = CGFloat(n) / CGFloat(ray.count)
                line(ray[n - 1], ray[n], max(2.1 * (1 - share), 0.6), 0.78 - 0.55 * share)
                // A branch now and then.
                if CGFloat.random(in: 0...1) < 0.24 {
                    let angle = atan2(ray[n].y - ray[n - 1].y, ray[n].x - ray[n - 1].x) + (Bool.random() ? 0.6 : -0.6), long = CGFloat.random(in: 20...90)
                    line(ray[n], CGPoint(x: ray[n].x + cos(angle) * long, y: ray[n].y + sin(angle) * long), 0.8, 0.5 - 0.25 * share)
                }
            }
        }
        for ring in [1, 2, 4, 6, 9] {
            for k in rays.indices {
                let a = rays[k], b = rays[(k + 1) % rays.count]
                if a.count > ring, b.count > ring, CGFloat.random(in: 0...1) < 0.62 { line(a[ring], b[Int.random(in: max(ring - 1, 1)...ring)], 0.8, 0.5 - 0.045 * CGFloat(ring)) }
            }
        }
        return context.makeImage()
    }

    /// An evening somewhere else, for a Mac with a single desktop.
    private static func makeDesktop(_ size: CGSize) -> SCNNode {
        let wide = 1470, high = Int(CGFloat(wide) * size.height / size.width), space = CGColorSpace(name: CGColorSpace.sRGB)!
        let node = SCNNode(), depth: CGFloat = 90, plane = SCNPlane(width: size.width * (1 + depth / 3000), height: size.height * (1 + depth / 3000)), material = SCNMaterial()
        if let context = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1) }
            let sky = CGGradient(colorsSpace: space, colors: [color(246, 158, 96), color(168, 78, 98), color(58, 26, 78)] as CFArray, locations: [0, 0.45, 1])!
            context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: high), options: [])
            for (k, shade) in [color(140, 58, 90), color(98, 38, 78), color(56, 24, 58)].enumerated() {
                context.beginPath()
                context.move(to: .zero)
                for x in stride(from: 0, through: wide, by: 6) {
                    let t = CGFloat(x), base = CGFloat(high) * (0.44 - 0.12 * CGFloat(k))
                    context.addLine(to: CGPoint(x: t, y: base + 50 * sin(t / 205 + CGFloat(k) * 1.9) + 24 * sin(t / 81 + CGFloat(k))))
                }
                context.addLine(to: CGPoint(x: wide, y: 0))
                context.closePath()
                context.setFillColor(shade)
                context.fillPath()
            }
            material.diffuse.contents = context.makeImage()
        }
        material.lightingModel = .constant
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        plane.materials = [material]
        node.geometry = plane
        node.renderingOrder = -60
        node.castsShadow = false
        node.position = SCNVector3(0, size.height / 2 - FightScene.floor, -depth)
        return node
    }
}
