import SceneKit
import simd

/// The skin of a character as plain numbers: every point, what carries it, and the faces between them. It puts on any pose without
/// SceneKit, so it can be measured anywhere.
nonisolated struct SkinModel: Sendable {
    /// Where the points are when the character stands the way it was modelled, with its arms out to the sides.
    let points: [simd_float3]
    /// Three points each.
    let faces: [SIMD3<Int32>]
    /// For every point, the joint that carries most of it.
    let owners: [Bone]
    /// For every point, how much of it each joint carries: up to four, the most first.
    let shares: [[(bone: Bone, share: Float)]]
    /// Points on cloth and hair that move by themselves.
    let isLoose: [Bool]

    private struct Hold: Sendable {
        let joint: Bone
        let weight: Float
        /// The point as seen from the joint, with an open hand and with a fist.
        let open: simd_float3
        let fist: simd_float3
    }
    /// Up to four for every point.
    private let holds: [Hold]
    private let firsts: [Int32]

    /// Two hands seen in recordings: one relaxed, one clenched.
    static let hands = (
        open: MotionLoader.fingers("dance/Capoeira Pack/bencao.dae", frame: 0), fist: MotionLoader.fingers("kick/flying-kick.dae", frame: 14)
    )

    init?(_ figure: Figure) {
        guard let scene = MotionLoader.character(), let node = scene.rootNode.childNodes(passingTest: { node, _ in node.skinner != nil }).first, let first = node.skinner else { return nil }
        let body = figure.hasOwnBody ? FigureBody(figure) : nil
        if figure.hasOwnBody, body == nil { return nil }
        guard let geometry = body?.geometry ?? first.baseGeometry ?? node.geometry, let source = geometry.sources(for: .vertex).first else { return nil }
        let names = body?.names ?? first.bones.map { $0.name ?? "" }, inverses = body?.inverses ?? (first.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value) }
        let much = body?.carried ?? first.boneWeights, which = body?.carriers ?? first.boneIndices, count = source.vectorCount
        guard much.vectorCount == count, which.vectorCount == count, names.count == inverses.count else { return nil }
        // Where the texture has a seam, there are several points in the same place. One of them is enough.
        let all = source.floats, much4 = much.floats, which4 = which.whole
        var known: [SIMD3<Int32>: Int32] = [:], kept: [Int] = [], new = [Int32](repeating: 0, count: count), places: [simd_float3] = []
        known.reserveCapacity(count)
        for n in 0..<count {
            let v = simd_float3(all[n].x, all[n].y, all[n].z), key = SIMD3<Int32>(Int32((v.x * 200).rounded()), Int32((v.y * 200).rounded()), Int32((v.z * 200).rounded()))
            if let same = known[key] { new[n] = same; continue }
            new[n] = Int32(kept.count)
            known[key] = new[n]
            kept.append(n)
            places.append(v)
        }
        points = places
        faces = geometry.elements.flatMap(\.triangles).map { SIMD3(new[Int($0.x)], new[Int($0.y)], new[Int($0.z)]) }.filter { $0.x != $0.y && $0.y != $0.z && $0.z != $0.x }

        // From every bone to the joint it goes along with, for both hands.
        let shifts = body?.shifts ?? [:]
        func way(_ name: String, _ hand: [String: simd_quatf]) -> (Bone, simd_float4x4)? {
            var matrix = matrix_identity_float4x4, at = scene.rootNode.childNode(withName: name, recursively: true)
            while let node = at, let name = node.name {
                let plain = name.replacingOccurrences(of: "mixamorig_", with: "")
                if let bone = Bone.allCases.first(where: { $0.name == plain }) { return (bone, matrix) }
                var step = simd_float4x4(hand[plain] ?? node.simdOrientation)
                step.columns.3 = simd_float4(node.simdPosition + (shifts[name] ?? .zero), 1)
                matrix = step * matrix
                at = node.parent
            }
            return nil
        }
        let ways = names.map { name in way(name, Self.hands.open).flatMap { open in way(name, Self.hands.fist).map { (open.0, open.1, $0.1) } } }
        // Joints of loose cloth come after the bones. Here they stay stuck to what they hang on.
        let strands = figure.hasOwnBody ? Strands.shapes(of: figure).flatMap { shape in shape.path.dropFirst().map { _ in names.firstIndex(of: shape.carrier) ?? 0 } } : []
        var holds: [Hold] = [], firsts: [Int32] = [0], owners: [Bone] = [], isLoose: [Bool] = [], shares: [[(bone: Bone, share: Float)]] = []
        holds.reserveCapacity(kept.count * 3)
        let bindings = names.indices.map { own in ways[own].map { ($0.0, $0.1 * inverses[own], $0.2 * inverses[own]) } }
        for (n, old) in kept.enumerated() {
            let weights = much4[old], bones = which4[old], spot = simd_float4(places[n], 1)
            var total: Float = 0, sums: [(bone: Bone, share: Float)] = [], free: Float = 0
            for k in 0..<min(much.componentsPerVector, 4) where weights[k] > 0.001 {
                let weight = weights[k], index = Int(bones[k]), isStrand = index >= names.count
                let own = isStrand ? (strands.indices.contains(index - names.count) ? strands[index - names.count] : 0) : index
                guard let (joint, open, fist) = bindings[own] else { continue }
                let p = open * spot, q = fist * spot
                holds.append(Hold(joint: joint, weight: weight, open: simd_float3(p.x, p.y, p.z), fist: simd_float3(q.x, q.y, q.z)))
                total += weight
                if isStrand { free += weight }
                if let at = sums.firstIndex(where: { $0.bone == joint }) { sums[at].share += weight } else { sums.append((joint, weight)) }
            }
            if total < 0.5 { holds.append(Hold(joint: .hips, weight: 1, open: places[n], fist: places[n])); sums = [(.hips, 1)] }
            sums.sort { $0.share > $1.share }
            firsts.append(Int32(holds.count))
            owners.append(sums[0].bone)
            shares.append(sums)
            isLoose.append(free > 0.3)
        }
        (self.holds, self.firsts, self.owners, self.isLoose, self.shares) = (holds, firsts, owners, isLoose, shares)
    }

    /// Where every point is in a pose, for a body at the origin that faces along z. `grips` are 0 for an open hand and 1 for a fist.
    func shown(_ body: Body, grips: (left: Float, right: Float)) -> [simd_float3] {
        var places = InlineArray<22, simd_float3>(repeating: .zero), turns = InlineArray<22, simd_float3x3>(repeating: matrix_identity_float3x3)
        for bone in Bone.allCases { places[bone.rawValue] = body.place(bone); turns[bone.rawValue] = simd_float3x3(body.turn(bone)) }
        return points.indices.map { n in
            var sum = simd_float3.zero, total: Float = 0
            for k in Int(firsts[n])..<Int(firsts[n + 1]) {
                let hold = holds[k], grip = hold.joint == .leftHand ? grips.left : hold.joint == .rightHand ? grips.right : 0
                let spot = grip <= 0 ? hold.open : hold.open + (hold.fist - hold.open) * min(grip, 1)
                sum += (turns[hold.joint.rawValue] * spot + places[hold.joint.rawValue]) * hold.weight
                total += hold.weight
            }
            return sum / max(total, 1e-4)
        }
    }
}

