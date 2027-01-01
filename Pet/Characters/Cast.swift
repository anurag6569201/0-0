import SceneKit
import simd

/// The body of a character other than the first one, as it was modelled. `Tools/characters/fit.py` prepares it.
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
    }

    let geometry: SCNGeometry
    /// For every bone, how far its joint is from where the first character has it, and its inverse rest position.
    private let bones: [(name: String, shift: simd_float3, inverse: SCNMatrix4)]
    var rests: [String: simd_float4x4] {
        Dictionary(bones.map { ($0.name, simd_float4x4($0.inverse)) }, uniquingKeysWith: { a, _ in a })
    }
    var shifts: [String: simd_float3] {
        Dictionary(bones.filter { simd_length($0.shift) > 0.001 }.map { ($0.name, $0.shift) }, uniquingKeysWith: { a, _ in a })
    }
    private let weights: SCNGeometrySource
    private let indices: SCNGeometrySource
    /// What hangs on this body and moves by itself.
    private let loose: [Strands.Shape]

    init?(_ figure: Figure) {
        guard let packed = figure.file(Figure.bodyFile).flatMap({ try? Data(contentsOf: $0) }),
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
        var carried = source(.boneWeights, 4, 4), carriers = source(.boneIndices, 4, 2, isFloat: false)
        loose = Strands.shapes(of: figure)
        if !loose.isEmpty {
            func read<Item>(_ data: Data, _ kind: Item.Type) -> [Item] { data.withUnsafeBytes { bytes in (0..<(bytes.count / MemoryLayout<Item>.stride)).map { bytes.loadUnaligned(fromByteOffset: $0 * MemoryLayout<Item>.stride, as: Item.self) } } }
            let places = read(points.data, Float.self), corners = read(data.subdata(in: offset..<(offset + info.triangles * 12)), UInt32.self)
            var much = read(carried.data, simd_float4.self), which = read(carriers.data, SIMD4<UInt16>.self)
            Strands.take(
                loose, points: (0..<count).map { simd_float3(places[$0 * 3], places[$0 * 3 + 1], places[$0 * 3 + 2]) }, triangles: corners,
                bones: info.bones.map { "mixamorig_\($0.name)" }, weights: &much, indices: &which
            )
            carried = SCNGeometrySource(data: much.withUnsafeBytes { Data($0) }, semantic: .boneWeights, vectorCount: count, usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
            carriers = SCNGeometrySource(data: which.withUnsafeBytes { Data($0) }, semantic: .boneIndices, vectorCount: count, usesFloatComponents: false, componentsPerVector: 4, bytesPerComponent: 2, dataOffset: 0, dataStride: 8)
        }
        (weights, indices) = (carried, carriers)
        geometry = SCNGeometry(
            sources: [points, normals, places],
            elements: [SCNGeometryElement(
                data: data.subdata(in: offset..<(offset + info.triangles * 12)), primitiveType: .triangles, primitiveCount: info.triangles, bytesPerIndex: 4
            )]
        )
        guard info.bones.allSatisfy({ $0.shift.count == 3 && $0.inverse.count == 16 }) else { return nil }
        bones = info.bones.map { bone in
            let m = bone.inverse
            return (
                "mixamorig_\(bone.name)", simd_float3(bone.shift[0], bone.shift[1], bone.shift[2]),
                SCNMatrix4(simd_float4x4(SIMD4(m[0..<4]), SIMD4(m[4..<8]), SIMD4(m[8..<12]), SIMD4(m[12..<16])))
            )
        }
    }

    /// The skin as it was read, for measuring it.
    var names: [String] { bones.map(\.name) }
    var inverses: [simd_float4x4] { bones.map { simd_float4x4($0.inverse) } }
    var carried: SCNGeometrySource { weights }
    var carriers: SCNGeometrySource { indices }

    /// The body on the bones that `first` hangs on, and what is loose on it. Nil when one of them is missing.
    func node(sharing first: SCNSkinner) -> (node: SCNNode, strands: Strands?)? {
        let known = Dictionary(first.bones.compactMap { bone in bone.name.map { ($0, bone) } }, uniquingKeysWith: { a, _ in a })
        let used = bones.compactMap { known[$0.name] }
        guard used.count == bones.count else { return nil }
        let node = SCNNode(geometry: geometry)
        node.castsShadow = true
        let strands = loose.isEmpty ? nil : Strands(loose, bones: known, inverses: rests), joints = strands?.joints ?? []
        let skinner = SCNSkinner(
            baseGeometry: geometry, bones: used + joints.map(\.node), boneInverseBindTransforms: (bones.map(\.inverse) + joints.map(\.inverse)).map { NSValue(scnMatrix4: $0) },
            boneWeights: weights, boneIndices: indices
        )
        skinner.skeleton = first.skeleton
        node.skinner = skinner
        return (node, strands)
    }
}

