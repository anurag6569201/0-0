import Metal
import SceneKit
import simd

/// Turns pieces of glass into something SceneKit can draw.
///
/// All of it shares one look: the picture of the window, shaded by which way each piece leans, with a flash
/// where it catches the light. A pane that is whole and upright looks exactly like the picture.
nonisolated enum Glass {
    /// How thick loose pieces are, in points.
    private static let thickness: CGFloat = 3.2

    /// `isPane` allows the whole thing to be tilted in depth, see `tilt`.
    static func material(_ texture: Any, isPane: Bool) -> SCNMaterial {
        let material = KickArtwork.material(texture)
        material.isDoubleSided = isPane
        material.cullMode = .back
        // Loose pieces are solid things among others. The pane is always behind everything.
        material.readsFromDepthBuffer = !isPane
        material.writesToDepthBuffer = !isPane
        var modifiers: [SCNShaderModifierEntryPoint: String] = [.fragment: shading]
        if isPane { modifiers[.geometry] = perspective }
        material.shaderModifiers = modifiers
        if isPane { material.setValue(NSValue(scnVector3: SCNVector3Zero), forKey: "tilt") }
        return material
    }

    /// The soft shadow of whatever is left of a window, holes and all. It leans along with the pane.
    static func shadow(of pieces: [GlassPiece], size: CGSize) -> SCNGeometry? {
        let margin: CGFloat = 44, image = KickArtwork.shadow(of: pieces.map(\.outline), size: size, margin: margin)
        guard let texture = texture(image) else { return nil }
        let plane = SCNPlane(width: size.width + margin * 2, height: size.height + margin * 2)
        let material = KickArtwork.material(texture)
        material.shaderModifiers = [.geometry: perspective]
        material.setValue(NSValue(scnVector3: SCNVector3Zero), forKey: "tilt")
        plane.materials = [material]
        return plane
    }

    /// The shading of a piece depends on its normal alone. One that faces the viewer is not changed at all.
    private static let shading = """
    #pragma body
    float3 n = normalize(_surface.normal);
    if (n.z < 0.0) { n = -n; }
    float3 l = normalize(float3(-0.3, 0.62, 0.72));
    float lit = dot(n, l) / l.z;
    float3 h = normalize(l + float3(0.0, 0.0, 1.0));
    float flash = max(pow(max(dot(n, h), 0.0), 70.0) - pow(h.z, 70.0), 0.0);
    _output.color.rgb = _output.color.rgb * clamp(lit, 0.3, 1.0) + (clamp(lit - 1.0, 0.0, 1.0) * 0.3 + flash * 0.6) * _output.color.a;
    """

    /// The overlay has no perspective, so a tilted pane would only look squashed. This adds it for the pane.
    private static let perspective = """
    #pragma arguments
    float3 tilt;
    #pragma body
    float cx = cos(tilt.x), sx = sin(tilt.x), cy = cos(tilt.y), sy = sin(tilt.y);
    float3 p = _geometry.position.xyz;
    p = float3(p.x, p.y * cx - p.z * sx, p.y * sx + p.z * cx);
    p = float3(p.x * cy + p.z * sy, p.y, -p.x * sy + p.z * cy);
    float s = 1500.0 / (1500.0 - p.z);
    _geometry.position.xyz = float3(p.x * s, p.y * s, p.z * 0.05);
    float3 n = _geometry.normal;
    n = float3(n.x, n.y * cx - n.z * sx, n.y * sx + n.z * cx);
    _geometry.normal = float3(n.x * cy + n.z * sy, n.y, -n.x * sy + n.z * cy);
    """

    /// The same as the shader does, to know where a corner of the pane is seen.
    static func seen(_ point: CGPoint, tilt: CGVector) -> CGPoint {
        let y = point.y * cos(tilt.dx), depth = point.y * sin(tilt.dx)
        let x = point.x * cos(tilt.dy) + depth * sin(tilt.dy), z = -point.x * sin(tilt.dy) + depth * cos(tilt.dy)
        let s = 1500 / (1500 - z)
        return CGPoint(x: x * s, y: y * s)
    }

    // MARK: - Shapes

    private struct Mesh {
        var positions: [SCNVector3] = [], normals: [SCNVector3] = [], coordinates: [CGPoint] = [], indices: [UInt16] = []

        mutating func add(_ corners: [(position: SCNVector3, coordinate: CGPoint)], normal: SCNVector3) {
            let first = UInt16(positions.count)
            for corner in corners {
                positions.append(corner.position)
                normals.append(normal)
                coordinates.append(corner.coordinate)
            }
            guard corners.count > 2 else { return }
            for index in 1..<UInt16(corners.count - 1) { indices += [first, first + index, first + index + 1] }
        }

        var geometry: SCNGeometry {
            SCNGeometry(
                sources: [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: normals), SCNGeometrySource(textureCoordinates: coordinates)],
                elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)]
            )
        }
    }

    /// Everything that is still in the window, as one shape.
    static func pane(_ pieces: [GlassPiece], size: CGSize) -> SCNGeometry {
        var mesh = Mesh()
        for piece in pieces {
            let center = piece.center, c = cos(piece.turn), s = sin(piece.turn)
            func corner(_ point: CGPoint) -> (position: SCNVector3, coordinate: CGPoint) {
                let x = point.x - center.x, y = point.y - center.y
                return (
                    SCNVector3(center.x + x * c - y * s + piece.shift.dx, center.y + x * s + y * c + piece.shift.dy, 0),
                    coordinate(point, size: size)
                )
            }
            let normal = unit(piece.lean.dx, piece.lean.dy, 1)
            guard piece.isCracked else { mesh.add(piece.outline.map(corner), normal: normal); continue }

            // A hairline between the pieces, and a bevel along each crack that is bright on one side.
            let gap = inset(piece.outline, by: 0.4, size: size), bevel = inset(piece.outline, by: 1.7, size: size)
            mesh.add(gap.map(corner), normal: normal)
            for index in gap.indices {
                let next = (index + 1) % gap.count, a = gap[index], b = gap[next]
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 1, !isOnBorder(a, b, size: size) else { continue }
                let out = CGVector(dx: (b.y - a.y) / length, dy: (a.x - b.x) / length)
                mesh.add([a, b, bevel[next], bevel[index]].map(corner), normal: unit(out.dx * 1.15, out.dy * 1.15, 1))
            }
        }
        return mesh.geometry
    }

    /// One loose piece with real thickness, around its own middle.
    static func shard(_ piece: GlassPiece, size: CGSize) -> SCNGeometry {
        var mesh = Mesh()
        let center = piece.center, outline = inset(piece.outline, by: 0.4, size: size), depth = thickness / 2
        func corner(_ point: CGPoint, _ z: CGFloat) -> (position: SCNVector3, coordinate: CGPoint) {
            (SCNVector3(point.x - center.x, point.y - center.y, z), coordinate(point, size: size))
        }
        mesh.add(outline.map { corner($0, depth) }, normal: SCNVector3(0, 0, 1))
        mesh.add(outline.reversed().map { corner($0, -depth) }, normal: SCNVector3(0, 0, -1))
        for (a, b) in zip(outline, outline.dropFirst() + outline.prefix(1)) {
            let length = max(hypot(b.x - a.x, b.y - a.y), 0.01)
            mesh.add([corner(a, -depth), corner(b, -depth), corner(b, depth), corner(a, depth)], normal: SCNVector3((b.y - a.y) / length, (a.x - b.x) / length, 0.35))
        }
        return mesh.geometry
    }

    private static func coordinate(_ point: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: point.x / size.width + 0.5, y: 0.5 - point.y / size.height)
    }

    private static func isOnBorder(_ a: CGPoint, _ b: CGPoint, size: CGSize) -> Bool {
        let w = size.width / 2 - 0.6, h = size.height / 2 - 0.6
        return a.x > w && b.x > w || a.x < -w && b.x < -w || a.y > h && b.y > h || a.y < -h && b.y < -h
    }

    /// Pulls the outline in, except along the border of the window.
    private static func inset(_ outline: [CGPoint], by amount: CGFloat, size: CGSize) -> [CGPoint] {
        let count = outline.count
        return outline.indices.map { index in
            let before = outline[(index + count - 1) % count], point = outline[index], after = outline[(index + 1) % count]
            func inward(_ a: CGPoint, _ b: CGPoint) -> CGVector {
                if isOnBorder(a, b, size: size) { return .zero }
                let length = max(hypot(b.x - a.x, b.y - a.y), 0.01)
                return CGVector(dx: (a.y - b.y) / length, dy: (b.x - a.x) / length)
            }
            let first = inward(before, point), second = inward(point, after)
            return CGPoint(x: point.x + (first.dx + second.dx) * amount * 0.75, y: point.y + (first.dy + second.dy) * amount * 0.75)
        }
    }

    private static func unit(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> SCNVector3 {
        let length = sqrt(x * x + y * y + z * z)
        return SCNVector3(x / length, y / length, z / length)
    }

    // MARK: - Textures

    private static let device = MTLCreateSystemDefaultDevice()
    private static let commandQueue = device?.makeCommandQueue()

    /// Puts an image on the graphics card, so showing it later costs nothing.
    ///
    /// `MTKTextureLoader` ignores the sRGB option for images like these and shows them too bright, so the
    /// pixels are copied here. `image` must come from `KickArtwork`, which draws 8-bit RGBA.
    static func texture(_ image: CGImage) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: image.width, height: image.height, mipmapped: true
        )
        guard image.bitsPerPixel == 32, let pixels = image.dataProvider?.data, let bytes = CFDataGetBytePtr(pixels),
              let texture = device?.makeTexture(descriptor: descriptor),
              let commands = commandQueue?.makeCommandBuffer() else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
            withBytes: bytes, bytesPerRow: image.bytesPerRow
        )
        if texture.mipmapLevelCount > 1, let encoder = commands.makeBlitCommandEncoder() {
            encoder.generateMipmaps(for: texture)
            encoder.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        return texture
    }
}