private nonisolated extension SCNGeometrySource {
    /// Every entry as up to four numbers.
    var floats: [simd_float4] {
        let size = min(componentsPerVector, 4), isDouble = bytesPerComponent == 8
        return data.withUnsafeBytes { bytes in
            (0..<vectorCount).map { n in
                var v = simd_float4.zero
                for k in 0..<size {
                    let at = dataOffset + n * dataStride + k * bytesPerComponent
                    v[k] = isDouble ? Float(bytes.loadUnaligned(fromByteOffset: at, as: Double.self)) : bytes.loadUnaligned(fromByteOffset: at, as: Float.self)
                }
                return v
            }
        }
    }

    var whole: [SIMD4<Int32>] {
        let size = min(componentsPerVector, 4), width = bytesPerComponent, isFloat = usesFloatComponents
        return data.withUnsafeBytes { bytes in
            (0..<vectorCount).map { n in
                var v = SIMD4<Int32>.zero
                for k in 0..<size {
                    let at = dataOffset + n * dataStride + k * width
                    v[k] = switch width {
                    case 1: Int32(bytes.loadUnaligned(fromByteOffset: at, as: UInt8.self))
                    case 2: Int32(bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
                    default: isFloat ? Int32(bytes.loadUnaligned(fromByteOffset: at, as: Float.self)) : Int32(bitPattern: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                    }
                }
                return v
            }
        }
    }
}

private nonisolated extension SCNGeometryElement {
    /// The corners of every face, with larger ones cut into triangles.
    var triangles: [SIMD3<Int32>] {
        let data = data, bytesPerIndex = bytesPerIndex, primitiveCount = primitiveCount
        func index(_ n: Int) -> Int32 {
            data.withUnsafeBytes { bytes in
                switch bytesPerIndex {
                case 1: Int32(bytes.loadUnaligned(fromByteOffset: n, as: UInt8.self))
                case 2: Int32(bytes.loadUnaligned(fromByteOffset: n * 2, as: UInt16.self))
                default: Int32(bitPattern: bytes.loadUnaligned(fromByteOffset: n * 4, as: UInt32.self))
                }
            }
        }
        switch primitiveType {
        case .triangles: return (0..<primitiveCount).map { SIMD3(index($0 * 3), index($0 * 3 + 1), index($0 * 3 + 2)) }
        case .triangleStrip: return (0..<primitiveCount).map { $0 % 2 == 0 ? SIMD3(index($0), index($0 + 1), index($0 + 2)) : SIMD3(index($0 + 1), index($0), index($0 + 2)) }
        case .polygon:
            var result: [SIMD3<Int32>] = [], at = primitiveCount
            for n in 0..<primitiveCount {
                let corners = Int(index(n))
                for k in 1..<max(corners - 1, 1) { result.append(SIMD3(index(at), index(at + k), index(at + k + 1))) }
                at += corners
            }
            return result
        default: return []
        }
    }
}
