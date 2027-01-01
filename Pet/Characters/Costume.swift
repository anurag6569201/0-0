import AppKit
import SceneKit
import simd

/// The sculpted 3D gear that distinguishes each character on Jackie's shared skeleton.
final class WornCostume {
    enum TintRole {
        case hat, badge, top, sleeves, trim, belt, hair
    }

    let figure: Figure
    private var entries: [(node: SCNNode, conflict: Accessory?)] = []
    private var materials: [SCNMaterial] = []
    private var tinted: [(material: SCNMaterial, role: TintRole, fallback: UInt32)] = []
    private var streamers: [(streamer: Streamer, bone: SCNNode, rest: simd_float4x4)] = []
    private var isShown = false
    private var hiddenByAccessory: Set<Accessory> = []

    fileprivate init(
        figure: Figure,
        entries: [(node: SCNNode, parent: SCNNode, conflict: Accessory?)],
        tinted: [(material: SCNMaterial, role: TintRole, fallback: UInt32)],
        streamers: [(streamer: Streamer, bone: SCNNode, rest: SCNMatrix4)]
    ) {
        self.figure = figure
        self.tinted = tinted
        self.streamers = streamers.map { ($0.streamer, $0.bone, simd_float4x4($0.rest)) }
        var seen = Set<ObjectIdentifier>()
        for item in entries {
            item.node.castsShadow = true
            item.node.isHidden = true
            item.parent.addChildNode(item.node)
            self.entries.append((item.node, item.conflict))
            for mat in item.node.geometry?.materials ?? [] where seen.insert(ObjectIdentifier(mat)).inserted {
                materials.append(mat)
            }
        }
        for material in materials {
            material.shaderModifiers = [.surface: Self.dissolving]
            material.setValue(Float(100_000), forKey: "ceiling")
        }
    }

    func setVisible(_ visible: Bool, accessories: Set<Accessory>) {
        isShown = visible
        hiddenByAccessory = accessories
        refreshVisibility()
    }

    func updateAccessories(_ accessories: Set<Accessory>) {
        hiddenByAccessory = accessories
        refreshVisibility()
    }

    private func refreshVisibility() {
        for entry in entries {
            let blocked = entry.conflict.map { hiddenByAccessory.contains($0) } ?? false
            entry.node.isHidden = !isShown || blocked
        }
    }

    func setCeiling(_ ceiling: Float) {
        for material in materials {
            material.setValue(ceiling, forKey: "ceiling")
        }
    }

    func updateColors(for outfit: Outfit) {
        for item in tinted {
            let hex: UInt32
            switch item.role {
            case .hat:
                hex = outfit.cloths[.hat]?.color ?? item.fallback
            case .badge:
                hex = outfit.cloths[.sockBand]?.color ?? outfit.cloths[.trim]?.color ?? item.fallback
            case .top:
                hex = outfit.cloths[.top]?.color ?? item.fallback
            case .sleeves:
                hex = outfit.cloths[.sleeves]?.color ?? outfit.cloths[.top]?.color ?? item.fallback
            case .trim:
                hex = outfit.cloths[.trim]?.color ?? outfit.cloths[.belt]?.color ?? item.fallback
            case .belt:
                hex = outfit.cloths[.belt]?.color ?? outfit.cloths[.trim]?.color ?? item.fallback
            case .hair:
                hex = outfit.cloths[.hair]?.color ?? item.fallback
            }
            item.material.diffuse.contents = Self.nsColor(hex)
        }
    }

    func flow(scale: CGFloat, floor: CGFloat, bag: Bool, deltaTime: CGFloat) {
        guard isShown, !streamers.isEmpty else { return }
        for item in streamers {
            let body = item.bone.presentation.simdWorldTransform * item.rest
            item.streamer.advance(
                body: body, scale: Float(scale), floor: Float(floor),
                depth: bag ? 14 : 0, deltaTime: Float(deltaTime)
            )
        }
    }

    func warmUp(_ isOn: Bool) {
        guard !isShown else { return }
        for entry in entries { entry.node.isHidden = !isOn }
    }

    fileprivate static func nsColor(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 255) / 255,
            green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: 1
        )
    }

    private static let dissolving = """
    #pragma arguments
    float ceiling;
    #pragma body
    float height = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).y;
    if (height > ceiling - 60.0) {
        float2 grain = floor(in.fragmentPosition.xy / 2.0);
        if (height + fract(sin(dot(grain, float2(12.9898, 78.233))) * 43758.5453) * 60.0 > ceiling) { discard_fragment(); }
    }
    """
}

/// Builds sculpted 3D gear directly onto Jackie's base mesh and skeleton.
final class CostumeMaker {
    private struct BodySample {
        var points: [simd_float3] = []
        var normals: [simd_float3] = []
        var corners: [Int] = []
    }

    private let skinner: SCNSkinner
    private let home: SCNNode
    private let rawBody: BodySample
    private var activeBody: BodySample
    private var activeFigure: Figure = .jackie

    init?(character: SCNNode) {
        guard let skinner = character.skinner,
              let home = character.parent,
              let geometry = character.geometry,
              let points = geometry.sources(for: .vertex).first,
              let normals = geometry.sources(for: .normal).first else { return nil }
        self.skinner = skinner
        self.home = home
        var sample = BodySample()
        var seen = Set<simd_int3>()
        // Asking a source for its data copies all of it, so that happens once and not for every point.
        let pointData = points.data, normalData = normals.data
        for i in 0..<points.vectorCount {
            let p = Self.vector(points, in: pointData, i)
            guard p.y > 90, p.y < 142, abs(p.x) < 20, seen.insert(simd_int3(p * 20)).inserted else { continue }
            sample.points.append(p)
            sample.normals.append(Self.vector(normals, in: normalData, i))
            sample.corners.append(i)
        }
        self.rawBody = sample
        self.activeBody = sample
    }

    /// Evaluates the sculpted torso/neck sample points & normals for `figure` so straps, collars & badges sit flush.
    private func prepareBody(for figure: Figure) {
        activeFigure = figure
        guard figure != .jackie else { activeBody = rawBody; return }
        var morphed = BodySample()
        morphed.points.reserveCapacity(rawBody.points.count)
        morphed.normals.reserveCapacity(rawBody.normals.count)
        morphed.corners = rawBody.corners
        let h: Float = 0.16
        for i in rawBody.points.indices {
            let p = rawBody.points[i], n = rawBody.normals[i]
            let q = BodySculpt.macro(p, for: figure)
            let fx = (BodySculpt.macro(p + simd_float3(h, 0, 0), for: figure) - BodySculpt.macro(p - simd_float3(h, 0, 0), for: figure)) / (2 * h)
            let fy = (BodySculpt.macro(p + simd_float3(0, h, 0), for: figure) - BodySculpt.macro(p - simd_float3(0, h, 0), for: figure)) / (2 * h)
            let fz = (BodySculpt.macro(p + simd_float3(0, 0, h), for: figure) - BodySculpt.macro(p - simd_float3(0, 0, h), for: figure)) / (2 * h)
            let cof = simd_float3x3(columns: (simd_cross(fy, fz), simd_cross(fz, fx), simd_cross(fx, fy)))
            let tn = cof * n
            morphed.points.append(q)
            morphed.normals.append(simd_length(tn) > 1e-6 ? simd_normalize(tn) : n)
        }
        activeBody = morphed
    }

