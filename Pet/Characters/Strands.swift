import SceneKit
import simd

/// Loose parts of a body that go their own way: strips of cloth hang, swing and slide off the legs, and thick hair lags a little
/// behind the head.
///
/// In the model they are stuck to a single bone. Here each of them gets a row of joints of its own. As long as nobody calls
/// `sway`, they stay where the model has them.
nonisolated final class Strands {
    struct Shape: Sendable {
        /// The bone it is fixed to.
        let carrier: String
        /// Where its joints are in the model, from where it is fixed to its end.
        let path: [simd_float3]
        /// Cloth has nothing but its weight. Anything else goes back to the shape it was modelled in.
        let isCloth: Bool
    }

    /// Who has any. The places were measured in the models.
    static func shapes(of figure: Figure) -> [Shape] {
        switch figure.id {
        case "kachujin":
            // The two ends of the sash, each with a ring at the tip.
            [
                [(-4.5, 109.6, -8.2), (-9.3, 102.2, -10.5), (-13.6, 93.8, -11.3), (-16.1, 87.9, -11.2), (-18, 82, -10.6), (-19.8, 74.4, -9.3), (-22, 65.8, -6.9), (-24.2, 55.6, -5.7)],
                [(3.7, 102.7, -11.6), (9, 94.5, -14.4), (12.2, 88.2, -14.7), (14.5, 82.2, -14.1), (16.4, 76.4, -13.4), (18.3, 68.8, -12.2), (20.3, 59.6, -9.3), (21.6, 50.7, -8.5)],
            ].map { Shape(carrier: "mixamorig_Spine", path: $0.map { simd_float3($0.0, $0.1, $0.2) }, isCloth: true) }
        case "michelle":
            // Her hair stands out on both sides.
            [-1, 1].map { side in Shape(carrier: "mixamorig_Head", path: [simd_float3(side * 11, 145, -5), simd_float3(side * 18, 144, -7), simd_float3(side * 24.5, 143, -8)], isCloth: false) }
        default: []
        }
    }

    /// What they slide off: from one bone to another, this thick.
    private static let solids: [(String, String, Float)] = [
        ("Hips", "Spine1", 13), ("Spine1", "Spine2", 12.5), ("LeftUpLeg", "LeftLeg", 10.5), ("RightUpLeg", "RightLeg", 10.5), ("LeftLeg", "LeftFoot", 8), ("RightLeg", "RightFoot", 8),
    ]

    // MARK: The skin

    /// Hands the pieces of the mesh that belong to a strand over to its joints. They come after the bones there are, in the order
    /// of `joints`.
    static func take(_ shapes: [Shape], points: [simd_float3], triangles: [UInt32], bones: [String], weights: inout [simd_float4], indices: inout [SIMD4<UInt16>]) {
        // Pieces are what hangs together. Along the seams of the texture there are two points in one place.
        var ids: [SIMD3<Int32>: Int] = [:], parents: [Int] = []
        let spots = points.map { point in
            let key = SIMD3<Int32>(Int32((point.x * 50).rounded()), Int32((point.y * 50).rounded()), Int32((point.z * 50).rounded()))
            if let id = ids[key] { return id }
            ids[key] = parents.count
            parents.append(parents.count)
            return parents.count - 1
        }
        func find(_ id: Int) -> Int {
            var id = id
            while parents[id] != id { parents[id] = parents[parents[id]]; id = parents[id] }
            return id
        }
        for n in stride(from: 0, to: triangles.count - 2, by: 3) {
            let first = find(spots[Int(triangles[n])])
            for k in 1...2 { parents[find(spots[Int(triangles[n + k])])] = first }
        }
        var next = bones.count
        for shape in shapes {
            guard let carrier = bones.firstIndex(of: shape.carrier) else { next += shape.path.count - 1; continue }
            // The upper end is close to other things, so only the rest tells which pieces it is.
            let pieces = Set(shape.path.dropFirst(2).compactMap { joint in points.indices.min { simd_distance_squared(points[$0], joint) < simd_distance_squared(points[$1], joint) } }.map { find(spots[$0]) })
            for n in points.indices where pieces.contains(find(spots[n])) {
                let (at, _) = along(shape.path, points[n])
                // Two strands can be part of one piece, and each takes what is on its side.
                guard shape.isCloth || points[n].x * shape.path[1].x > 0 && at > 0 else { continue }
                let joint = min(Int(at), shape.path.count - 2), part = at - Float(joint)
                func bone(_ joint: Int) -> UInt16 { UInt16(joint == 0 ? carrier : next + joint - 1) }
                weights[n] = simd_float4(1 - part, part, 0, 0)
                indices[n] = SIMD4(bone(joint), bone(joint + 1), 0, 0)
            }
            next += shape.path.count - 1
        }
    }

    /// How many joints along a path a place is, and how far from it.
    private static func along(_ path: [simd_float3], _ place: simd_float3) -> (at: Float, far: Float) {
        var best: (Float, Float) = (0, .infinity)
        for n in 0..<(path.count - 1) {
            let way = path[n + 1] - path[n], share = min(max(simd_dot(place - path[n], way) / simd_length_squared(way), 0), 1), far = simd_distance(path[n] + way * share, place)
            if far < best.1 { best = (Float(n) + share, far) }
        }
        return best
    }

    // MARK: The joints

    private struct Strand {
        let shape: Shape
        let carrier: SCNNode
        let nodes: [SCNNode]
        /// From the model to the carrier.
        let rest: simd_float4x4
        let lengths: [Float]
        var places: [simd_float3] = []
        var last: [simd_float3] = []
        /// Where the joints would be if they were still stuck to the bone.
        var guides: [simd_float3] = []
    }

    private var strands: [Strand] = []
    private let solids: [(from: SCNNode, to: SCNNode, thick: Float)]
    private var around: [(simd_float3, simd_float3)] = []
    /// New bones, and where they are at rest.
    private(set) var joints: [(node: SCNNode, inverse: SCNMatrix4)] = []

    /// `bones` are the nodes that carry the body, and `inverses` their inverse rest positions.
    init(_ shapes: [Shape], bones: [String: SCNNode], inverses: [String: simd_float4x4]) {
        solids = Self.solids.compactMap { from, to, thick in
            guard let from = bones["mixamorig_\(from)"], let to = bones["mixamorig_\(to)"] else { return nil }
            return (from, to, thick)
        }
        for shape in shapes {
            guard let carrier = bones[shape.carrier], let rest = inverses[shape.carrier] else { continue }
            let nodes = shape.path.dropFirst().map { place in
                let node = SCNNode()
                node.simdTransform = rest * simd_float4x4(translation: place)
                carrier.addChildNode(node)
                joints.append((node, SCNMatrix4(simd_float4x4(translation: -place))))
                return node
            }
            strands.append(Strand(shape: shape, carrier: carrier, nodes: nodes, rest: rest, lengths: zip(shape.path, shape.path.dropFirst()).map { simd_distance($0, $1) }))
        }
    }

    // MARK: Moving

    private static let step: Float = 1.0 / 120

    /// Goes on by `deltaTime` seconds. Call when the body is in its pose. Without a time, or after a jump, everything just hangs.
    /// `floor` is how high the floor is, in the units of the scene. The pet is moved by animations, so it has to be looked at as it
    /// is shown.
    func sway(deltaTime: Float?, floor: Float, isShown: Bool = false) {
        guard !strands.isEmpty else { return }
        func world(_ node: SCNNode) -> simd_float4x4 { isShown ? node.presentation.simdWorldTransform : node.simdWorldTransform }
        let unit = simd_length(world(strands[0].carrier).columns.0.xyz)
        guard unit > 1e-4, unit.isFinite else { return }
        // Everything is worked out in centimetres.
        let now = solids.map { (world($0.from).columns.3.xyz / unit, world($0.to).columns.3.xyz / unit) }, before = around.count == now.count ? around : now
        around = now
        for n in strands.indices {
            let carrier = world(strands[n].carrier), model = carrier * strands[n].rest
            let guides = strands[n].shape.path.map { (model * simd_float4($0, 1)).xyz / unit }, past = strands[n].guides
            strands[n].guides = guides
            if let deltaTime, deltaTime >= 0, deltaTime < 0.2, past.count == guides.count, simd_distance(past[0], guides[0]) < 60 {
                let steps = min(Int((deltaTime / Self.step).rounded()), 12)
                for k in 0..<max(steps, 0) {
                    let share = simd_float3(repeating: Float(k + 1) / Float(steps))
                    advance(&strands[n], zip(past, guides).map { simd_mix($0, $1, share) }, zip(before, now).map { (simd_mix($0.0, $1.0, share), simd_mix($0.1, $1.1, share)) }, floor / unit)
                }
                // Too little time for a step of its own: it goes along, and the next picture makes up for it.
                if steps == 0 { for k in strands[n].places.indices { strands[n].places[k] += guides[k] - past[k]; strands[n].last[k] += guides[k] - past[k] } }
            } else {
                (strands[n].places, strands[n].last) = (guides, guides)
                for _ in 0..<90 { advance(&strands[n], guides, now, floor / unit, isSettling: true) }
            }
            place(strands[n], carrier, model, unit)
        }
    }

    private func advance(_ strand: inout Strand, _ guides: [simd_float3], _ bodies: [(simd_float3, simd_float3)], _ floor: Float, isSettling: Bool = false) {
        let step = Self.step, count = strand.places.count, isCloth = strand.shape.isCloth
        for n in 1..<count {
            let pace = (strand.places[n] - strand.last[n]) / step
            strand.last[n] = strand.places[n]
            // Cloth is light and broad, so the air slows it down the more the faster it goes.
            let left = isCloth ? 1 / (1 + step * (isSettling ? 9 : 1.1 + simd_length(pace) * 0.005)) : 0.915
            strand.places[n] += pace * left * step
            if isCloth { strand.places[n].y -= 981 * step * step } else { strand.places[n] += (guides[n] - strand.places[n]) * 0.03 }
        }
        strand.places[0] = guides[0]
        for _ in 0..<8 {
            for n in 1..<count {
                let way = strand.places[n] - strand.places[n - 1], far = max(simd_length(way), 1e-4), off = way * (1 - strand.lengths[n - 1] / far)
                // The ring at the tip is heavier than the cloth.
                let give: Float = n == 1 ? 1 : n == count - 1 && isCloth ? 0.3 : 0.5
                strand.places[n] -= off * give
                if n > 1 { strand.places[n - 1] += off * (1 - give) }
            }
            guard isCloth else { continue }
            // It leaves the knot the way it was sewn on, and does not fold flat.
            strand.places[1] += (guides[1] - strand.places[1]) * 0.2
            for n in 2..<count {
                let way = strand.places[n] - strand.places[n - 2], far = max(simd_length(way), 1e-4), least = (strand.lengths[n - 1] + strand.lengths[n - 2]) * 0.8
                if far < least { strand.places[n] += way / far * (least - far) * 0.5; strand.places[n - 2] -= n > 2 ? way / far * (least - far) * 0.25 : .zero }
                for (body, solid) in zip(bodies, solids) {
                    let axis = body.1 - body.0, share = min(max(simd_dot(strand.places[n] - body.0, axis) / max(simd_length_squared(axis), 1e-4), 0), 1)
                    let out = strand.places[n] - body.0 - axis * share, away = max(simd_length(out), 1e-4)
                    guard away < solid.thick + 1 else { continue }
                    strand.places[n] += out / away * (solid.thick + 1 - away)
                    // Cloth on cloth drags.
                    strand.last[n] += (strand.places[n] - strand.last[n]) * 0.06
                }
                if strand.places[n].y < floor + 0.8 {
                    strand.places[n].y = floor + 0.8
                    strand.last[n] += (strand.places[n] - strand.last[n]) * 0.2
                }
            }
        }
    }

    /// Turns every joint the shortest way from the direction the cloth had in the model to the one it has now.
    private func place(_ strand: Strand, _ carrier: simd_float4x4, _ model: simd_float4x4, _ unit: Float) {
        let back = carrier.inverse, path = strand.shape.path, turn = simd_quatf(simd_float3x3(model.columns.0.xyz / unit, model.columns.1.xyz / unit, model.columns.2.xyz / unit))
        for n in 1..<path.count {
            let to = min(n + 1, path.count - 1), then = turn.act(simd_normalize(path[to] - path[n - 1])), now = simd_normalize(strand.places[to] - strand.places[n - 1])
            guard now.x.isFinite else { continue }
            let whole = simd_quatf(from: then, to: now) * turn
            var result = simd_float4x4(whole)
            for k in 0..<3 { result[k] *= unit }
            result.columns.3 = simd_float4(strand.places[n] * unit, 1)
            strand.nodes[n - 1].simdTransform = back * result
        }
    }
}

nonisolated private extension simd_float4x4 {
    init(translation: simd_float3) {
        self = matrix_identity_float4x4
        columns.3 = simd_float4(translation, 1)
    }
}
