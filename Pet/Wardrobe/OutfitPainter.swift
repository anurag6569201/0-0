import AppKit
import Metal

/// Paints an outfit on to the pet's texture, on the graphics card.
///
/// `garments.dat` says which garment every spot of the texture belongs to, how dark the folds and seams are there,
/// and where on the body it is, so that patterns run on across the seams. `Tools/garments/garments.py` makes it.
nonisolated final class OutfitPainter: @unchecked Sendable {
    static let shared = OutfitPainter()

    private struct Setup {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let kernel: MTLComputePipelineState
        let original: MTLTexture
        let garments: MTLTexture
        let places: MTLTexture
    }

    /// One garment as the kernel reads it.
    private struct Paint {
        var color = SIMD4<Float>.zero
        var second = SIMD4<Float>.zero
        var third = SIMD4<Float>.zero
        /// The pattern, its size, whether the garment is painted at all, and whether it is left out.
        var how = SIMD4<Float>.zero
    }

    private let lock = NSLock()
    /// The one in use and the one before it. Together they take about 60 MB each.
    private var setups: [(id: String, setup: Setup)] = []

    /// Loads everything. Takes a moment, so call it in the background.
    private func prepare(_ figure: Figure) -> Setup? {
        lock.withLock {
            if let known = setups.first(where: { $0.id == figure.id }) { return known.setup }
            guard let setup = Self.makeSetup(figure) else { return nil }
            setups = Array(([(figure.id, setup)] + setups).prefix(2))
            return setup
        }
    }

    func paint(_ outfit: Outfit, on figure: Figure) -> MTLTexture? {
        guard let setup = prepare(figure), let commands = setup.queue.makeCommandBuffer() else { return nil }
        let size = setup.original.width
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: true)
        descriptor.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        descriptor.storageMode = .private
        var paints = [Paint](repeating: Paint(), count: Garment.count)
        for (garment, cloth) in outfit.cloths {
            paints[garment.rawValue] = Paint(
                color: Self.color(cloth.color), second: Self.color(cloth.second), third: Self.color(cloth.third),
                how: SIMD4(Float(cloth.pattern.rawValue), max(cloth.size, 0.5), 1, cloth.isHidden ? 1 : 0)
            )
        }
        guard let painted = setup.device.makeTexture(descriptor: descriptor),
              // The colours are mixed as they are written down, but shown and shrunk as real light.
              let shown = painted.makeTextureView(pixelFormat: .rgba8Unorm_srgb),
              let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(setup.kernel)
        encoder.setTexture(setup.original, index: 0)
        encoder.setTexture(setup.garments, index: 1)
        encoder.setTexture(setup.places, index: 2)
        encoder.setTexture(painted, index: 3)
        var shoulder = figure.shoulder
        encoder.setBytes(&shoulder, length: MemoryLayout<Float>.size, index: 1)
        encoder.setBytes(&paints, length: MemoryLayout<Paint>.stride * paints.count, index: 0)
        encoder.dispatchThreads(MTLSize(width: size, height: size, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: shown)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return commands.status == .completed ? shown : nil
    }

    private static func color(_ hex: UInt32) -> SIMD4<Float> {
        SIMD4(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255), 255) / 255
    }

    // MARK: Loading

    private static func makeSetup(_ figure: Figure) -> Setup? {
        let size = 2048, half = size / 2
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let packed = figure.file(PetConfig.garmentMap).flatMap({ try? Data(contentsOf: $0) }),
              let map = try? (packed as NSData).decompressed(using: .zlib) as Data,
              map.count == size * size * 2 + half * half * 8,
              let image = figure.file(figure.diffuseFile).flatMap({ NSImage(contentsOf: $0) })?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let library = try? device.makeLibrary(source: source, options: nil),
              let function = library.makeFunction(name: "dress"),
              let kernel = try? device.makeComputePipelineState(function: function) else { return nil }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        func texture(_ format: MTLPixelFormat, _ size: Int, _ bytes: UnsafeRawPointer, _ width: Int) -> MTLTexture? {
            let texture = device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: format, width: size, height: size, mipmapped: false))
            texture?.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: bytes, bytesPerRow: size * width)
            return texture
        }
        return map.withUnsafeBytes { bytes -> Setup? in
            guard let pixels = canvas.data, let start = bytes.baseAddress,
                  let original = texture(.rgba8Unorm, size, pixels, 4),
                  let garments = texture(.rg8Uint, size, start, 2),
                  let places = texture(.rgba16Unorm, half, start + size * size * 2, 8) else { return nil }
            return Setup(device: device, queue: queue, kernel: kernel, original: original, garments: garments, places: places)
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Paint { float4 color, second, third, how; };

    static float grain(float3 p) { return fract(sin(dot(p, float3(127.1, 311.7, 74.7))) * 43758.5453); }

    static float cloud(float3 p) {
        float3 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float4 a = float4(grain(i), grain(i + float3(1, 0, 0)), grain(i + float3(0, 1, 0)), grain(i + float3(1, 1, 0)));
        float4 b = float4(grain(i + float3(0, 0, 1)), grain(i + float3(1, 0, 1)), grain(i + float3(0, 1, 1)), grain(i + float3(1, 1, 1)));
        float4 c = mix(a, b, f.z);
        return mix(mix(c.x, c.y, f.x), mix(c.z, c.w, f.x), f.y);
    }

    /// 1 within `width` of the middle of every `size`, with an edge of about a tenth of a centimetre.
    static float band(float x, float size, float width) {
        float d = abs(fract(x / size) - 0.5) * size;
        return 1 - smoothstep(width * 0.5 - 0.06, width * 0.5 + 0.06, d);
    }

    kernel void dress(
        texture2d<float> original [[texture(0)]], texture2d<uint> garments [[texture(1)]],
        texture2d<float> places [[texture(2)]], texture2d<float, access::write> result [[texture(3)]],
        constant Paint *paints [[buffer(0)]], constant float &shoulder [[buffer(1)]], uint2 at [[thread_position_in_grid]]
    ) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float4 before = original.read(at);
        before.rgb /= max(before.a, 0.004);
        uint2 spot = garments.read(at).rg;
        constant Paint &paint = paints[min(spot.r, 25u)];
        if (paint.how.z < 0.5) { result.write(before, at); return; }
        if (paint.how.w > 0.5) { result.write(float4(0), at); return; }

        float4 place = places.sample(smooth, (float2(at) + 0.5) / float2(original.get_width(), original.get_height())) * 300 - 100;
        float3 p = place.xyz, color = paint.color.rgb;
        float size = paint.how.y;
        bool isArm = abs(p.x) > shoulder && p.y > 105;
        float along = isArm ? abs(p.x) : p.y, across = isArm ? p.z : p.x;
        switch (int(paint.how.x)) {
        case 1:
            color = mix(color, paint.second.rgb, band(along, size, size * 0.42));
            break;
        case 2:
            color = mix(color, paint.second.rgb, 1 - smoothstep(size * 0.5 - 0.08, size * 0.5 + 0.08, place.w));
            break;
        case 3: {
            // Woven: where two dark bands cross, it is darkest.
            float dark = band(along, size, size * 0.4) * 0.5 + band(across, size, size * 0.4) * 0.5;
            color = mix(color, paint.second.rgb, dark * 0.92);
            float thin = max(band(along + size * 0.5, size, 0.35), band(across + size * 0.5, size, 0.35));
            color = mix(color, paint.third.rgb, thin * 0.7);
            break;
        }
        case 4: {
            float3 q = p / size * float3(1, 1.5, 1);
            float a = cloud(q) * 0.7 + cloud(q * 2.7 + 11) * 0.3, b = cloud(q * 1.15 + 37) * 0.7 + cloud(q * 3.1 + 5) * 0.3;
            color = mix(color, paint.third.rgb, smoothstep(0.55, 0.57, b));
            color = mix(color, paint.second.rgb, smoothstep(0.53, 0.55, a));
            break;
        }
        case 5: {
            // Worn on the thighs and the knees, with a fine uneven weave.
            float worn = isArm ? 0.25 : exp(-pow((p.y - 72) / 14, 2)) * smoothstep(1.0, 7.0, p.z) + 0.6 * exp(-pow((p.y - 50) / 6, 2)) * smoothstep(1.0, 6.0, p.z);
            float weave = grain(float3(float2(at / 2), 1)) * 0.6 + cloud(float3(p.x * 9, p.y * 1.4, p.z * 9)) * 0.4;
            color = mix(color, paint.second.rgb, clamp(worn * 0.6 + (weave - 0.5) * 0.3, 0.0, 1.0));
            break;
        }
        default: break;
        }
        float shade = float(spot.g) / 150;
        result.write(float4(clamp(color * shade, 0.0, 1.0), before.a), at);
    }
    """
}