    private var body: BodySample { activeBody }

    func make(for figure: Figure) -> WornCostume? {
        prepareBody(for: figure)
        switch figure.id {
        case "michelle": return michelle(figure)
        case "aj": return aj(figure)
        case "ninja": return ninja(figure)
        case "kachujin": return kachujin(figure)
        case "copzombie": return copzombie(figure)
        default: return nil
        }
    }

    // MARK: - Rigging Helpers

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

    private static func material(_ hex: UInt32, roughness: CGFloat, metalness: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = WornCostume.nsColor(hex)
        m.roughness.contents = NSNumber(value: Double(roughness))
        m.metalness.contents = NSNumber(value: Double(metalness))
        m.isDoubleSided = true
        return m
    }

    private func boneAndRest(_ bone: String) -> (SCNNode, SCNMatrix4)? {
        guard let index = skinner.bones.firstIndex(where: { $0.name == "mixamorig_\(bone)" }),
              let rest = skinner.boneInverseBindTransforms?[index].scnMatrix4Value else { return nil }
        return (skinner.bones[index], rest)
    }

    private func fixed(
        _ solid: Solid,
        _ material: SCNMaterial,
        to bone: String,
        conflict: Accessory? = nil,
        followsSculpt: Bool = true
    ) -> (SCNNode, SCNNode, Accessory?)? {
        guard let (boneNode, rest) = boneAndRest(bone) else { return nil }
        let fig = activeFigure
        let fitted = (followsSculpt && fig != .jackie) ? solid.moved { BodySculpt.macro($0, for: fig) } : solid
        let node = SCNNode(geometry: fitted.geometry(material))
        node.transform = rest
        return (node, boneNode, conflict)
    }

    /// Sculpted 3D eyebrows positioned on the morphed face surface (`Head`).
    private func sculptedBrows(
        figure: Figure,
        leftPoints: [simd_float3],
        rightPoints: [simd_float3]? = nil,
        thickness: Float = 0.42,
        width: @escaping (Float) -> Float = { 0.82 - 0.30 * $0 }
    ) -> Solid {
        var result = Solid()
        let right = rightPoints ?? leftPoints.map { simd_float3(-$0.x, $0.y, $0.z) }
        for pts in [leftPoints, right] {
            let curve = Solid.curve(pts.map { BodySculpt.full($0, for: figure) }, steps: 14)
            let out = curve.map { simd_normalize(simd_float3($0.x * 0.22, 0.15, 1.0)) }
            result.add(Solid.strip(curve, out: out, width: width, thickness: thickness))
        }
        return result
    }

