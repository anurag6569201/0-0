import SceneKit
import simd

/// Smooth 3D body and facial bone-structure morphing directly on Jackie's base mesh and gear.
///
/// Every morph is a smooth spatial diffeomorphism `p -> sculpt(p)` in Jackie's T-pose centimeter space
/// (`feet at y = 0`, `hands at |x| > 52`, `head at y = 135..160`). Soles (`y <= 12`) and gripping palms/fingers
/// (`|x| >= 51`) fade smoothly to zero displacement so foot contact, climbing grips, and bone lengths stay 100% exact.
nonisolated enum BodySculpt {
    // MARK: - Smooth Math Primitives

    @inline(__always)
    private static func bell(_ x: Float, _ center: Float, _ radius: Float) -> Float {
        let t = (x - center) / radius
        guard abs(t) < 3.2 else { return 0 }
        return exp(-t * t)
    }

    @inline(__always)
    private static func band(_ x: Float, _ low: Float, _ high: Float, _ edge: Float) -> Float {
        func step(_ a: Float, _ b: Float, _ v: Float) -> Float {
            let t = min(max((v - a) / max(b - a, 1e-4), 0), 1)
            return t * t * (3 - 2 * t)
        }
        return step(low - edge, low + edge, x) * (1 - step(high - edge, high + edge, x))
    }

    @inline(__always)
    private static func ramp(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / max(b - a, 1e-4), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Macro body + skull/jaw envelope morph shared by both the character mesh and fitted 3D gear/accessories.
    static func macro(_ p: simd_float3, for figure: Figure) -> simd_float3 {
        guard figure != .jackie else { return p }
        // Keep soles (y <= 11) and hands/fingers (|x| >= 50) completely unshifted for exact contact physics.
        let safeFoot = ramp(10.5, 19.0, p.y)
        let safeHand = 1.0 - ramp(48.5, 53.0, abs(p.x))
        let safe = safeFoot * safeHand
        guard safe > 1e-4 else { return p }

        var d = simd_float3.zero
        let ax = abs(p.x), sx: Float = p.x >= 0 ? 1 : -1
        let torsoMask = 1.0 - ramp(14.5, 19.5, ax)
        let armMask = band(ax, 17.0, 48.5, 3.5) * band(p.y, 117.0, 131.0, 3.0)
        let legMask = band(p.y, 17.0, 82.0, 5.0) * ramp(0.8, 3.2, ax) * (1.0 - ramp(15.0, 18.0, ax))

        // Shared helpers:
        // 1. Masculine bust flattening (Jackie's bust peaks around y = 116, z = 15.67, |x| < 8.5)
        let bustZone = bell(p.y, 115.8, 5.8) * ramp(4.5, 12.5, p.z) * (1.0 - ramp(6.8, 11.2, ax)) * torsoMask
        // 2. Waist squaring (fills Jackie's hourglass pinch at y = 104)
        let waistZone = bell(p.y, 104.0, 7.2) * torsoMask
        // 3. Hip narrowing or curving (Jackie's feminine hips peak around y = 86..92)
        let hipZone = bell(p.y, 88.5, 8.5) * torsoMask
        // 4. Upper ribcage / shoulder / lat breadth (y = 116..130)
        let shoulderZone = band(p.y, 116.0, 129.5, 5.0) * ramp(3.0, 14.0, ax) * (1.0 - ramp(22.0, 30.0, ax))

        // Arm & leg radial thickening around their local cross-section axes
        let armAxis = simd_float3(p.x, 124.45, 3.62)
        let armRad = p - armAxis
        let armDir = simd_length(armRad) > 0.1 ? simd_normalize(simd_float3(0, armRad.y, armRad.z)) : .zero

        let legCenterX: Float = sx * (8.8 - 1.5 * ramp(30.0, 65.0, p.y))
        let legCenterZ: Float = 0.2 + 3.6 * ramp(32.0, 72.0, p.y)
        let legRad = simd_float3(p.x - legCenterX, 0, p.z - legCenterZ)
        let legDir = simd_length(legRad) > 0.1 ? simd_normalize(legRad) : .zero

        switch figure.id {
        case "michelle":
            // Curvier, sporty street-dancer silhouette + rounder, fuller face
            d.x += sx * (0.85 * hipZone * ramp(3.0, 10.5, ax) + 0.45 * shoulderZone)
            d.z += 0.35 * bustZone + 0.40 * hipZone * (p.z < 0 ? -1 : 0.4)
            d += legDir * (0.50 * legMask)
            // Rounder fuller cheeks & slightly shorter cute chin
            let cheek = bell(p.y, 140.2, 3.4) * ramp(2.5, 7.5, ax) * ramp(-2.0, 6.0, p.z)
            d.x += sx * 0.68 * cheek
            d.z += 0.32 * cheek
            d.y += 0.38 * bell(p.y, 135.8, 2.0) * ramp(5.0, 10.5, p.z)

        case "aj":
            // Boyish street varsity build: flat chest, squared waist, narrower hips, wider shoulders, square boy jaw
            d.z -= 2.65 * bustZone
            d.x += sx * (1.62 * waistZone * ramp(2.5, 8.0, ax) + 1.45 * shoulderZone - 1.45 * hipZone * ramp(4.0, 11.5, ax))
            d.z -= 0.75 * waistZone * (1.0 - ramp(-1.0, 4.0, p.z)) // fuller straight hoodie back
            d += armDir * (0.48 * armMask)
            d += legDir * (0.42 * legMask)
            // Square boyish jaw & firmer chin + slightly broader skull
            let jaw = bell(p.y, 137.4, 2.6) * ramp(2.2, 7.2, ax) * ramp(1.0, 9.0, p.z)
            d.x += sx * 0.92 * jaw
            let chin = bell(p.y, 135.8, 1.9) * (1.0 - ramp(2.5, 5.5, ax)) * ramp(6.0, 11.0, p.z)
            d.z += 0.48 * chin
            d.y -= 0.28 * chin
            d.x += sx * 0.42 * band(p.y, 141.0, 156.0, 4.0) * ramp(3.0, 9.5, ax)

        case "ninja":
            // Lean muscular male shinobi V-taper: flat pecs, broad lats/shoulders, narrow hips, toned limbs
            d.z -= 2.60 * bustZone
            d.x += sx * (1.85 * shoulderZone + 1.22 * waistZone * ramp(2.5, 8.0, ax) - 1.55 * hipZone * ramp(4.0, 11.5, ax))
            d += armDir * (0.56 * armMask)
            d += legDir * (0.52 * legMask)
            // Wider masculine temples/head & firmer angular jaw under the mask
            d.x += sx * 0.58 * band(p.y, 138.0, 156.0, 4.0) * ramp(3.0, 9.5, ax)
            let jaw = bell(p.y, 137.5, 2.5) * ramp(2.5, 7.5, ax) * ramp(1.0, 9.5, p.z)
            d.x += sx * 0.55 * jaw

        case "kachujin":
            // Toned martial-arts warrior: structured flat-front martial tunic, broad shoulders, muscular fighter legs, high cheekbones & tapered chin
            d.z -= 1.65 * bustZone
            d.x += sx * (1.38 * shoulderZone + 1.02 * waistZone * ramp(2.5, 8.0, ax) - 0.85 * hipZone * ramp(4.0, 11.5, ax))
            d += armDir * (0.42 * armMask)
            d += legDir * (0.68 * legMask)
            // High defined cheekbones + narrower refined V-tapered warrior chin
            let cheekbone = bell(p.y, 142.4, 2.2) * ramp(3.5, 8.0, ax) * ramp(2.0, 10.0, p.z)
            d.x += sx * 0.56 * cheekbone
            d.z += 0.28 * cheekbone
            let lowerJaw = bell(p.y, 136.8, 2.2) * ramp(2.0, 7.0, ax) * ramp(2.0, 10.5, p.z)
            d.x -= sx * 0.46 * lowerJaw
            let chinTip = bell(p.y, 135.4, 1.7) * (1.0 - ramp(2.2, 4.8, ax)) * ramp(6.5, 11.2, p.z)
            d.y -= 0.36 * chinTip
            d.z += 0.26 * chinTip

        case "copzombie":
            // Stocky broad-shouldered male officer build + gaunt hollow-cheeked angular zombie skull
            d.z -= 2.70 * bustZone
            d.x += sx * (2.00 * shoulderZone + 1.85 * waistZone * ramp(2.5, 8.2, ax) - 1.25 * hipZone * ramp(4.0, 11.5, ax))
            // Slight uniform utility-belt torso fullness
            d.z += 0.95 * bell(p.y, 102.5, 6.5) * ramp(4.0, 11.0, p.z) * (1.0 - ramp(6.0, 10.0, ax))
            d += armDir * (0.58 * armMask)
            d += legDir * (0.55 * legMask)
            // Gaunt hollow sunken cheeks + prominent bony cheekbones + long angular square jaw!
            let hollowCheek = bell(p.y, 139.4, 2.3) * bell(ax, 5.8, 2.1) * ramp(2.5, 9.5, p.z)
            d.x -= sx * 1.12 * hollowCheek
            d.z -= 0.52 * hollowCheek
            let bonyCheek = bell(p.y, 143.0, 1.8) * ramp(4.0, 8.2, ax) * ramp(3.0, 10.5, p.z)
            d.x += sx * 0.72 * bonyCheek
            d.z += 0.35 * bonyCheek
            let angularJaw = bell(p.y, 136.6, 2.1) * ramp(3.0, 7.2, ax) * ramp(2.5, 10.0, p.z)
            d.x += sx * 0.82 * angularJaw
            let longChin = bell(p.y, 135.4, 2.0) * (1.0 - ramp(2.8, 6.0, ax)) * ramp(6.0, 11.0, p.z)
            d.y -= 0.68 * longChin
            d.z += 0.42 * longChin

        default:
            break
        }

        return p + d * safe
    }

    /// Full character mesh sculpt: macro body/skull morph + fine facial feature sculpting (eyes, brows, nose, mouth).
    static func full(_ p: simd_float3, for figure: Figure) -> simd_float3 {
        guard figure != .jackie else { return p }
        var q = macro(p, for: figure)
        // Fine facial region only (`y ∈ [136..150], z > 7.5, |x| < 8.5`)
        guard p.y > 136.0, p.y < 150.5, p.z > 7.2, abs(p.x) < 8.5 else { return q }

        let ax = abs(p.x), sx: Float = p.x >= 0 ? 1 : -1
        let front = ramp(7.5, 9.6, p.z)
        let eyeRegion = bell(p.y, 143.9, 1.45) * band(ax, 1.5, 6.3, 0.8) * front
        let browRegion = bell(p.y, 146.1, 1.25) * band(ax, 1.4, 6.5, 0.8) * front
        let noseRegion = bell(p.y, 142.1, 1.8) * (1.0 - ramp(1.2, 2.8, ax)) * ramp(10.5, 12.8, p.z)
        let mouthRegion = bell(p.y, 138.8, 1.1) * (1.0 - ramp(1.8, 3.6, ax)) * ramp(10.5, 12.0, p.z)

        switch figure.id {
        case "michelle":
            // Upbeat arched brows & slightly wider expressive smile
            let browArch = bell(ax, 4.3, 1.5)
            q.y += 0.36 * browRegion * browArch
            q.x += sx * 0.28 * mouthRegion

        case "aj":
            // Calmer boyish eyes (slightly narrower vertical aperture), lower straight brows, broader boy nose
            q.y -= (p.y - 143.85) * 0.22 * eyeRegion
            q.y -= 0.38 * browRegion
            q.z += 0.28 * browRegion
            q.x += sx * 0.42 * bell(p.y, 141.6, 1.4) * bell(ax, 1.15, 0.85) * ramp(10.5, 12.8, p.z)
            q.z += 0.32 * noseRegion

        case "ninja":
            // Fierce shinobi glare: furrowed inner brow, swept outer brow/eye corner, focused narrowed eye slit
            let browTilt = (ax - 3.6) * 0.22 // negative inside (-0.46 cm), positive outside (+0.53 cm)
            q.y += browTilt * (browRegion + eyeRegion * 0.55)
            q.y -= (p.y - 143.85) * 0.28 * eyeRegion
            q.z += 0.34 * browRegion

        case "kachujin":
            // Swept almond warrior eyes & confident upward-angled brows + proud nose bridge
            let sweep = (ax - 3.2) * 0.16
            q.y += sweep * (browRegion + eyeRegion * 0.5)
            q.y -= (p.y - 143.85) * 0.16 * eyeRegion
            q.z += 0.32 * bell(p.y, 143.0, 2.0) * (1.0 - ramp(0.9, 2.2, ax)) * ramp(10.5, 12.6, p.z)

        case "copzombie":
            // Heavy protruding brow ridge + asymmetric crooked undead sneer/droop!
            q.z += 0.52 * browRegion
            // Left eye/brow (p.x > 0) droops half-shut; right brow (p.x < 0) arches up crookedly!
            if p.x >= 0 {
                let upperDrop = ramp(143.7, 146.8, p.y)
                q.y -= 0.52 * (browRegion + eyeRegion * 0.75) * upperDrop
            } else {
                let arch = bell(ax, 4.0, 1.8)
                q.y += 0.42 * browRegion * arch
                q.y -= (p.y - 143.85) * 0.18 * eyeRegion
            }
            // Slight crooked zombie mouth smirk (left corner down, right corner slightly pulled)
            q.y += (p.x >= 0 ? -0.25 : 0.20) * mouthRegion * ramp(0.4, 2.2, ax)
            // Sharper bony nose bridge
            q.z += 0.28 * noseRegion

        default:
            break
        }
        return q
    }

    // MARK: - Geometry Morph Target Builder

    private struct Packed3 {
        var x: Float
        var y: Float
        var z: Float
        init(_ v: simd_float3 = .zero) { x = v.x; y = v.y; z = v.z }
    }

    /// Builds an `SCNGeometry` morph target (vertices + analytically transformed smooth normals) for `baseGeometry`.
    static func morphTarget(from baseGeometry: SCNGeometry, for figure: Figure, macroOnly: Bool = false) -> SCNGeometry? {
        guard let vSrc = baseGeometry.sources(for: .vertex).first,
              let nSrc = baseGeometry.sources(for: .normal).first,
              vSrc.bytesPerComponent == 4, nSrc.bytesPerComponent == 4 else { return nil }

        let count = vSrc.vectorCount
        var newVerts = [Packed3](repeating: Packed3(), count: count)
        var newNorms = [Packed3](repeating: Packed3(), count: count)
        let fn: (simd_float3) -> simd_float3 = macroOnly ? { macro($0, for: figure) } : { full($0, for: figure) }
        let h: Float = 0.16

        // Cache transformed position & Jacobian cofactor by quantized spatial cell so 111k corners evaluate in ~10 ms.
        var posCache: [SIMD3<Int32>: (pos: simd_float3, cof: simd_float3x3)] = [:]
        posCache.reserveCapacity(min(count, 24_000))

        vSrc.data.withUnsafeBytes { vp in
            nSrc.data.withUnsafeBytes { np in
                for i in 0..<count {
                    let vo = vSrc.dataOffset + i * vSrc.dataStride
                    let no = nSrc.dataOffset + i * nSrc.dataStride
                    let p = simd_float3(
                        vp.loadUnaligned(fromByteOffset: vo, as: Float.self),
                        vp.loadUnaligned(fromByteOffset: vo + 4, as: Float.self),
                        vp.loadUnaligned(fromByteOffset: vo + 8, as: Float.self)
                    )
                    let n = simd_float3(
                        np.loadUnaligned(fromByteOffset: no, as: Float.self),
                        np.loadUnaligned(fromByteOffset: no + 4, as: Float.self),
                        np.loadUnaligned(fromByteOffset: no + 8, as: Float.self)
                    )
                    let key = SIMD3<Int32>(Int32((p.x * 100).rounded()), Int32((p.y * 100).rounded()), Int32((p.z * 100).rounded()))
                    let entry: (pos: simd_float3, cof: simd_float3x3)
                    if let hit = posCache[key] {
                        entry = hit
                    } else {
                        let q = fn(p)
                        let fx = (fn(p + simd_float3(h, 0, 0)) - fn(p - simd_float3(h, 0, 0))) / (2 * h)
                        let fy = (fn(p + simd_float3(0, h, 0)) - fn(p - simd_float3(0, h, 0))) / (2 * h)
                        let fz = (fn(p + simd_float3(0, 0, h)) - fn(p - simd_float3(0, 0, h))) / (2 * h)
                        let cof = simd_float3x3(columns: (simd_cross(fy, fz), simd_cross(fz, fx), simd_cross(fx, fy)))
                        entry = (q, cof)
                        posCache[key] = entry
                    }
                    let tn = entry.cof * n
                    let nn = simd_length(tn) > 1e-6 ? simd_normalize(tn) : n
                    newVerts[i] = Packed3(entry.pos)
                    newNorms[i] = Packed3(nn)
                }
            }
        }

        let vOut = SCNGeometrySource(
            data: newVerts.withUnsafeBufferPointer { Data(buffer: $0) },
            semantic: .vertex, vectorCount: count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        let nOut = SCNGeometrySource(
            data: newNorms.withUnsafeBufferPointer { Data(buffer: $0) },
            semantic: .normal, vectorCount: count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12
        )
        return SCNGeometry(sources: [vOut, nOut], elements: [])
    }
}
