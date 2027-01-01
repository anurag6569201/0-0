import AppKit
import SceneKit
import simd

/// Things the pet can put on over its clothes.
nonisolated enum Accessory: String, CaseIterable, Codable, Identifiable, Sendable {
    case headphones, sunglasses, scarf, backpack

    var id: String { rawValue }
    var name: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .headphones: "headphones"
        case .sunglasses: "sunglasses"
        case .scarf: "wind"
        case .backpack: "backpack"
        }
    }

    var usualColor: UInt32 {
        switch self {
        case .headphones: 0x26282D
        case .sunglasses: 0x1B1B1E
        case .scarf: 0x9C2F33
        case .backpack: 0x2F4A4A
        }
    }
}

/// One accessory on the pet's body.
final class WornAccessory {
    let kind: Accessory
    private var nodes: [SCNNode] = []
    private var morphers: [SCNMorpher] = []
    private var materials: [SCNMaterial] = []
    private let tinted: [SCNMaterial]
    private var streamers: [Streamer] = []
    /// The upper back, and what takes it from where it is to the pose the character was modelled in.
    private var back: (bone: SCNNode, rest: simd_float4x4)?
    /// From 0, not there, to 1.
    private var share: CGFloat = 0
    var isWorn = false

    fileprivate init(kind: Accessory, nodes: [(node: SCNNode, parent: SCNNode)], tinted: [SCNMaterial]) {
        self.kind = kind
        self.tinted = tinted
        for (node, parent) in nodes {
            node.castsShadow = true
            node.isHidden = true
            parent.addChildNode(node)
            self.nodes.append(node)
            materials += node.geometry?.materials ?? []
            if let baseGeo = node.geometry {
                let targets = Figure.morphed.compactMap { BodySculpt.morphTarget(from: baseGeo, for: $0, macroOnly: true) }
                if !targets.isEmpty, targets.count == Figure.morphed.count {
                    let morpher = SCNMorpher()
                    morpher.targets = targets
                    node.morpher = morpher
                    morphers.append(morpher)
                }
            }
        }
        for material in materials {
            material.shaderModifiers = [.surface: Self.appearing]
            material.setValue(Float(100_000), forKey: "line")
        }
    }

    fileprivate func attach(_ streamers: [Streamer], to bone: SCNNode, rest: SCNMatrix4) {
        self.streamers = streamers
        back = (bone, simd_float4x4(rest))
    }

    /// Call once per frame when the body is in its final position. `bag` is true when there is a backpack on.
    func flow(scale: CGFloat, floor: CGFloat, bag: Bool, deltaTime: CGFloat) {
        guard share > 0, let back else { return }
        let body = back.bone.presentation.simdWorldTransform * back.rest
        for streamer in streamers {
            streamer.advance(body: body, scale: Float(scale), floor: Float(floor), depth: bag ? 14 : 0, deltaTime: Float(deltaTime))
        }
    }

    func setColor(_ hex: UInt32) {
        for material in tinted {
            material.diffuse.contents = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
    }

    /// Call once per frame. Things come and go from the top down, like the clothes.
    func advance(deltaTime: CGFloat, feet: CGFloat, head: CGFloat) {
        let goal: CGFloat = isWorn ? 1 : 0
        guard share != goal else { return }
        share = isWorn ? min(share + deltaTime / 0.75, 1) : max(share - deltaTime / 0.4, 0)
        let eased = share * share * (3 - 2 * share), top = head + (head - feet) * 0.12
        let line = share >= 1 ? -100_000 : top - (top - feet) * eased
        for material in materials { material.setValue(Float(line), forKey: "line") }
        for node in nodes { node.isHidden = share <= 0 }
    }

    /// Adapts the accessory's 3D fit to the current character's morphed head and torso shape.
    func setMorph(for figure: Figure) {
        let activeIndex = figure.morphIndex
        for morpher in morphers {
            for idx in 0..<morpher.targets.count {
                morpher.setWeight(activeIndex == idx ? 1.0 : 0.0, forTargetAt: idx)
            }
        }
    }

    /// Takes it off in one go, for when someone else comes on.
    func vanish() {
        share = 0
        for node in nodes { node.isHidden = true }
    }

    /// Draws everything once, too small a part to be seen, so that putting it on later does not hold up a frame.
    func warmUp(_ isOn: Bool) {
        guard share == 0, !isWorn else { return }
        for node in nodes { node.isHidden = !isOn }
    }

    private static let appearing = """
    #pragma arguments
    float line;
    #pragma body
    if ((scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y < line) { discard_fragment(); }
    """
}

/// Makes the accessories to measure for the character's body.
final class AccessoryMaker {
    /// The skin of the character, to lay straps on to and to copy the way it bends from.
    private struct Body: @unchecked Sendable {
        var points: [simd_float3] = []
        var normals: [simd_float3] = []
        var corners: [Int] = []
    }