    private func soft(_ solid: Solid, _ material: SCNMaterial, conflict: Accessory? = nil, guide: (Int) -> Int) -> (SCNNode, SCNNode, Accessory?)? {
        let weights = skinner.boneWeights, bones = skinner.boneIndices, count = weights.componentsPerVector
        let weightData = weights.data, boneData = bones.data
        var newWeights: [Float] = [], newBones: [UInt16] = []
        var known: [Int: ([Float], [UInt16])] = [:]
        for i in solid.points.indices {
            let corner = guide(i)
            if known[corner] == nil {
                let all: [(weight: Float, bone: UInt16)] = (0..<count).map { k in
                    let weight = weightData.withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: weights.dataOffset + corner * weights.dataStride + k * 4, as: Float.self)
                    }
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
        return (node, home, conflict)
    }

    private func nearest(to point: simd_float3) -> Int {
        var best = 0, distance = Float.greatestFiniteMagnitude
        for (i, p) in body.points.enumerated() {
            let d = simd_length_squared(p - point)
            if d < distance { distance = d; best = i }
        }
        return best
    }

    private func laid(_ points: [simd_float3], steps: Int, width: @escaping (Float) -> Float, thickness: Float, gap: Float) -> (solid: Solid, corners: [Int]) {
        var path = Solid.curve(points, steps: steps), out: [simd_float3] = [], corners: [Int] = []
        for p in path {
            let i = nearest(to: p)
            out.append(body.normals[i])
            corners.append(body.corners[i])
        }
        for i in path.indices {
            let near = nearest(to: path[i])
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

    private func sceneRoot() -> SCNNode? {
        var top = home
        while let parent = top.parent { top = parent }
        return top
    }

    // MARK: - Sculpting Primitives

    /// Watertight lofted 3D shell with thickness between open or closed cross-section rows.
    private static func shell(rows: [[simd_float3]], thickness: Float) -> Solid {
        guard let cols = rows.first?.count, rows.count >= 2, cols >= 2 else { return Solid() }
        let rCount = rows.count
        var normals = Array(repeating: Array(repeating: simd_float3(0, 0, 1), count: cols), count: rCount)
        for r in 0..<rCount {
            let rPrev = max(r - 1, 0), rNext = min(r + 1, rCount - 1)
            for c in 0..<cols {
                let cPrev = max(c - 1, 0), cNext = min(c + 1, cols - 1)
                let du = rows[r][cNext] - rows[r][cPrev]
                let dv = rows[rNext][c] - rows[rPrev][c]
                let cross = simd_cross(du, dv)
                normals[r][c] = simd_length(cross) > 1e-5 ? simd_normalize(cross) : simd_float3(0, 1, 0)
            }
        }
        var pts: [simd_float3] = []
        let half = thickness * 0.5
        for r in 0..<rCount {
            for c in 0..<cols { pts.append(rows[r][c] + normals[r][c] * half) }
        }
        for r in 0..<rCount {
            for c in 0..<cols { pts.append(rows[r][c] - normals[r][c] * half) }
        }
        let nFront = UInt32(rCount * cols)
        var tris: [UInt32] = []
        func idx(_ r: Int, _ c: Int) -> UInt32 { UInt32(r * cols + c) }
        for r in 0..<(rCount - 1) {
            for c in 0..<(cols - 1) {
                let a = idx(r, c), b = idx(r, c + 1), d = idx(r + 1, c), e = idx(r + 1, c + 1)
                tris += [a, b, d, b, e, d]
                tris += [nFront + a, nFront + d, nFront + b, nFront + b, nFront + d, nFront + e]
            }
        }
        // Stitch perimeter walls
        for c in 0..<(cols - 1) {
            let t0 = idx(0, c), t1 = idx(0, c + 1)
            tris += [t0, nFront + t0, t1, t1, nFront + t0, nFront + t1]
            let b0 = idx(rCount - 1, c), b1 = idx(rCount - 1, c + 1)
            tris += [b0, b1, nFront + b0, b1, nFront + b1, nFront + b0]
        }
        for r in 0..<(rCount - 1) {
            let l0 = idx(r, 0), l1 = idx(r + 1, 0)
            tris += [l0, l1, nFront + l0, l1, nFront + l1, nFront + l0]
            let k0 = idx(r, cols - 1), k1 = idx(r + 1, cols - 1)
            tris += [k0, nFront + k0, k1, k1, nFront + k0, nFront + k1]
        }
        return Solid(points: pts, triangles: tris)
    }

    /// Curved baseball / officer cap visor brim seated cleanly onto Jackie's head ellipse `(0, 148.9, 1.65)`.
    private static func capVisor(forward: Bool, reach: Float, archDrop: Float, tipDrop: Float, halfAngleDeg: Float = 54) -> Solid {
        let cols = 25, rowsCount = 8
        let sign: Float = forward ? 1 : -1
        let yBase: Float = forward ? 148.9 : 148.0
        var grid: [[simd_float3]] = []
        for r in 0..<rowsCount {
            let v = Float(r) / Float(rowsCount - 1)
            // Taper width smoothly toward the outer tip of the brim
            let span = halfAngleDeg * (1.0 - 0.22 * v * v) * .pi / 180
            var row: [simd_float3] = []
            for c in 0..<cols {
                let u = (Float(c) / Float(cols - 1)) * 2 - 1 // -1 .. +1
                let a = u * span
                let baseX = sin(a) * 10.45
                let baseZ: Float = 1.65 + sign * cos(a) * 11.15
                let outX = sin(a) * (10.45 + reach * 0.16 * v)
                let outZ = baseZ + sign * reach * v * (0.72 + 0.28 * cos(a))
                let x = baseX * (1 - v) + outX * v
                let y = yBase - tipDrop * v - archDrop * (u * u) * (0.35 + 0.65 * v)
                row.append(simd_float3(x, y, outZ))
            }
            grid.append(row)
        }
        // Flip row order when backwards so outward normal points +Y (upward)
        let ordered = forward ? grid.reversed() : grid
        return shell(rows: Array(ordered), thickness: 0.62)
    }

    /// Headband ring hugging Jackie's head/hat rim at `y ≈ 148.8`.
    private static func headRing(y: Float = 148.8, tilt: Float = 0.35, width: Float = 2.0, thickness: Float = 0.55) -> Solid {
        let steps = 56
        let path = (0..<steps).map { step -> simd_float3 in
            let a = Float(step) / Float(steps) * 2 * .pi
            return simd_float3(sin(a) * 10.72, y - cos(a) * tilt, 1.65 + cos(a) * 11.35)
        }
        let out = path.map { simd_normalize(simd_float3($0.x, 0.15, $0.z - 1.65)) }
        return Solid.strip(path, out: out, width: { _ in width }, thickness: thickness, isClosed: true)
    }

    // MARK: - 1. Michelle (Forward Snapback Cap + Wrap Sport Visor Shades + Side Space-Buns)

    private func michelle(_ figure: Figure) -> WornCostume? {
        let capMat = Self.material(0xD84B57, roughness: 0.68)
        let accentMat = Self.material(0xF6D365, roughness: 0.35, metalness: 0.25)
        let lensMat = Self.material(0x131822, roughness: 0.08, metalness: 0.2)
        let hairMat = Self.material(0x3A2520, roughness: 0.78)

        // Snapback cap band + curved forward visor brim + top button
        var cap = Self.headRing(y: 148.9, tilt: 0.3, width: 1.9, thickness: 0.55)
        cap.add(Self.capVisor(forward: true, reach: 5.5, archDrop: 1.55, tipDrop: 0.95, halfAngleDeg: 55))
        cap.add(Solid.cushion(center: simd_float3(0, 160.1, 1.2), size: simd_float3(1.8, 0.9, 1.8), roundness: 0.6))

        // Twin styled low side space-buns (behind earcups so headphones still fit cleanly!)
        var buns = Solid()
        var ties = Solid()
        for side in [Float(1), -1] {
            let center = simd_float3(8.5 * side, 138.6, -5.8)
            buns.add(Solid.cushion(center: center, size: simd_float3(4.9, 5.1, 4.9), roundness: 0.58))
            let ringPath = (0..<24).map { k -> simd_float3 in
                let a = Float(k) / 24 * 2 * .pi
                return simd_float3(7.1 * side, 138.8 + cos(a) * 1.85, -5.3 + sin(a) * 1.85)
            }
            ties.add(Solid.strip(ringPath, out: ringPath.map { _ in simd_float3(side, 0, 0) }, width: { _ in 0.85 }, thickness: 0.55, isClosed: true))
        }
        cap.add(ties)

        // Sleek wrap-around sport shield visor shades (auto-hides if Wardrobe Sunglasses are worn)
        let cols = 23
        var lensRows: [[simd_float3]] = []
        for r in 0..<6 {
            let v = Float(r) / 5.0 // 0 = top brow, 1 = bottom edge
            var row: [simd_float3] = []
            for c in 0..<cols {
                let u = (Float(c) / Float(cols - 1)) * 2 - 1
                let x = u * 7.6
                let noseNotch = exp(-pow(u / 0.20, 2)) * 1.45 * v
                let y = 146.3 - v * 4.2 + noseNotch - 0.35 * u * u
                let z = 13.75 - 0.055 * x * x - 0.15 * v
                row.append(simd_float3(x, y, z))
            }
            lensRows.append(row.reversed())
        }
        let shield = Self.shell(rows: lensRows, thickness: 0.36)

        // Top accent brow bar + temple arms on the visor
        let browCurve = (0..<cols).map { c -> simd_float3 in
            let u = (Float(c) / Float(cols - 1)) * 2 - 1, x = u * 7.8
            return simd_float3(x, 146.45 - 0.35 * u * u, 13.85 - 0.055 * x * x)
        }
        var visorFrame = Solid.strip(browCurve, out: browCurve.map { simd_normalize(simd_float3($0.x * 0.3, 0.3, 1)) }, width: { _ in 0.85 }, thickness: 0.65)
        let temple = Solid.curve([
            simd_float3(7.7, 146.0, 10.5), simd_float3(9.1, 145.4, 7.2), simd_float3(9.8, 144.3, 3.4), simd_float3(9.5, 142.8, 0.8)
        ], steps: 18)
        let arm = Solid.strip(temple, out: temple.map { _ in simd_float3(1, 0, 0) }, width: { 0.95 - 0.35 * $0 }, thickness: 0.42)
        visorFrame.add(arm)
        visorFrame.add(arm.mirrored)

        let entries = [
            fixed(cap, capMat, to: "Head"),
            fixed(buns, hairMat, to: "Head"),
            fixed(shield, lensMat, to: "Head", conflict: .sunglasses),
            fixed(visorFrame, accentMat, to: "Head", conflict: .sunglasses)
        ].compactMap { $0 }

        return WornCostume(
            figure: figure,
            entries: entries,
            tinted: [
                (capMat, .hat, 0xD84B57),
                (accentMat, .badge, 0xF6D365),
                (hairMat, .hair, 0x3A2520)
            ],
            streamers: []
        )
    }

    // MARK: - 2. Aj (Backwards Varsity Cap + Puffy Rolled Hoodie Collar + Cross-Body Sling Pack)

    private func aj(_ figure: Figure) -> WornCostume? {
        let capMat = Self.material(0xC6322C, roughness: 0.72)
        let patchMat = Self.material(0xF2EDE2, roughness: 0.6)
        let hoodieMat = Self.material(0xC6322C, roughness: 0.84)
        let cordMat = Self.material(0xF2EDE2, roughness: 0.75)
        let bagMat = Self.material(0x242832, roughness: 0.72)
        let metalMat = Self.material(0xC8CCD2, roughness: 0.32, metalness: 0.65)

        // Backwards cap band + curved rear brim + front varsity patch plate
        var cap = Self.headRing(y: 148.7, tilt: -0.25, width: 2.0, thickness: 0.55)
        cap.add(Self.capVisor(forward: false, reach: 5.4, archDrop: 1.35, tipDrop: 0.9, halfAngleDeg: 52))
        cap.add(Solid.cushion(center: simd_float3(0, 160.1, 1.2), size: simd_float3(1.8, 0.9, 1.8), roundness: 0.6))

        let patchRows: [[simd_float3]] = (0..<4).map { r in
            let v = Float(r) / 3.0, y = 150.1 + v * 3.1
            return (-4...4).map { c in
                let x = Float(c) / 4.0 * 3.2
                return simd_float3(x, y, 13.05 - 0.04 * x * x - v * 0.22)
            }
        }
        let frontPatch = Self.shell(rows: patchRows, thickness: 0.45)

        // Puffy rolled varsity hoodie collar (skin-weighted to Jackie's neck & clavicles)
        var hoodSolid = Solid()
        var hoodCorners: [Int] = []
        for (layer, radiusScale, yOff) in [(Float(0), Float(1.0), Float(0)), (1, 1.12, -1.3)] {
            let steps = 52
            let path = (0..<steps).map { step -> simd_float3 in
                let a = Float(step) / Float(steps) * 2 * .pi
                // Higher & deeper behind the neck like a real folded hoodie hood!
                let backLift = max(-cos(a), 0) * 2.8
                let backDepth = max(-cos(a), 0) * 2.4
                return simd_float3(
                    sin(a) * 6.8 * radiusScale,
                    131.0 + yOff + backLift - cos(a) * 1.1,
                    3.6 + cos(a) * 6.1 * radiusScale - backDepth
                )
            }
            let ring = Solid.strip(
                path,
                out: path.map { simd_normalize(simd_float3($0.x, 1.1 + layer * 0.3, $0.z - 3.2)) },
                width: { _ in 3.4 },
                thickness: 2.3,
                isClosed: true
            )
            for p in ring.points {
                hoodCorners.append(body.corners[nearest(to: simd_float3(p.x * 0.7, min(max(p.y, 128.5), 133.5), max(p.z, 0.5)))])
            }
            hoodSolid.add(ring)
        }

        // Twin hoodie drawstrings laid cleanly onto the upper chest
        var cords = Solid()
        var cordCorners: [Int] = []
        for side in [Float(1), -1] {
            let pts = (0...4).map { k -> simd_float3 in
                let t = Float(k) / 4.0
                return simd_float3(side * (2.2 + 0.25 * t), 129.6 - t * 8.2, 10.2 + t * 4.8)
            }
            let drawn = laid(pts, steps: 18, width: { _ in 0.72 }, thickness: 0.65, gap: 0.22)
            cordCorners += drawn.solid.points.indices.map { drawn.corners[min($0 / 12, drawn.corners.count - 1)] }
            cords.add(drawn.solid)
        }

        // Cross-body street sling pack on the back + diagonal strap (yields cleanly if Wardrobe Backpack is worn)
        let angle: Float = 0.38
        let ca = cos(angle), sa = sin(angle)
        let sling = Solid.cushion(center: .zero, size: simd_float3(9.6, 17.2, 4.6), roundness: 0.35).moved { p in
            simd_float3(p.x * ca - p.y * sa + 0.6, p.x * sa + p.y * ca + 117.2, p.z - 3.3)
        }
        let buckle = Solid.cushion(center: simd_float3(2.4, 121.5, 15.1), size: simd_float3(2.2, 3.0, 0.9), roundness: 0.35)

        let strapWay: [simd_float3] = [
            simd_float3(5.8, 126.5, -1.5), simd_float3(6.6, 129.4, 1.8), simd_float3(6.4, 128.8, 6.8),
            simd_float3(3.6, 123.5, 13.6), simd_float3(0.2, 118.2, 15.6), simd_float3(-4.2, 113.0, 14.2),
            simd_float3(-8.4, 109.2, 9.6), simd_float3(-9.2, 108.4, 3.2), simd_float3(-6.2, 110.2, -1.2),
            simd_float3(-1.5, 114.5, -1.4), simd_float3(3.2, 121.5, -1.5)
        ].map { BodySculpt.macro($0, for: figure) }
        let slingStrap = laid(strapWay, steps: 54, width: { _ in 2.3 }, thickness: 0.65, gap: 0.16)
        let strapCorners = slingStrap.solid.points.indices.map { slingStrap.corners[min($0 / 12, slingStrap.corners.count - 1)] }

        // Bold straight 3D boyish eyebrows + athletic nose-bridge bandage strip
        let browMat = Self.material(0x1E1A18, roughness: 0.85)
        let plasterMat = Self.material(0xF3E6D4, roughness: 0.78)
        let boyBrows = sculptedBrows(
            figure: figure,
            leftPoints: [
                simd_float3(1.85, 145.95, 11.75),
                simd_float3(3.85, 146.10, 11.45),
                simd_float3(5.95, 145.85, 10.10)
            ],
            thickness: 0.48,
            width: { 0.92 - 0.22 * $0 }
        )
        let nosePlasterPts = [
            simd_float3(-1.55, 142.85, 13.15),
            simd_float3(0.0, 143.05, 13.55),
            simd_float3(1.55, 142.85, 13.15)
        ].map { BodySculpt.full($0, for: figure) + simd_float3(0, 0, 0.24) }
        let nosePlaster = Solid.strip(
            Solid.curve(nosePlasterPts, steps: 10),
            out: (0...10).map { k in simd_normalize(simd_float3((Float(k) / 5.0 - 1.0) * 0.45, 0.25, 1.0)) },
            width: { _ in 0.92 },
            thickness: 0.22
        )

        let entries = [
            fixed(cap, capMat, to: "Head"),
            fixed(frontPatch, patchMat, to: "Head"),
            fixed(boyBrows, browMat, to: "Head", followsSculpt: false),
            fixed(nosePlaster, plasterMat, to: "Head", followsSculpt: false),
            soft(hoodSolid, hoodieMat) { hoodCorners[$0] },
            soft(cords, cordMat) { cordCorners[$0] },
            fixed(sling, bagMat, to: "Spine2", conflict: .backpack),
            fixed(buckle, metalMat, to: "Spine2", conflict: .backpack),
            soft(slingStrap.solid, bagMat, conflict: .backpack) { strapCorners[$0] }
        ].compactMap { $0 }

        return WornCostume(
            figure: figure,
            entries: entries,
            tinted: [
                (capMat, .hat, 0xC6322C),
                (patchMat, .badge, 0xF2EDE2),
                (hoodieMat, .top, 0xC6322C),
                (cordMat, .trim, 0xF2EDE2),
                (browMat, .hair, 0x1E1A18)
            ],
            streamers: []
        )
    }

    // MARK: - 3. Ninja (Shinobi Lower-Face Mask + Steel Hitai-ate Plate + Flowing Headband Tails + Back Katana)

    private func ninja(_ figure: Figure) -> WornCostume? {
        let maskMat = Self.material(0x282B3A, roughness: 0.82)
        let bandMat = Self.material(0x3F465E, roughness: 0.78)
        let steelMat = Self.material(0xC2C7D0, roughness: 0.28, metalness: 0.78)
        let darkWoodMat = Self.material(0x181920, roughness: 0.36, metalness: 0.1)
        let bronzeMat = Self.material(0xC7A048, roughness: 0.35, metalness: 0.7)

        // Sculpted lower-face shinobi mask: hugs nose bridge, under-eyes, cheeks, jaw, and under-chin
        let cols = 25
        let profiles: [(y: Float, zMid: Float, width: Float, zSide: Float, dip: Float)] = [
            (142.85, 14.08, 8.7, 2.2, -1.35), // Nose bridge peak + under-eye cheek curve
            (141.20, 13.95, 8.8, 2.0, -0.45), // Mid-nose
            (139.20, 13.38, 8.5, 2.2,  0.00), // Mouth level
            (137.10, 12.68, 8.1, 2.6,  0.00), // Upper chin / jaw
            (135.55, 11.75, 7.2, 3.2,  0.00), // Chin tip
            (134.85,  9.30, 5.8, 3.6,  0.00)  // Tucked cleanly under chin
        ]
        var maskRows: [[simd_float3]] = []
        for p in profiles {
            var row: [simd_float3] = []
            for c in 0..<cols {
                let u = (Float(c) / Float(cols - 1)) * 2 - 1 // -1 .. +1
                let au = abs(u)
                let x = sin(u * .pi * 0.5) * p.width
                // Dip slightly below the eyes at |u| ≈ 0.45, peaking smoothly at nose bridge u = 0
                let eyeDip = p.dip * sin(min(au * 1.35, 1) * .pi)
                let y = p.y + eyeDip
                let z = p.zSide + (p.zMid - p.zSide) * pow(cos(u * .pi * 0.5), 0.78)
                row.append(simd_float3(x, y, z))
            }
            maskRows.append(row.reversed())
        }
        let faceMask = Self.shell(rows: maskRows, thickness: 0.48)

        // Soft shinobi neck cowl connecting collar to jaw seamlessly
        let cowlSteps = 48
        let cowlPath = (0..<cowlSteps).map { step -> simd_float3 in
            let a = Float(step) / Float(cowlSteps) * 2 * .pi
            return simd_float3(sin(a) * 5.2, 133.4 - cos(a) * 0.6, 3.8 + cos(a) * 5.2)
        }
        let cowl = Solid.strip(cowlPath, out: cowlPath.map { simd_normalize(simd_float3($0.x, 0.3, $0.z - 3.8)) }, width: { _ in 4.6 }, thickness: 1.5, isClosed: true)
        let cowlCorners = cowl.points.map { p in body.corners[nearest(to: simd_float3(p.x * 0.7, min(max(p.y, 131.5), 135.0), max(p.z, 1.0)))] }

        // Cloth forehead band + back knot + brushed-steel Hitai-ate brow plate
        var headband = Self.headRing(y: 149.0, tilt: 0.3, width: 2.35, thickness: 0.58)
        headband.add(Solid.cushion(center: simd_float3(0, 148.4, -10.0), size: simd_float3(3.2, 2.5, 1.8), roundness: 0.5))

        let plateRows: [[simd_float3]] = (0..<4).map { r in
            let v = Float(r) / 3.0, y = 147.95 + v * 2.35
            return (-6...6).reversed().map { c in
                let u = Float(c) / 6.0, x = u * 4.5
                return simd_float3(x, y - 0.15 * u * u, 13.38 - 0.045 * x * x - v * 0.08)
            }
        }
        var plate = Self.shell(rows: plateRows, thickness: 0.38)
        for side in [Float(1), -1] {
            plate.add(Solid.cushion(center: simd_float3(3.75 * side, 149.1, 12.88), size: simd_float3(0.45, 0.45, 0.45), roundness: 0.6))
        }

        // Forearm shinobi bracers (centered on forearms X = ±37..±49, clear of sleeve surface, elbow & wrist)
        let bracerMat = Self.material(0x1D1F2A, roughness: 0.72)
        var leftBracer = Solid(), rightBracer = Solid()
        var leftPlate = Solid(), rightPlate = Solid()
        for isRight in [false, true] {
            let s: Float = isRight ? -1 : 1
            let armCenter = simd_float3(0, 124.45, 3.62)
            let cuff = Solid.turned([
                (37.2 * s, 4.78), (40.0 * s, 4.60), (44.5 * s, 4.30), (48.5 * s, 3.98)
            ].sorted { $0.0 < $1.0 }, at: armCenter, stretch: simd_float2(0.98, 0.96))
            let guardStrip = Solid.strip(
                [simd_float3(38.0 * s, 126.4, 7.35), simd_float3(43.0 * s, 126.1, 7.15), simd_float3(47.8 * s, 125.8, 6.85)],
                out: [simd_float3(0, 0.4, 1), simd_float3(0, 0.4, 1), simd_float3(0, 0.4, 1)],
                width: { 2.4 - 0.4 * $0 },
                thickness: 0.48
            )
            if isRight { rightBracer = cuff; rightPlate = guardStrip } else { leftBracer = cuff; leftPlate = guardStrip }
        }

        // Diagonal back Katana (scabbard, tsuba handguard, wrapped hilt + skin-weighted chest strap)
        let dir = simd_normalize(simd_float3(0.50, 0.866, 0))
        let anchor = simd_float3(0.5, 118.0, -3.1)
        let sayaPath = (-10...8).map { anchor + dir * (Float($0) * 1.9) }
        var scabbard = Solid.strip(sayaPath, out: sayaPath.map { _ in simd_float3(0, 0, -1) }, width: { _ in 2.35 }, thickness: 1.25)
        let hiltPath = (8...14).map { anchor + dir * (Float($0) * 1.9 + 0.5) }
        let hilt = Solid.strip(hiltPath, out: hiltPath.map { _ in simd_float3(0, 0, -1) }, width: { _ in 1.95 }, thickness: 1.1)
        let guardCenter = anchor + dir * 15.4
        var tsuba = Solid.cushion(center: guardCenter, size: simd_float3(4.2, 1.0, 3.6), roundness: 0.55).moved { p in
            let d = p - guardCenter
            let ca: Float = 0.866, sa: Float = -0.50
            return guardCenter + simd_float3(d.x * ca - d.y * sa, d.x * sa + d.y * ca, d.z)
        }
        // Pommel cap (kashira) & scabbard throat (koiguchi)
        let pommel = anchor + dir * 27.3
        tsuba.add(Solid.cushion(center: pommel, size: simd_float3(2.1, 1.2, 1.3), roundness: 0.4))

        let strapPts: [simd_float3] = [
            simd_float3(5.6, 126.2, -1.5), simd_float3(6.8, 129.3, 2.0), simd_float3(6.5, 128.4, 7.2),
            simd_float3(3.2, 123.0, 14.0), simd_float3(-1.2, 117.2, 15.5), simd_float3(-5.8, 112.0, 13.5),
            simd_float3(-8.8, 108.8, 8.2), simd_float3(-8.6, 109.0, 1.4), simd_float3(-4.2, 112.8, -1.4),
            simd_float3(1.8, 120.2, -1.5)
        ].map { BodySculpt.macro($0, for: figure) }
        let chestStrap = laid(strapPts, steps: 50, width: { _ in 1.9 }, thickness: 0.55, gap: 0.14)
        let strapCorners = chestStrap.solid.points.indices.map { chestStrap.corners[min($0 / 12, chestStrap.corners.count - 1)] }
        scabbard.add(Solid())

        // Fierce sharply angled 3D shinobi brows above his narrowed glare
        let browMat = Self.material(0x181A22, roughness: 0.85)
        let shinobiBrows = sculptedBrows(
            figure: figure,
            leftPoints: [
                simd_float3(1.70, 145.65, 11.82),
                simd_float3(3.80, 146.15, 11.48),
                simd_float3(6.05, 146.60, 10.05)
            ],
            thickness: 0.46,
            width: { 0.88 - 0.25 * $0 }
        )

        var entries: [(SCNNode, SCNNode, Accessory?)] = [
            fixed(faceMask, maskMat, to: "Head"),
            fixed(shinobiBrows, browMat, to: "Head", followsSculpt: false),
            soft(cowl, maskMat) { cowlCorners[$0] },
            fixed(headband, bandMat, to: "Head"),
            fixed(plate, steelMat, to: "Head"),
            fixed(leftBracer, bracerMat, to: "LeftForeArm"),
            fixed(rightBracer, bracerMat, to: "RightForeArm"),
            fixed(leftPlate, steelMat, to: "LeftForeArm"),
            fixed(rightPlate, steelMat, to: "RightForeArm"),
            fixed(scabbard, darkWoodMat, to: "Spine2", conflict: .backpack),
            fixed(hilt, bandMat, to: "Spine2", conflict: .backpack),
            fixed(tsuba, bronzeMat, to: "Spine2", conflict: .backpack),
            soft(chestStrap.solid, darkWoodMat, conflict: .backpack) { strapCorners[$0] }
        ].compactMap { $0 }

        var streamerList: [(Streamer, SCNNode, SCNMatrix4)] = []
        if let stage = sceneRoot(), let (headBone, headRest) = boneAndRest("Head") {
            let tails = [
                Streamer(root: simd_float3(1.3, 147.6, -10.2), length: 24, phase: 0.4),
                Streamer(root: simd_float3(-1.3, 147.6, -10.2), length: 20, phase: 2.1)
            ]
            for tail in tails {
                let (cloth, joints) = tail.cloth(width: { 1.8 + $0 * 0.7 }, thickness: 0.35, material: bandMat)
                for joint in joints { stage.addChildNode(joint) }
                entries.append((cloth, stage, nil))
                streamerList.append((tail, headBone, headRest))
            }
        }

        return WornCostume(
            figure: figure,
            entries: entries,
            tinted: [
                (maskMat, .hat, 0x282B3A),
                (bandMat, .belt, 0x3F465E),
                (bracerMat, .sleeves, 0x1D1F2A)
            ],
            streamers: streamerList
        )
    }

    // MARK: - 4. Kachujin (Warrior Topknot & Gold Crown Cuff + Brow Circlet + Martial Bracers + Flowing Waist Sash)

    private func kachujin(_ figure: Figure) -> WornCostume? {
        let hairMat = Self.material(0x251C18, roughness: 0.78)
        let goldMat = Self.material(0xD4A838, roughness: 0.30, metalness: 0.76)
        let sashMat = Self.material(0xD4A838, roughness: 0.72)
        let bracerMat = Self.material(0x2B2523, roughness: 0.72)

        // High warrior topknot hair bun + gold crown cuff + horizontal warrior hairpin
        let bunCenter = simd_float3(0, 162.8, -0.8)
        let bun = Solid.cushion(center: bunCenter, size: simd_float3(6.6, 6.8, 6.6), roundness: 0.58)

        let cuffPath = (0..<28).map { k -> simd_float3 in
            let a = Float(k) / 28 * 2 * .pi
            return simd_float3(sin(a) * 3.3, 159.7, -0.8 + cos(a) * 3.3)
        }
        var crown = Solid.strip(cuffPath, out: cuffPath.map { simd_normalize(simd_float3($0.x, 0, $0.z + 0.8)) }, width: { _ in 1.85 }, thickness: 0.62, isClosed: true)
        // Hairpin rod piercing the crown cuff
        crown.add(Solid.turned([(-6.8, 0.24), (-5.4, 0.42), (5.4, 0.42), (6.8, 0.66)], at: simd_float3(0, 160.1, -0.8)))

        // Martial brow circlet + raised diamond crest medallion on forehead
        let circlet = Self.headRing(y: 148.6, tilt: 0.35, width: 1.45, thickness: 0.48)
        crown.add(Solid.cushion(center: simd_float3(0, 149.0, 13.32), size: simd_float3(2.1, 2.7, 0.8), roundness: 0.45))

        // Forearm martial bracers with gold trim rings
        var leftBracer = Solid(), rightBracer = Solid()
        var leftTrim = Solid(), rightTrim = Solid()
        for isRight in [false, true] {
            let s: Float = isRight ? -1 : 1
            let armCenter = simd_float3(0, 124.45, 3.62)
            let wrap = Solid.turned([
                (37.0 * s, 4.76), (40.5 * s, 4.56), (45.0 * s, 4.24), (48.8 * s, 3.94)
            ].sorted { $0.0 < $1.0 }, at: armCenter, stretch: simd_float2(0.98, 0.96))
            var rings = Solid.turned([(37.3 * s, 4.88), (38.3 * s, 4.86)].sorted { $0.0 < $1.0 }, at: armCenter, stretch: simd_float2(0.98, 0.96))
            rings.add(Solid.turned([(47.6 * s, 4.08), (48.6 * s, 4.06)].sorted { $0.0 < $1.0 }, at: armCenter, stretch: simd_float2(0.98, 0.96)))
            if isRight { rightBracer = wrap; rightTrim = rings } else { leftBracer = wrap; leftTrim = rings }
        }

        // Martial waist obi sash band + back knot (`Hips`) + twin flowing sash streamers (`Spine`)
        let obiSteps = 48
        let obiPath = (0..<obiSteps).map { k -> simd_float3 in
            let a = Float(k) / Float(obiSteps) * 2 * .pi
            // Fits outside Jackie's waist/hips around Y = 98.5 (Xmax=10.3, Z[-1.0..13.5])
            return simd_float3(sin(a) * 10.6, 98.8, 6.2 + cos(a) * 8.1)
        }
        var obi = Solid.strip(obiPath, out: obiPath.map { simd_normalize(simd_float3($0.x, 0, $0.z - 6.2)) }, width: { _ in 3.8 }, thickness: 0.75, isClosed: true)
        obi.add(Solid.cushion(center: simd_float3(0, 98.6, -2.3), size: simd_float3(4.8, 3.6, 2.4), roundness: 0.45))
        let beltMedallion = Solid.cushion(center: simd_float3(0, 98.8, 14.55), size: simd_float3(3.2, 2.8, 0.9), roundness: 0.4)

        // Swept martial warrior eyebrows
        let warriorBrows = sculptedBrows(
            figure: figure,
            leftPoints: [
                simd_float3(1.80, 145.85, 11.78),
                simd_float3(3.90, 146.25, 11.45),
                simd_float3(6.00, 146.55, 10.05)
            ],
            thickness: 0.42,
            width: { 0.80 - 0.32 * $0 }
        )

        var entries: [(SCNNode, SCNNode, Accessory?)] = [
            fixed(bun, hairMat, to: "Head"),
            fixed(warriorBrows, hairMat, to: "Head", followsSculpt: false),
            fixed(crown, goldMat, to: "Head"),
            fixed(circlet, sashMat, to: "Head"),
            fixed(leftBracer, bracerMat, to: "LeftForeArm"),
            fixed(rightBracer, bracerMat, to: "RightForeArm"),
            fixed(leftTrim, goldMat, to: "LeftForeArm"),
            fixed(rightTrim, goldMat, to: "RightForeArm"),
            fixed(obi, sashMat, to: "Hips"),
            fixed(beltMedallion, goldMat, to: "Hips")
        ].compactMap { $0 }

        var streamerList: [(Streamer, SCNNode, SCNMatrix4)] = []
        if let stage = sceneRoot(), let (hipsBone, hipsRest) = boneAndRest("Hips") {
            let sashes = [
                Streamer(root: simd_float3(1.8, 97.6, -2.8), length: 28, phase: 0.2),
                Streamer(root: simd_float3(-1.8, 97.6, -2.8), length: 24, phase: 1.9)
            ]
            for sash in sashes {
                let (cloth, joints) = sash.cloth(width: { 2.4 + $0 * 1.1 }, thickness: 0.42, material: sashMat)
                for joint in joints { stage.addChildNode(joint) }
                entries.append((cloth, stage, nil))
                streamerList.append((sash, hipsBone, hipsRest))
            }
        }

        return WornCostume(
            figure: figure,
            entries: entries,
            tinted: [
                (hairMat, .hair, 0x251C18),
                (goldMat, .badge, 0xD4A838),
                (sashMat, .belt, 0xD4A838),
                (bracerMat, .sleeves, 0x2B2523)
            ],
            streamers: streamerList
        )
    }

    // MARK: - 5. Cop Zombie (Peaked Police Cap + Glossy Brim & Gold Shield + Shoulder Epaulettes + Chest Star & Duty Belt)

    private func copzombie(_ figure: Figure) -> WornCostume? {
        let crownMat = Self.material(0x263A5E, roughness: 0.72)
        let patentBlackMat = Self.material(0x16171B, roughness: 0.18, metalness: 0.12)
        let goldMat = Self.material(0xE0B43C, roughness: 0.26, metalness: 0.82)
        let epauletteMat = Self.material(0x1E2E4A, roughness: 0.75)

        // Peaked officer cap octagonal flared upper crown + patent black band + glossy peaked visor + gold shield
        let steps = 48
        let crownRows: [[simd_float3]] = [
            (0...steps).map { k in
                let a = Float(k) / Float(steps) * 2 * .pi
                return simd_float3(sin(a) * 10.65, 149.6, 1.65 + cos(a) * 11.25)
            },
            (0...steps).map { k in
                let a = Float(k) / Float(steps) * 2 * .pi
                let frontPeak = max(cos(a), 0) * 1.9
                return simd_float3(sin(a) * 11.55, 154.8 + frontPeak, 1.95 + cos(a) * 12.25)
            },
            (0...steps).map { k in
                let a = Float(k) / Float(steps) * 2 * .pi
                let frontPeak = max(cos(a), 0) * 1.5
                return simd_float3(sin(a) * 7.2, 159.4 + frontPeak * 0.6, 1.85 + cos(a) * 7.8)
            },
            (0...steps).map { _ in simd_float3(0, 160.6, 1.8) }
        ]
        let officerCrown = Self.shell(rows: crownRows.reversed(), thickness: 0.45)

        var patentParts = Self.headRing(y: 148.9, tilt: 0.25, width: 2.1, thickness: 0.62)
        patentParts.add(Self.capVisor(forward: true, reach: 4.8, archDrop: 1.35, tipDrop: 1.15, halfAngleDeg: 52))

        // Raised Gold Police Shield on front of officer cap
        let capShieldOutline: [simd_float3] = [
            simd_float3(0, 155.3, 14.35), simd_float3(1.65, 154.6, 14.15), simd_float3(1.45, 152.3, 13.85),
            simd_float3(0, 151.2, 13.75), simd_float3(-1.45, 152.3, 13.85), simd_float3(-1.65, 154.6, 14.15)
        ]
        var goldBadges = Solid.strip(
            capShieldOutline,
            out: capShieldOutline.map { _ in simd_float3(0, 0.1, 1) },
            width: { _ in 0.65 },
            thickness: 0.55,
            isClosed: true
        )
        goldBadges.add(Solid.cushion(center: simd_float3(0, 153.3, 13.95), size: simd_float3(2.5, 3.2, 0.65), roundness: 0.45))

        // Buttoned police shoulder epaulettes (skin-weighted across morphed clavicles)
        var epSolid = Solid(), epCorners: [Int] = []
        var epButtons = Solid(), btnCorners: [Int] = []
        for side in [Float(1), -1] {
            let pts = [
                simd_float3(5.6 * side, 129.8, 2.2),
                simd_float3(9.4 * side, 129.3, 2.8),
                simd_float3(13.2 * side, 128.4, 3.3)
            ].map { BodySculpt.macro($0, for: figure) }
            let strap = laid(pts, steps: 14, width: { 2.4 + 0.5 * $0 }, thickness: 0.55, gap: 0.15)
            epCorners += strap.solid.points.indices.map { strap.corners[min($0 / 12, strap.corners.count - 1)] }
            epSolid.add(strap.solid)

            let btnNear = nearest(to: BodySculpt.macro(simd_float3(6.2 * side, 129.8, 2.3), for: figure))
            let btnPos = body.points[btnNear] + body.normals[btnNear] * 0.55
            let btn = Solid.cushion(center: btnPos, size: simd_float3(0.85, 0.45, 0.85), roundness: 0.6)
            btnCorners += Array(repeating: body.corners[btnNear], count: btn.points.count)
            epButtons.add(btn)
        }

        // Left-chest Gold Patrol Shield Badge (laid flush onto morphed flat male chest!)
        let chestNear = nearest(to: BodySculpt.macro(simd_float3(4.3, 120.2, 15.0), for: figure))
        let chestPos = body.points[chestNear] + body.normals[chestNear] * 0.45
        let chestShield = Solid.cushion(center: chestPos, size: simd_float3(2.5, 3.1, 0.65), roundness: 0.42)
        btnCorners += Array(repeating: body.corners[chestNear], count: chestShield.points.count)
        epButtons.add(chestShield)

        // Heavy asymmetric crooked 3D zombie brows + stitched cheek scar!
        let browMat = Self.material(0x232B28, roughness: 0.85)
        let scarMat = Self.material(0x526458, roughness: 0.82)
        let zombieBrows = sculptedBrows(
            figure: figure,
            leftPoints: [ // Drooping scowling left brow (x > 0)
                simd_float3(1.65, 145.65, 11.85),
                simd_float3(3.80, 145.75, 11.50),
                simd_float3(6.00, 145.35, 10.15)
            ],
            rightPoints: [ // Cocked arched right brow (x < 0)
                simd_float3(-1.75, 145.95, 11.85),
                simd_float3(-3.95, 146.55, 11.50),
                simd_float3(-6.05, 146.05, 10.15)
            ],
            thickness: 0.50,
            width: { 0.96 - 0.24 * $0 }
        )
        let scarBase = [
            simd_float3(-4.1, 140.9, 10.8),
            simd_float3(-5.1, 139.9, 9.8),
            simd_float3(-6.0, 138.8, 8.5)
        ].map { BodySculpt.full($0, for: figure) + simd_float3(-0.18, 0, 0.22) }
        var cheekScar = Solid.strip(
            Solid.curve(scarBase, steps: 10),
            out: (0...10).map { _ in simd_normalize(simd_float3(-0.6, 0, 0.8)) },
            width: { _ in 0.26 },
            thickness: 0.20
        )
        for t in [Float(0.22), 0.52, 0.82] {
            let mid = scarBase[0] * (1 - t) + scarBase[2] * t
            let stitch = [mid + simd_float3(-0.22, 0.36, 0.24), mid + simd_float3(0.22, -0.36, -0.18)]
            cheekScar.add(Solid.strip(stitch, out: [simd_normalize(simd_float3(-0.6, 0, 0.8)), simd_normalize(simd_float3(-0.6, 0, 0.8))], width: { _ in 0.20 }, thickness: 0.18))
        }

        // Duty belt gold buckle + compact back-hip walkie-talkie radio (`Hips`)
        let beltBuckle = Solid.cushion(center: simd_float3(0, 96.4, 14.35), size: simd_float3(3.1, 2.4, 0.85), roundness: 0.3)
        var radio = Solid.cushion(center: simd_float3(-7.6, 97.2, -3.4), size: simd_float3(2.6, 4.8, 1.8), roundness: 0.25)
        radio.add(Solid.cushion(center: simd_float3(-8.1, 101.4, -3.5), size: simd_float3(0.55, 4.2, 0.55), roundness: 0.5))

        let entries = [
            fixed(officerCrown, crownMat, to: "Head"),
            fixed(patentParts, patentBlackMat, to: "Head"),
            fixed(goldBadges, goldMat, to: "Head"),
            fixed(zombieBrows, browMat, to: "Head", followsSculpt: false),
            fixed(cheekScar, scarMat, to: "Head", followsSculpt: false),
            soft(epSolid, epauletteMat) { epCorners[$0] },
            soft(epButtons, goldMat) { btnCorners[$0] },
            fixed(beltBuckle, goldMat, to: "Hips"),
            fixed(radio, patentBlackMat, to: "Hips")
        ].compactMap { $0 }

        return WornCostume(
            figure: figure,
            entries: entries,
            tinted: [
                (crownMat, .hat, 0x263A5E),
                (epauletteMat, .trim, 0x1E2E4A)
            ],
            streamers: []
        )
    }
}
