import AppKit
import SceneKit
import simd

/// A drawn line as a solid thing: as thick as a broom handle, rounded at both ends, and with every wobble it was drawn with.
enum InkTube {
    private static let sides = 14

    /// `line` is in centimetres. The geometry is measured from the middle of its points, in units of `scale` to a centimetre.
    static func geometry(_ line: [simd_float2], scale: Float, material: SCNMaterial) -> SCNGeometry {
        let middle = line.reduce(.zero, +) / Float(max(line.count, 1)), path = smooth(line.map { $0 - middle })
        var places: [SCNVector3] = [], normals: [SCNVector3] = [], corners: [Int32] = []
        func ring(_ centre: simd_float2, _ along: simd_float2, _ radius: Float, _ lean: Float) {
            // Across the line in its own plane, and straight out of it.
            let across = simd_float3(-along.y, along.x, 0), out = simd_float3(0, 0, 1), ahead = simd_float3(along.x, along.y, 0)
            for n in 0..<sides {
                let a = Float(n) / Float(sides) * 2 * .pi, way = across * cos(a) + out * sin(a), place = (simd_float3(centre.x, centre.y, 0) + way * radius) * scale
                places.append(SCNVector3(place))
                normals.append(SCNVector3(simd_normalize(way * cos(lean) + ahead * sin(lean))))
            }
        }
        func way(_ i: Int) -> simd_float2 {
            let a = path[max(i - 1, 0)], b = path[min(i + 1, path.count - 1)], d = b - a
            return simd_length(d) > 1e-4 ? simd_normalize(d) : simd_float2(0, 1)
        }
        let radius = Drawing.radius
        for step in stride(from: Float(-1.45), to: -0.1, by: 0.36) { ring(path[0] + way(0) * sin(step) * radius, way(0), cos(step) * radius, step) }
        for i in path.indices {
            // A little thinner towards the end, as a pen leaves the paper.
            let t = Float(i) / Float(max(path.count - 1, 1))
            ring(path[i], way(i), radius * (1 + 0.1 * sin(Float(i) * 1.7) * 0.4) * (t > 0.9 ? 1 - (t - 0.9) * 1.6 : 1), 0)
        }
        let last = path.count - 1
        for step in stride(from: Float(0.36), to: 1.5, by: 0.36) { ring(path[last] + way(last) * sin(step) * radius * 0.84, way(last), cos(step) * radius * 0.84, step) }
        let rings = places.count / sides
        for r in 0..<(rings - 1) {
            for n in 0..<sides {
                let a = Int32(r * sides + n), b = Int32(r * sides + (n + 1) % sides), c = a + Int32(sides), d = b + Int32(sides)
                corners += [a, b, c, b, d, c]
            }
        }
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: places), SCNGeometrySource(normals: normals)], elements: [SCNGeometryElement(indices: corners, primitiveType: .triangles)])
        geometry.materials = [material]
        return geometry
    }

    /// Rounds off the corners between the points.
    private static func smooth(_ line: [simd_float2]) -> [simd_float2] {
        guard line.count > 2 else { return line }
        var result: [simd_float2] = []
        for i in 0..<(line.count - 1) {
            let a = line[max(i - 1, 0)], b = line[i], c = line[i + 1], d = line[min(i + 2, line.count - 1)]
            for step in 0..<3 {
                let t = Float(step) / 3, t2 = t * t, t3 = t2 * t
                let p1 = b * 2, p2 = (c - a) * t, p3 = (a * 2 - b * 5 + c * 4 - d) * t2, p4 = (b * 3 - a - c * 3 + d) * t3
                result.append((p1 + p2 + p3 + p4) * 0.5)
            }
        }
        result.append(line[line.count - 1])
        return result
    }

    /// The inks of both sides: nearly black, one bluish and one reddish.
    static func material(of owner: Int) -> SCNMaterial {
        let color = owner == 0 ? NSColor(srgbRed: 0.07, green: 0.12, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.33, green: 0.05, blue: 0.045, alpha: 1)
        let material = ArenaArtwork.material(nil, color: color, roughness: 0.34)
        material.clearCoat.contents = NSNumber(value: 0.8)
        material.clearCoatRoughness.contents = NSNumber(value: 0.16)
        material.isDoubleSided = true
        return material
    }
}