    private let skinner: SCNSkinner
    private let home: SCNNode
    private let body: Body

    /// `character` is the node with the character's skin.
    init?(character: SCNNode) {
        guard let skinner = character.skinner, let home = character.parent, let geometry = character.geometry,
              let points = geometry.sources(for: .vertex).first, let normals = geometry.sources(for: .normal).first else { return nil }
        self.skinner = skinner
        self.home = home
        var body = Body()
        // Asking a source for its data copies all of it, so that happens once and not for every point.
        let pointData = points.data, normalData = normals.data
        // The upper body is enough. The corners of neighbouring triangles are the same points, so most can be left out.
        var seen = Set<simd_int3>()
        for i in stride(from: 0, to: points.vectorCount, by: 1) {
            let p = Self.vector(points, in: pointData, i)
            guard p.y > 104, p.y < 136, abs(p.x) < 17, seen.insert(simd_int3(p * 20)).inserted else { continue }
            body.points.append(p)
            body.normals.append(Self.vector(normals, in: normalData, i))
            body.corners.append(i)
        }
        self.body = body
    }

    private static func vector(_ source: SCNGeometrySource, in data: Data, _ i: Int) -> simd_float3 {
        data.withUnsafeBytes { bytes in
            let start = source.dataOffset + i * source.dataStride
            func part(_ k: Int) -> Float {
                source.bytesPerComponent == 8
                    ? Float(bytes.loadUnaligned(fromByteOffset: start + k * 8, as: Double.self))
                    : bytes.loadUnaligned(fromByteOffset: start + k * 4, as: Float.self)
            }
            return simd_float3(part(0), part(1), part(2))
        }
    }

    func make(_ kind: Accessory) -> WornAccessory? {
        switch kind {
        case .headphones: headphones()
        case .sunglasses: sunglasses()
        case .scarf: scarf()
        case .backpack: backpack()
        }
    }

    // MARK: Putting things on

    /// Something stiff that moves with one bone.
    private func fixed(_ solid: Solid, _ material: SCNMaterial, to bone: String) -> (SCNNode, SCNNode)? {
        guard let index = skinner.bones.firstIndex(where: { $0.name == "mixamorig_\(bone)" }),
              let rest = skinner.boneInverseBindTransforms?[index].scnMatrix4Value else { return nil }
        let node = SCNNode(geometry: solid.geometry(material))
        node.transform = rest
        return (node, skinner.bones[index])
    }

