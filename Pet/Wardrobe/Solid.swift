import SceneKit
import simd

/// A shape put together from simple parts. In centimetres, in the pose the character was modelled in: arms out to
/// the sides, feet on y = 0, looking along z.
nonisolated struct Solid: Sendable {
    var points: [simd_float3] = []
    var triangles: [UInt32] = []

    mutating func add(_ other: Solid) {
        let base = UInt32(points.count)
        points += other.points
        triangles += other.triangles.map { $0 + base }
    }

    func moved(_ move: (simd_float3) -> simd_float3) -> Solid {
        var copy = self
        copy.points = points.map(move)
        return copy
    }

    /// The same on the other side of the body.
    var mirrored: Solid {
        var copy = moved { simd_float3(-$0.x, $0.y, $0.z) }
        for i in stride(from: 0, to: copy.triangles.count, by: 3) { copy.triangles.swapAt(i + 1, i + 2) }
        return copy
    }

    // MARK: Parts

    /// A band with rounded edges along a path. `out` points away from the body at every point of it.
    static func strip(_ path: [simd_float3], out: [simd_float3], width: (Float) -> Float, thickness: Float, isClosed: Bool = false) -> Solid {
        var solid = Solid()
        let sides = 12, count = path.count
        for i in 0..<count {
            let before = path[isClosed ? (i + count - 1) % count : max(i - 1, 0)], after = path[isClosed ? (i + 1) % count : min(i + 1, count - 1)]
            let along = simd_normalize(after - before)
            let up = simd_normalize(out[i] - along * simd_dot(out[i], along)), side = simd_cross(along, up)
            let w = width(Float(i) / Float(count - 1)) / 2, t = thickness / 2
            for k in 0..<sides {
                let a = (Float(k) + 0.5) / Float(sides) * 2 * .pi
                // Between an ellipse and a box: flat faces, round edges.
                let x = copysign(pow(abs(cos(a)), 0.45), cos(a)), y = copysign(pow(abs(sin(a)), 0.45), sin(a))
                solid.points.append(path[i] + side * x * w + up * y * t)
            }
        }
        solid.join(rings: count, sides: sides, isClosed: isClosed)
        return solid
    }

    /// A round shape about the x axis. `profile` lists distance along the axis and radius.
    static func turned(_ profile: [(x: Float, radius: Float)], at center: simd_float3, stretch: simd_float2 = .one) -> Solid {
        var solid = Solid()
        let sides = 36
        for step in profile {
            for k in 0..<sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                solid.points.append(center + simd_float3(step.x, cos(a) * step.radius * stretch.x, sin(a) * step.radius * stretch.y))
            }
        }
        solid.join(rings: profile.count, sides: sides, isClosed: false)
        return solid
    }

    /// A box with soft edges, a little fuller in the middle like something with things in it.
    static func cushion(center: simd_float3, size: simd_float3, roundness: Float = 0.3) -> Solid {
        var solid = Solid()
        let rings = 28, sides = 44
        func soft(_ x: Float) -> Float { copysign(pow(abs(x), roundness), x) }
        for i in 0...rings {
            let b = (Float(i) / Float(rings) - 0.5) * .pi
            for k in 0..<sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                let p = simd_float3(soft(cos(b)) * soft(cos(a)), soft(sin(b)), soft(cos(b)) * soft(sin(a)))
                solid.points.append(center + p * size / 2)
            }
        }
        solid.join(rings: rings + 1, sides: sides, isClosed: false)
        return solid
    }

    /// A flat shape inside an outline.
    static func plate(_ outline: [simd_float3]) -> Solid {
        let middle = outline.reduce(.zero, +) / Float(outline.count), count = UInt32(outline.count)
        return Solid(points: outline + [middle], triangles: (0..<count).flatMap { [$0, ($0 + 1) % count, count] })
    }

    private mutating func join(rings: Int, sides: Int, isClosed: Bool) {
        for i in 0..<(isClosed ? rings : rings - 1) {
            for k in 0..<sides {
                let a = UInt32(i * sides + k), b = UInt32(i * sides + (k + 1) % sides)
                let c = UInt32((i + 1) % rings * sides + k), d = UInt32((i + 1) % rings * sides + (k + 1) % sides)
                triangles += [a, b, c, b, d, c]
            }
        }
        guard !isClosed else { return }
        for (ring, isFirst) in [(0, true), (rings - 1, false)] {
            let start = ring * sides, middle = UInt32(points.count)
            points.append(points[start..<(start + sides)].reduce(.zero, +) / Float(sides))
            for k in 0..<sides {
                let a = UInt32(start + k), b = UInt32(start + (k + 1) % sides)
                triangles += isFirst ? [b, a, middle] : [a, b, middle]
            }
        }
    }

    /// A smooth curve through a few points.
    static func curve(_ points: [simd_float3], steps: Int, isClosed: Bool = false) -> [simd_float3] {
        let count = points.count, spans = isClosed ? count : count - 1
        func at(_ i: Int) -> simd_float3 { isClosed ? points[(i + count) % count] : points[min(max(i, 0), count - 1)] }
        return (0..<(isClosed ? steps : steps + 1)).map { step in
            let x = Float(step) / Float(steps) * Float(spans), i = min(Int(x), spans - 1), t = x - Float(i)
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            let first = (c - a) * t, second = (a * 2 - b * 5 + c * 4 - d) * t * t, third = (b * 3 - a - c * 3 + d) * t * t * t
            return b + (first + second + third) * 0.5
        }
    }

    // MARK: Drawing

    var normals: [simd_float3] {
        var sums = [simd_float3](repeating: .zero, count: points.count)
        for i in stride(from: 0, to: triangles.count, by: 3) {
            let a = Int(triangles[i]), b = Int(triangles[i + 1]), c = Int(triangles[i + 2])
            let face = simd_cross(points[b] - points[a], points[c] - points[a])
            sums[a] += face
            sums[b] += face
            sums[c] += face
        }
        return sums.map { simd_length($0) > 1e-9 ? simd_normalize($0) : simd_float3(0, 1, 0) }
    }

    func geometry(_ material: SCNMaterial) -> SCNGeometry {
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: points.map { SCNVector3($0) }),
                SCNGeometrySource(normals: normals.map { SCNVector3($0) })
            ],
            elements: [SCNGeometryElement(indices: triangles, primitiveType: .triangles)]
        )
        geometry.materials = [material]
        return geometry
    }
}