/// Everyone the pet can be, on one skeleton.
///
/// All moves turn the joints of the first character's skeleton. Every joint hangs from a node of its own that can be
/// moved, which gives each bone the length it has in whoever is on stage. So everyone keeps the body they were
/// modelled with, and nothing gets stretched.
nonisolated final class Cast {
    private let first: SCNNode
    private var bodies: [String: (node: SCNNode, strands: Strands?, shifts: [String: simd_float3], rests: [String: simd_float4x4])] = [:]
    /// What is loose on whoever is on stage.
    private(set) var strands: Strands?
    private var mounts: [String: SCNNode] = [:]

    /// `first` is the node with the first character's skin. Characters without a body of their own use it too.
    /// Call before any animation has been added to the bones.
    init(first: SCNNode) {
        self.first = first
        for bone in first.skinner?.bones ?? [] {
            guard let name = bone.name, name != "mixamorig_Hips", let parent = bone.parent else { continue }
            let mount = SCNNode()
            mount.name = "mount_\(name)"
            parent.addChildNode(mount)
            mount.addChildNode(bone)
            mounts[name] = mount
        }
    }

    func has(_ figure: Figure) -> Bool { !figure.hasOwnBody || bodies[figure.id] != nil }

    /// Adds a body that is not seen yet.
    func add(_ body: FigureBody, as figure: Figure, material: SCNMaterial) -> Bool {
        guard bodies[figure.id] == nil, let skinner = first.skinner, let (node, strands) = body.node(sharing: skinner) else { return false }
        body.geometry.materials = [material]
        node.isHidden = true
        first.parent?.addChildNode(node)
        bodies[figure.id] = (node, strands, body.shifts, body.rests)
        return true
    }

    /// Changes who is on stage. Call between two frames.
    func show(_ figure: Figure) {
        let shown = bodies[figure.id]?.node ?? first
        strands = bodies[figure.id]?.strands
        first.isHidden = shown !== first
        for body in bodies.values { body.node.isHidden = shown !== body.node }
        let shifts = bodies[figure.id]?.shifts ?? [:]
        for (name, mount) in mounts { mount.simdPosition = shifts[name] ?? .zero }
    }

    /// Where the sole is below a joint when `figure` stands at rest, as seen from that joint. Nil for those with the
    /// first character's body.
    func pointOnFloor(below bone: SCNNode, of figure: Figure) -> SCNVector3? {
        guard let rests = bodies[figure.id]?.rests, let name = bone.name else { return nil }
        func below(_ rest: simd_float4x4, _ step: simd_float3) -> SCNVector3 {
            let place = rest.inverse * simd_float4(step, 1), point = rest * simd_float4(place.x, 0, place.z, 1)
            return SCNVector3(point.x - step.x, point.y - step.y, point.z - step.z)
        }
        if let rest = rests[name] { return below(rest, .zero) }
        // The tip of the toes does not move any skin. It is a fixed step from the joint before it.
        guard let base = bone.parent?.name, let rest = rests[base] else { return nil }
        return below(rest, bone.simdPosition)
    }
}