    /// Something soft that bends the way the body below it does. `guide` has the point of the body each point follows.
    private func soft(_ solid: Solid, _ material: SCNMaterial, guide: (Int) -> Int) -> (SCNNode, SCNNode)? {
        let weights = skinner.boneWeights, bones = skinner.boneIndices, count = weights.componentsPerVector
        let weightData = weights.data, boneData = bones.data
        var newWeights: [Float] = [], newBones: [UInt16] = []
        var known: [Int: ([Float], [UInt16])] = [:]
        for i in solid.points.indices {
            let corner = guide(i)
            if known[corner] == nil {
                let all: [(weight: Float, bone: UInt16)] = (0..<count).map { k in
                    let weight = weightData.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: weights.dataOffset + corner * weights.dataStride + k * 4, as: Float.self) }
                    let bone = boneData.withUnsafeBytes { bytes -> UInt16 in
                        let start = bones.dataOffset + corner * bones.dataStride + k * bones.bytesPerComponent
                        return bones.bytesPerComponent == 1 ? UInt16(bytes[start]) : bytes.loadUnaligned(fromByteOffset: start, as: UInt16.self)
                    }
                    return (weight, bone)
                }
                let best = all.sorted { $0.weight > $1.weight }.prefix(4), sum = max(best.reduce(0) { $0 + $1.weight }, 0.001)
                known[corner] = (best.map { $0.weight / sum }, best.map(\.bone))
            }
            newWeights += known[corner]!.0
            newBones += known[corner]!.1
        }
        let geometry = solid.geometry(material), total = solid.points.count
        let node = SCNNode(geometry: geometry)
        let copy = SCNSkinner(
            baseGeometry: geometry, bones: skinner.bones, boneInverseBindTransforms: skinner.boneInverseBindTransforms,
            boneWeights: SCNGeometrySource(
                data: newWeights.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneWeights, vectorCount: total,
                usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16
            ),
            boneIndices: SCNGeometrySource(
                data: newBones.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneIndices, vectorCount: total,
                usesFloatComponents: false, componentsPerVector: 4, bytesPerComponent: 2, dataOffset: 0, dataStride: 8
            )
        )
        copy.skeleton = skinner.skeleton
        node.skinner = copy
        return (node, home)
    }

    private func nearest(to point: simd_float3) -> Int {
        var best = 0, distance = Float.greatestFiniteMagnitude
        for (i, p) in body.points.enumerated() {
            let d = simd_length_squared(p - point)
            if d < distance { distance = d; best = i }
        }
        return best
    }

    /// A band laid on to the body along a few points near it.
    private func laid(_ points: [simd_float3], steps: Int, width: @escaping (Float) -> Float, thickness: Float, gap: Float) -> (solid: Solid, corners: [Int]) {
        var path = Solid.curve(points, steps: steps), out: [simd_float3] = [], corners: [Int] = []
        for p in path {
            let i = nearest(to: p)
            out.append(body.normals[i])
            corners.append(body.corners[i])
        }
        for i in path.indices {
            let near = nearest(to: path[i])
            // On the skin, not in it. A band also spans small hollows instead of following them.
            let height = simd_dot(path[i] - body.points[near], body.normals[near])
            path[i] += body.normals[near] * max(gap + thickness / 2 - height, 0)
        }
        for _ in 0..<4 {
            let p = path, n = out
            for i in 1..<(path.count - 1) {
                path[i] = p[i] * 0.5 + (p[i - 1] + p[i + 1]) * 0.25
                out[i] = simd_normalize(n[i] * 0.5 + (n[i - 1] + n[i + 1]) * 0.25)
            }
        }
        return (Solid.strip(path, out: out, width: width, thickness: thickness), corners)
    }

    private static func material(_ hex: UInt32, roughness: CGFloat, metalness: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        material.roughness.contents = NSNumber(value: Double(roughness))
        material.metalness.contents = NSNumber(value: Double(metalness))
        material.isDoubleSided = true
        return material
    }

    // MARK: The accessories

    private func headphones() -> WornAccessory? {
        let shell = Self.material(Accessory.headphones.usualColor, roughness: 0.42)
        let pad = Self.material(0x17181A, roughness: 0.85), steel = Self.material(0xA9ACB2, roughness: 0.35, metalness: 0.6)
        // Follows the hat: how far it reaches at every angle, seen from the front.
        func reach(_ degrees: Float) -> Float {
            let known: [Float] = [9.7, 11.2, 12.6, 14.2, 15.7, 16.7, 16.8], x = min(degrees, 180 - degrees) / 15, i = min(max(Int(x), 0), 5)
            return known[i] + (known[i + 1] - known[i]) * (x - Float(i))
        }
        func arc(_ from: Float, _ to: Float, above: Float) -> (path: [simd_float3], out: [simd_float3]) {
            let angles = (0...48).map { from + (to - from) * Float($0) / 48 }
            let out = angles.map { simd_float3(cos($0 * .pi / 180), sin($0 * .pi / 180), 0) }
            return (zip(angles, out).map { simd_float3(0, 143, 1.6) + $1 * (reach($0) + above) }, out)
        }
        let top = arc(20, 160, above: 1.35), cushion = arc(58, 122, above: 0.55), ends = arc(8, 24, above: 1.35)
        var shells = Solid.strip(top.path, out: top.out, width: { 2.5 + 0.7 * sin($0 * .pi) }, thickness: 0.8)
        var pads = Solid.strip(cushion.path, out: cushion.out, width: { 2.0 + 0.8 * sin($0 * .pi) }, thickness: 1.1)
        var metal = Solid.strip(ends.path, out: ends.out, width: { _ in 1.1 }, thickness: 0.45)
        metal.add(metal.mirrored)
        let ear = simd_float3(0, 143.2, 1.8), oval = simd_float2(1.1, 0.95)
        let ring = Solid.turned([(9.1, 2.6), (9.0, 3.4), (9.3, 4.1), (10.1, 4.35), (10.9, 4.2), (11.3, 3.9)], at: ear, stretch: oval)
        let cup = Solid.turned([(11.1, 3.7), (11.2, 4.05), (11.8, 4.1), (12.5, 3.85), (13.0, 3.3), (13.1, 2.9), (12.95, 2.75), (13.0, 1.2), (13.05, 0.1)], at: ear, stretch: oval)
        for part in [cup, cup.mirrored] { shells.add(part) }
        for part in [ring, ring.mirrored] { pads.add(part) }
        let nodes = [fixed(shells, shell, to: "Head"), fixed(pads, pad, to: "Head"), fixed(metal, steel, to: "Head")].compactMap(\.self)
        return WornAccessory(kind: .headphones, nodes: nodes, tinted: [shell])
    }

    private func sunglasses() -> WornAccessory? {
        let frame = Self.material(Accessory.sunglasses.usualColor, roughness: 0.3), glass = Self.material(0x0C0E12, roughness: 0.08)
        // The front bends round the face.
        func bent(_ x: Float, _ y: Float) -> simd_float3 { simd_float3(x, y, 13.1 - 0.036 * x * x) }
        let outline = Solid.curve(
            [(1.0, 144.9), (1.7, 146.5), (4.2, 146.8), (7.0, 146.9), (7.35, 145.2), (6.4, 142.3), (4.2, 141.3), (2.0, 142.2)].map { bent($0.0, $0.1) },
            steps: 48, isClosed: true
        )
        let middle = outline.reduce(.zero, +) / Float(outline.count)
        var frames = Solid.strip(outline, out: outline.map { simd_normalize($0 - middle) }, width: { _ in 0.75 }, thickness: 0.6, isClosed: true)
        let temple = Solid.curve([bent(7.5, 146.1), simd_float3(8.6, 145.8, 9.4), simd_float3(9.5, 145.0, 6), simd_float3(9.9, 143.9, 3), simd_float3(9.5, 142.3, 0.6)], steps: 24)
        frames.add(.strip(temple, out: temple.map { _ in simd_float3(1, 0, 0) }, width: { 0.95 - 0.35 * $0 }, thickness: 0.4))
        frames.add(frames.mirrored)
        let bridge = Solid.curve([bent(-1.5, 145.5), bent(0, 145.9), bent(1.5, 145.5)], steps: 10)
        frames.add(.strip(bridge, out: bridge.map { _ in simd_float3(0, 1, 0) }, width: { _ in 0.65 }, thickness: 0.65))
        let lens = Solid.plate(outline)
        var lenses = lens
        lenses.add(lens.mirrored)
        let nodes = [fixed(frames, frame, to: "Head"), fixed(lenses, glass, to: "Head")].compactMap(\.self)
        return WornAccessory(kind: .sunglasses, nodes: nodes, tinted: [frame])
    }

    private func scarf() -> WornAccessory? {
        let wool = Self.material(Accessory.scarf.usualColor, roughness: 0.95)
        var solid = Solid(), corners: [Int] = []
        // Wound round twice, a little unevenly, higher at the back.
        for (turn, size) in [(Float(0), Float(1)), (1, 0.86)] {
            let path = (0..<56).map { step -> simd_float3 in
                let a = Float(step) / 56 * 2 * .pi, wobble = sin(a * 3 + turn * 2) * 0.25
                return simd_float3(sin(a) * (6.2 * size + wobble), 130.9 + turn * 2.1 - cos(a) * 1.3 + sin(a * 2 + turn) * 0.35, 4.2 + cos(a) * (5.9 * size + wobble))
            }
            let ring = Solid.strip(path, out: path.map { simd_normalize(simd_float3($0.x, 1.5, $0.z - 4.2)) }, width: { 3.5 + 0.5 * sin($0 * 19) }, thickness: 2.0, isClosed: true)
            // All of it goes with the neck and the top of the chest.
            let collar = body.corners[nearest(to: simd_float3(0, 129.5, 7.5))]
            solid.add(ring)
            corners += Array(repeating: collar, count: ring.points.count)
        }
        for (side, length) in [(Float(1), Float(15))] {
            let start = simd_float3(3.4 * side, 130.6, 10.2)
            let points = [start] + (1...5).map { simd_float3(start.x + side * 0.35 * Float($0), 130 - length * Float($0) / 5, 12 + 1.2 * Float(min($0, 3))) }
            let end = laid(points, steps: 30, width: { 3.4 + $0 * 1.0 }, thickness: 0.85, gap: side > 0 ? 0.35 : 0.15)
            corners += end.solid.points.indices.map { end.corners[min($0 / 12, end.corners.count - 1)] }
            solid.add(end.solid)
        }
        var nodes = [soft(solid, wool) { corners[$0] }].compactMap(\.self)
        // Two loose ends down the back.
        guard let stage = root(of: home), let index = skinner.bones.firstIndex(where: { $0.name == "mixamorig_Spine2" }),
              let rest = skinner.boneInverseBindTransforms?[index].scnMatrix4Value else { return nil }
        let streamers = [
            Streamer(root: simd_float3(2.6, 130.4, -2.9), length: 40, phase: 0), Streamer(root: simd_float3(-1.6, 131, -3.1), length: 32, phase: 2)
        ]
        for streamer in streamers {
            let (cloth, joints) = streamer.cloth(width: { 3.6 + $0 * 2.2 }, thickness: 0.6, material: wool)
            for joint in joints { stage.addChildNode(joint) }
            nodes.append((cloth, stage))
        }
        let scarf = WornAccessory(kind: .scarf, nodes: nodes, tinted: [wool])
        scarf.attach(streamers, to: skinner.bones[index], rest: rest)
        return scarf
    }

    private func root(of node: SCNNode) -> SCNNode? {
        var top = node
        while let parent = top.parent { top = parent }
        return top
    }

    private func backpack() -> WornAccessory? {
        let cloth = Self.material(Accessory.backpack.usualColor, roughness: 0.8), dark = Self.material(0x1D1F22, roughness: 0.8)
        let steel = Self.material(0xB4B6BA, roughness: 0.35, metalness: 0.6)
        var bag = Solid.cushion(center: simd_float3(0, 116.6, -5.9), size: simd_float3(18.5, 24, 9.4))
        // Narrower at the top.
        bag = bag.moved { p in simd_float3(p.x * (1 - max(p.y - 114, 0) * 0.011), p.y, p.y > 114 ? p.z + (p.z < -5.9 ? (p.y - 114) * 0.12 : 0) : p.z) }
        bag.add(.cushion(center: simd_float3(0, 111.6, -10.8), size: simd_float3(14, 11, 4.4)))
        var trims = Solid()
        func zip(_ points: [simd_float3]) {
            let path = Solid.curve(points, steps: 40)
            trims.add(.strip(path, out: path.map { simd_normalize($0 - simd_float3(0, 115, -5)) }, width: { _ in 0.7 }, thickness: 0.35))
        }
        zip([simd_float3(-8.6, 114, -8.2), simd_float3(-7.9, 123, -7.8), simd_float3(-5.5, 127.9, -7.0), simd_float3(0, 128.7, -6.6), simd_float3(5.5, 127.9, -7.0), simd_float3(7.9, 123, -7.8), simd_float3(8.6, 114, -8.2)])
        zip([simd_float3(-6.3, 115.4, -12.4), simd_float3(-3, 115.9, -12.7), simd_float3(3, 115.9, -12.7), simd_float3(6.3, 115.4, -12.4)])
        let handle = Solid.curve([simd_float3(-2.4, 128, -3), simd_float3(-1.8, 130.4, -3), simd_float3(1.8, 130.4, -3), simd_float3(2.4, 128, -3)], steps: 16)
        trims.add(.strip(handle, out: handle.map { simd_normalize($0 - simd_float3(0, 127, -3)) }, width: { _ in 1.2 }, thickness: 0.5))
        var pulls = Solid.cushion(center: simd_float3(4.6, 114.7, -13.0), size: simd_float3(0.5, 1.7, 0.4))
        pulls.add(.cushion(center: simd_float3(0.8, 127.8, -7.5), size: simd_float3(0.5, 1.7, 0.4)))

        let way: [simd_float3] = [
            simd_float3(5, 125.5, -1.6), simd_float3(6, 128.4, 0.4), simd_float3(6.6, 129.9, 3.5), simd_float3(6.9, 129.2, 7), simd_float3(7, 127, 9.9),
            simd_float3(7, 124, 12.1), simd_float3(7.2, 121, 14.4), simd_float3(7.8, 118, 15.2), simd_float3(8.5, 115, 14.2), simd_float3(9.3, 112.5, 10.8),
            simd_float3(9.6, 111.4, 7.2), simd_float3(9, 111, 3.4), simd_float3(7.6, 110.8, 0.2), simd_float3(6.4, 110.6, -1.8)
        ]
        // Padded over the shoulder, a thin webbing below the arm.
        var straps = Solid(), corners: [Int] = []
        for side in [Float(1), -1] {
            let strap = laid(way.map { simd_float3($0.x * side, $0.y, $0.z) }, steps: 60, width: { $0 < 0.55 ? 3.1 : max(3.1 - ($0 - 0.55) * 14, 1.5) }, thickness: 0.75, gap: 0.12)
            corners += strap.solid.points.indices.map { strap.corners[min($0 / 12, strap.corners.count - 1)] }
            straps.add(strap.solid)
        }
        let nodes = [
            fixed(bag, cloth, to: "Spine2"), fixed(trims, dark, to: "Spine2"), fixed(pulls, steel, to: "Spine2"), soft(straps, dark) { corners[$0] }
        ].compactMap(\.self)
        return WornAccessory(kind: .backpack, nodes: nodes, tinted: [cloth])
    }
}
