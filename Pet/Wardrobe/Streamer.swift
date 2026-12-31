import SceneKit
import simd

/// A loose end of cloth. It hangs, swings and trails behind in the wind of the pet's own movement.
final class Streamer {
    private static let count = 9
    private let nodes: [SCNNode]
    private var points: [simd_float3] = []
    private var before: [simd_float3] = []
    private var time: Float = 0
    /// Where it is sewn on, in the pose the character was modelled in.
    private let root: simd_float3
    private let step: Float
    private let phase: Float

    /// `length` in centimetres.
    init(root: simd_float3, length: Float, phase: Float) {
        self.root = root
        self.phase = phase
        step = length / Float(Self.count - 1)
        nodes = (0..<Self.count).map { _ in SCNNode() }
    }

    /// The cloth, on joints of its own. They belong straight into the scene, as does the cloth.
    func cloth(width: @escaping (Float) -> Float, thickness: Float, material: SCNMaterial) -> (cloth: SCNNode, joints: [SCNNode]) {
        let steps = 40, sides = 12
        let length = step * Float(Self.count - 1), path = (0...steps).map { simd_float3(0, -length * Float($0) / Float(steps), 0) }
        let solid = Solid.strip(path, out: path.map { _ in simd_float3(0, 0, 1) }, width: width, thickness: thickness)
        var weights: [Float] = [], bones: [UInt16] = []
        for i in solid.points.indices {
            let along = i < path.count * sides ? Float(i / sides) / Float(steps) * Float(Self.count - 1) : i == path.count * sides ? 0 : Float(Self.count - 1)
            let joint = min(Int(along), Self.count - 2), share = along - Float(joint)
            weights += [1 - share, share]
            bones += [UInt16(joint), UInt16(joint + 1)]
        }
        let geometry = solid.geometry(material), node = SCNNode(geometry: geometry), total = solid.points.count
        node.skinner = SCNSkinner(
            baseGeometry: geometry, bones: nodes,
            boneInverseBindTransforms: (0..<Self.count).map { NSValue(scnMatrix4: SCNMatrix4MakeTranslation(0, CGFloat(step) * CGFloat($0), 0)) },
            boneWeights: SCNGeometrySource(
                data: weights.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneWeights, vectorCount: total,
                usesFloatComponents: true, componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8
            ),
            boneIndices: SCNGeometrySource(
                data: bones.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneIndices, vectorCount: total,
                usesFloatComponents: false, componentsPerVector: 2, bytesPerComponent: 2, dataOffset: 0, dataStride: 4
            )
        )
        return (node, nodes)
    }

    /// Call once per frame when the body is where it is going to be drawn. `body` takes points from the modelled
    /// pose to the scene, along with the upper back. `depth` is how far the back sticks out there.
    func advance(body: simd_float4x4, scale: Float, floor: Float, depth: Float, deltaTime: Float) {
        func world(_ p: simd_float3) -> simd_float3 { let q = body * simd_float4(p, 1); return simd_float3(q.x, q.y, q.z) }
        let anchor = world(root), length = step * scale
        if points.isEmpty || simd_distance(points[0], anchor) > 90 * scale {
            points = (0..<Self.count).map { anchor - simd_float3(0, length * Float($0), 0) }
            before = points
        }
        let inverse = body.inverse, steps = 3, dt = min(max(deltaTime, 0.004), 0.034) / Float(steps)
        let start = points[0]
        for k in 1...steps {
            time += dt
            points[0] = start + (anchor - start) * Float(k) / Float(steps)
            for i in 1..<Self.count {
                let velocity = (points[i] - before[i]) / dt, speed = simd_length(velocity)
                before[i] = points[i]
                // Light cloth: the air holds it back almost as much as its weight pulls it down.
                var push = simd_float3(0, -981 * scale, 0) - velocity * 3.6
                let share = Float(i) / Float(Self.count - 1), wave = sin(time * 17 + phase - share * 5)
                push += simd_float3(0, wave * 0.8, cos(time * 13 + phase * 2 - share * 4)) * min(speed, 700 * scale) * 2.2 * share
                points[i] += velocity * dt * 0.995 + push * dt * dt
            }
            for _ in 0..<5 {
                for i in 1..<Self.count {
                    let gap = points[i] - points[i - 1], far = simd_length(gap)
                    guard far > 0.001 else { continue }
                    let fix = gap * (1 - length / far)
                    if i == 1 { points[i] -= fix } else { points[i - 1] += fix * 0.5; points[i] -= fix * 0.5 }
                }
                for i in 1..<Self.count {
                    let q = inverse * simd_float4(points[i], 1)
                    var p = simd_float3(q.x, q.y, q.z)
                    // The back, and whatever is on it.
                    let bag = depth > 0 && abs(p.x) < 10 && p.y > 102 && p.y < 131
                    let back: Float = bag ? -depth : p.y > 134 ? -9.9 : p.y > 128 ? -2.6 : p.y > 104 ? -2.2 : -5.5
                    if p.z > back, p.z < 7, abs(p.x) < 15, p.y > 60 {
                        p.z = back
                        points[i] = world(p)
                    }
                    points[i].y = max(points[i].y, floor + scale)
                }
            }
        }
        let side = simd_normalize(simd_float3(body.columns.0.x, body.columns.0.y, body.columns.0.z))
        for i in 0..<Self.count {
            let up = simd_normalize(points[max(i - 1, 0)] - points[min(i + 1, Self.count - 1)])
            var out = simd_cross(side, up)
            out = simd_length(out) > 0.05 ? simd_normalize(out) : simd_float3(0, 0, 1)
            // Cloth turns a little towards its end, so there is always some of it to see from the side.
            let twist = simd_quatf(angle: (0.35 + 0.5 * Float(i) / Float(Self.count - 1)) * (phase > 1 ? -1 : 1), axis: up)
            out = twist.act(out)
            let across = simd_normalize(simd_cross(up, out))
            nodes[i].simdTransform = simd_float4x4(
                simd_float4(across * scale, 0), simd_float4(up * scale, 0), simd_float4(out * scale, 0), simd_float4(points[i], 1)
            )
        }
    }
}
