import SceneKit
import simd

/// Someone the pet can be.
nonisolated struct Figure: Identifiable, Equatable, Sendable {
    let id: String
    let name: String

    static let jackie = Figure(id: "jackie", name: "Jackie")
    static let all = [
        jackie, Figure(id: "michelle", name: "Michelle"), Figure(id: "aj", name: "Aj"), Figure(id: "ninja", name: "Ninja"), Figure(id: "kachujin", name: "Kachujin"),
        Figure(id: "copzombie", name: "Cop Zombie")
    ]

    /// The names of the pictures the pet is painted with.
    var diffuseFile: String { self == .jackie ? PetConfig.diffuseTexture : "diffuse.png" }

    /// Where the files are, inside the assets. The first character has them at the top.
    var folder: String { self == .jackie ? PetConfig.assetsDirectory : "\(PetConfig.assetsDirectory)/characters/\(id)" }

    func file(_ name: String) -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent(folder).appendingPathComponent(name)
    }

    /// The files are not in the repository, so a character may be missing.
    var isInstalled: Bool { self == .jackie || file("body.dat").map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
}

/// The body of a character other than the first one, as `Tools/characters/fit.py` prepared it.
nonisolated struct FigureBody: @unchecked Sendable {
    private struct Info: Decodable {
        struct Bone: Decodable {
            let name: String
            let shift: [Float]
            let inverse: [Float]
        }
        let points: Int
        let triangles: Int
        let bones: [Bone]
        let firstShape: BodyShape
        let shape: BodyShape
    }

    let geometry: SCNGeometry
    /// For every bone, how far its joint is from where the first character has it, and its inverse rest position.
    let bones: [(name: String, shift: simd_float3, inverse: SCNMatrix4)]
    /// The outlines of the first character's body and of this one.
    let shapes: (first: BodyShape, own: BodyShape)
    private let weights: SCNGeometrySource
    private let indices: SCNGeometrySource

    init?(_ figure: Figure) {
        guard let packed = figure.file("body.dat").flatMap({ try? Data(contentsOf: $0) }),
              let data = try? (packed as NSData).decompressed(using: .zlib) as Data, data.count > 4 else { return nil }
        let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard data.count > length + 4, let info = try? JSONDecoder().decode(Info.self, from: data.subdata(in: 4..<(4 + length))) else { return nil }
        let start = 4 + length + (4 - (length + 4) % 4) % 4, count = info.points
        guard data.count >= start + count * (12 + 12 + 8 + 16 + 8) + info.triangles * 12 else { return nil }
        var offset = start
        func source(_ semantic: SCNGeometrySource.Semantic, _ parts: Int, _ size: Int, isFloat: Bool = true) -> SCNGeometrySource {
            defer { offset += count * parts * size }
            return SCNGeometrySource(
                data: data.subdata(in: offset..<(offset + count * parts * size)), semantic: semantic, vectorCount: count,
                usesFloatComponents: isFloat, componentsPerVector: parts, bytesPerComponent: size, dataOffset: 0, dataStride: parts * size
            )
        }
        let points = source(.vertex, 3, 4), normals = source(.normal, 3, 4), places = source(.texcoord, 2, 4)
        weights = source(.boneWeights, 4, 4)
        indices = source(.boneIndices, 4, 2, isFloat: false)
        geometry = SCNGeometry(
            sources: [points, normals, places],
            elements: [SCNGeometryElement(
                data: data.subdata(in: offset..<(offset + info.triangles * 12)), primitiveType: .triangles, primitiveCount: info.triangles, bytesPerIndex: 4
            )]
        )
        shapes = (info.firstShape, info.shape)
        bones = info.bones.map { bone in
            let m = bone.inverse
            return (
                "mixamorig_\(bone.name)", simd_float3(bone.shift[0], bone.shift[1], bone.shift[2]),
                SCNMatrix4(simd_float4x4(SIMD4(m[0..<4]), SIMD4(m[4..<8]), SIMD4(m[8..<12]), SIMD4(m[12..<16])))
            )
        }
    }

    /// The body on the bones of `skeleton`. Nil when one of them is missing.
    func node(on skeleton: [String: SCNNode], root: SCNNode?) -> SCNNode? {
        let nodes = bones.compactMap { skeleton[$0.name] }
        guard nodes.count == bones.count else { return nil }
        let node = SCNNode(geometry: geometry)
        node.castsShadow = true
        let skinner = SCNSkinner(
            baseGeometry: geometry, bones: nodes, boneInverseBindTransforms: bones.map { NSValue(scnMatrix4: $0.inverse) },
            boneWeights: weights, boneIndices: indices
        )
        skinner.skeleton = root
        node.skinner = skinner
        return node
    }
}

