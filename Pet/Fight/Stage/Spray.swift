import AppKit
import SceneKit
import simd

/// Sweat that a hard blow to the head shakes loose. Somebody fresh hardly loses any, somebody at the end of a hard round a lot.
final class Spray {
    /// One blow, ready to be shown. It is kept for the replay.
    nonisolated struct Burst: Sendable {
        /// On screen, in centimetres.
        let place: simd_float3
        let way: simd_float3
        let force: Float
        let isHead: Bool
        /// From 0 for somebody fresh to 1.
        let tiredness: Float
    }

    private struct Drop {
        var place: simd_float3
        var velocity: simd_float3
        let size: Float
        let lifetime: Float
        var age: Float = 0
    }

    private var drops: [Drop] = []
    private let scale: Float
    private let node = SCNNode()
    private let material = SCNMaterial()
    private static let most = 80
    /// Two triangles for each, always the same.
    private static let corners: [UInt16] = (0..<UInt16(most)).flatMap { n in [0, 1, 2, 2, 1, 3].map { $0 + n * 4 } }

    init(scene: SCNScene, scale: Float) {
        self.scale = scale
        material.lightingModel = .constant
        material.diffuse.contents = KickArtwork.standardColors(KickArtwork.puff())
        material.transparency = 0.85
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        material.isDoubleSided = true
        node.renderingOrder = 15
        node.castsShadow = false
        scene.rootNode.addChildNode(node)
        // One that is too small to be seen, so that the graphics card has it ready before the first blow.
        drops = [Drop(place: .zero, velocity: .zero, size: 0.001, lifetime: 0.1)]
        draw()
    }

    func burst(_ burst: Burst) {
        let hard = min(max(burst.force - 0.7, 0), 1.3) / 1.3
        guard burst.isHead, hard > 0.15 else { return }
        let way = simd_length(burst.way) > 0.01 ? simd_normalize(burst.way) : simd_float3(1, 0, 0)
        for _ in 0..<Int((6 + 30 * hard) * (0.2 + 0.8 * burst.tiredness)) where drops.count < Self.most {
            // Off the far side, in the direction of the blow, and a little upwards.
            let wide = simd_float3(.random(in: -0.35...0.35), .random(in: -0.1...0.75), .random(in: -0.4...0.4)), pace = Float.random(in: 130...430) * (0.6 + 0.5 * hard)
            drops.append(Drop(
                place: burst.place + way * Float.random(in: 4...16) + simd_float3(.random(in: -5...5), .random(in: -3...9), .random(in: 4...12)), velocity: simd_normalize(way + wide) * pace,
                size: .random(in: 0.5...1.25), lifetime: .random(in: 0.35...0.7)
            ))
        }
    }

    func update(deltaTime: Float) {
        guard !drops.isEmpty else { return }
        for n in drops.indices {
            drops[n].age += deltaTime
            drops[n].velocity *= exp(-1.6 * deltaTime)
            drops[n].velocity.y -= 981 * deltaTime
            drops[n].place += drops[n].velocity * deltaTime
        }
        drops.removeAll { $0.age >= $0.lifetime || $0.place.y < 0.5 }
        draw()
    }

    func clear() {
        drops = []
        draw()
    }

    private func draw() {
        guard !drops.isEmpty else { node.geometry = nil; return }
        var places: [SIMD3<Float>] = [], spots: [SIMD2<Float>] = [], colors: [SIMD4<Float>] = []
        for drop in drops {
            let t = drop.age / drop.lifetime, pace = simd_length(simd_float2(drop.velocity.x, drop.velocity.y))
            // Fast ones are seen as short streaks.
            let along = pace > 1 ? simd_float3(drop.velocity.x, drop.velocity.y, 0) / pace : simd_float3(1, 0, 0), across = simd_float3(-along.y, along.x, 0), long = drop.size + min(pace * 0.007, 3.2)
            for (a, b) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] as [(Float, Float)] {
                places.append((drop.place + along * (a * long * 0.5) + across * (b * drop.size * 0.5)) * scale)
                spots.append(SIMD2(a * 0.5 + 0.5, b * 0.5 + 0.5))
            }
            colors += Array(repeating: SIMD4(0.97, 0.98, 1, 1 - t * t), count: 4)
        }
        func source(_ data: Data, _ semantic: SCNGeometrySource.Semantic, _ parts: Int, _ stride: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: data, semantic: semantic, vectorCount: places.count, usesFloatComponents: true, componentsPerVector: parts, bytesPerComponent: 4, dataOffset: 0, dataStride: stride)
        }
        let geometry = SCNGeometry(
            sources: [
                source(Data(bytes: places, count: places.count * 16), .vertex, 3, 16), source(Data(bytes: spots, count: spots.count * 8), .texcoord, 2, 8), source(Data(bytes: colors, count: colors.count * 16), .color, 4, 16),
            ],
            elements: [SCNGeometryElement(data: Self.corners.withUnsafeBytes { Data($0.prefix(drops.count * 12)) }, primitiveType: .triangles, primitiveCount: drops.count * 2, bytesPerIndex: 2)]
        )
        geometry.materials = [material]
        node.geometry = geometry
    }
}