/// Everyone the pet can be, on one skeleton.
///
/// All moves turn the joints of the first character's skeleton. Every joint hangs from a node of its own that can be
/// moved, so the same skeleton takes on the proportions of whoever is on stage.
final class Cast {
    private let first: SCNNode
    private let bones: [String: SCNNode]
    private var mounts: [String: SCNNode] = [:]
    private var bodies: [String: (node: SCNNode, shifts: [String: simd_float3], rests: [String: SCNMatrix4])] = [:]
    private(set) var current = Figure.jackie
    /// Fits the arms of everyone but the first character.
    private(set) var arms: ArmFitter?
    private var fitters: [String: ArmFitter] = [:]
    /// Where every joint of the first character hangs from the one before it.
    private let steps: [String: simd_float3]

    /// Call before any animation has been added to the bones.
    init?(first: SCNNode) {
        guard let skinner = first.skinner, let rests = skinner.boneInverseBindTransforms else { return nil }
        self.first = first
        bones = Dictionary(skinner.bones.compactMap { bone in bone.name.map { ($0, bone) } }, uniquingKeysWith: { a, _ in a })
        steps = bones.mapValues(\.simdPosition)
        for bone in skinner.bones {
            guard let name = bone.name, name != "mixamorig_Hips", let parent = bone.parent else { continue }
            let mount = SCNNode()
            mount.name = "mount_\(name)"
            parent.addChildNode(mount)
            mount.addChildNode(bone)
            mounts[name] = mount
        }
        bodies[Figure.jackie.id] = (first, [:], Dictionary(zip(skinner.bones, rests).compactMap { bone, rest in bone.name.map { ($0, rest.scnMatrix4Value) } }, uniquingKeysWith: { a, _ in a }))
    }

    func has(_ figure: Figure) -> Bool { bodies[figure.id] != nil }

    /// Adds a body that is not seen yet.
    func add(_ body: FigureBody, as figure: Figure, material: SCNMaterial) -> SCNNode? {
        guard bodies[figure.id] == nil, let node = body.node(on: bones, root: first.skinner?.skeleton) else { return nil }
        body.geometry.materials = [material]
        node.isHidden = true
        first.parent?.addChildNode(node)
        bodies[figure.id] = (
            node, Dictionary(uniqueKeysWithValues: body.bones.map { ($0.name, $0.shift) }), Dictionary(uniqueKeysWithValues: body.bones.map { ($0.name, $0.inverse) })
        )
        if let rests = bodies[Figure.jackie.id]?.rests {
            var own = steps
            for bone in body.bones { own[bone.name, default: .zero] += bone.shift }
            fitters[figure.id] = ArmFitter(
                bones: bones, first: .init(steps: steps, rests: rests.mapValues { simd_float4x4($0) }, shape: body.shapes.first),
                own: .init(steps: own, rests: Dictionary(uniqueKeysWithValues: body.bones.map { ($0.name, simd_float4x4($0.inverse)) }), shape: body.shapes.own)
            )
        }
        return node
    }

    /// Changes who is on stage. Call between two frames.
    func show(_ figure: Figure) {
        guard let body = bodies[figure.id] else { return }
        current = figure
        arms = fitters[figure.id]
        for (id, other) in bodies { other.node.isHidden = id != figure.id }
        for (name, mount) in mounts { mount.simdPosition = body.shifts[name] ?? .zero }
    }

    var node: SCNNode { bodies[current.id]?.node ?? first }

    /// Where the sole is below a joint when the pet stands at rest, as seen from that joint.
    func pointOnFloor(below bone: String) -> SCNVector3? {
        guard let rests = bodies[current.id]?.rests else { return nil }
        if let rest = rests[bone] {
            let place = simd_float4x4(rest).inverse.columns.3
            let point = simd_float4x4(rest) * simd_float4(place.x, 0, place.z, 1)
            return SCNVector3(point.x, point.y, point.z)
        }
        // The tip of the toes does not move any skin. It is a fixed step from the joint before it.
        guard let tip = first.skinner?.skeleton?.childNode(withName: bone, recursively: true), let base = tip.parent?.name, let rest = rests[base] else { return nil }
        let step = tip.simdPosition, place = simd_float4x4(rest).inverse * simd_float4(step, 1)
        let point = simd_float4x4(rest) * simd_float4(place.x, 0, place.z, 1)
        return SCNVector3(point.x - step.x, point.y - step.y, point.z - step.z)
    }
}
