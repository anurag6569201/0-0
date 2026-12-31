import AppKit
import Metal

/// Paints an outfit onto a character's texture on the GPU. On Jackie's texture it also paints skin tone, eye colour and complexion.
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

    private struct Paint {
        var color = SIMD4<Float>.zero
        var second = SIMD4<Float>.zero
        var third = SIMD4<Float>.zero
        var how = SIMD4<Float>.zero
    }

    private struct SkinParams {
        var shoulder: Float
        var hasCustomSkin: Float
        var hasCustomEyes: Float
        var faceMode: Int32
        var skinRatio = SIMD4<Float>(1, 1, 1, 1)
        var eyeColor = SIMD4<Float>(1, 1, 1, 1)
    }

    private let lock = NSLock()
    /// The one in use and the one before it. Together they take about 60 MB each.
    private var setups: [(folder: String, setup: Setup)] = []

    private func prepare(_ figure: Figure) -> Setup? {
        lock.withLock {
            if let known = setups.first(where: { $0.folder == figure.folder }) { return known.setup }
            guard let made = Self.makeSetup(figure) else { return nil }
            setups = Array(([(figure.folder, made)] + setups).prefix(2))
            return made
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
        let baseSkin = SIMD4<Float>(219.0 / 255.0, 189.0 / 255.0, 175.0 / 255.0, 1.0)
        let ratio: SIMD4<Float>
        let hasSkin: Float
        if !figure.hasOwnBody, let hex = figure.skinTone {
            let target = Self.color(hex)
            ratio = SIMD4(target.x / baseSkin.x, target.y / baseSkin.y, target.z / baseSkin.z, 1.0)
            hasSkin = 1.0
        } else {
            ratio = SIMD4(1, 1, 1, 1)
            hasSkin = 0.0
        }
        let eyeColor = figure.hasOwnBody ? nil : figure.eyeColor
        let eyeTarget = eyeColor.map(Self.color) ?? SIMD4<Float>(1, 1, 1, 1)
        var params = SkinParams(
            shoulder: figure.shoulder,
            hasCustomSkin: hasSkin,
            hasCustomEyes: eyeColor != nil ? 1.0 : 0.0,
            faceMode: figure.hasOwnBody ? -1 : Int32(figure.faceMode.rawValue),
            skinRatio: ratio,
            eyeColor: eyeTarget
        )

        guard let painted = setup.device.makeTexture(descriptor: descriptor),
              let shown = painted.makeTextureView(pixelFormat: .rgba8Unorm_srgb),
              let encoder = commands.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(setup.kernel)
        encoder.setTexture(setup.original, index: 0)
        encoder.setTexture(setup.garments, index: 1)
        encoder.setTexture(setup.places, index: 2)
        encoder.setTexture(painted, index: 3)
        encoder.setBytes(&paints, length: MemoryLayout<Paint>.stride * paints.count, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<SkinParams>.stride, index: 1)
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

    private static func makeSetup(_ base: Figure) -> Setup? {
        let size = 2048, half = size / 2
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let packed = base.file(PetConfig.garmentMap).flatMap({ try? Data(contentsOf: $0) }),
              let map = try? (packed as NSData).decompressed(using: .zlib) as Data,
              map.count == size * size * 2 + half * half * 8,
              let image = base.file(base.diffuseFile).flatMap({ NSImage(contentsOf: $0) })?.cgImage(forProposedRect: nil, context: nil, hints: nil),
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
    struct SkinParams {
        float shoulder, hasCustomSkin, hasCustomEyes;
        int faceMode;
        float4 skinRatio;
        float4 eyeColor;
    };

    static float grain(float3 p) { return fract(sin(dot(p, float3(127.1, 311.7, 74.7))) * 43758.5453); }

    static float cloud(float3 p) {
        float3 i = floor(p), f = fract(p);
        f = f * f * (3 - 2 * f);
        float4 a = float4(grain(i), grain(i + float3(1, 0, 0)), grain(i + float3(0, 1, 0)), grain(i + float3(1, 1, 0)));
        float4 b = float4(grain(i + float3(0, 0, 1)), grain(i + float3(1, 0, 1)), grain(i + float3(0, 1, 1)), grain(i + float3(1, 1, 1)));
        float4 c = mix(a, b, f.z);
        return mix(mix(c.x, c.y, f.x), mix(c.z, c.w, f.x), f.y);
    }

    static float band(float x, float size, float width) {
        float d = abs(fract(x / size) - 0.5) * size;
        return 1 - smoothstep(width * 0.5 - 0.06, width * 0.5 + 0.06, d);
    }

    /// Applies iris colour, removes Jackie's anime blush / purple eyeshadow, tints skin, and paints character markings.
    static float3 shadeSkinAndFace(float3 rgb, constant SkinParams &params, float3 p) {
        float ax = abs(p.x);
        bool inEyeBox = p.y > 142.2 && p.y < 145.6 && ax > 1.5 && ax < 6.25 && p.z > 8.6;

        // 1. Custom iris recolouring (Jackie's irises are golden-yellow: high R & G, low B).
        if (params.hasCustomEyes > 0.5 && inEyeBox) {
            float irisMask = smoothstep(0.18, 0.34, rgb.r - rgb.b) * smoothstep(1.25, 1.55, rgb.g / max(rgb.b, 0.02)) * smoothstep(0.35, 0.52, rgb.r);
            if (irisMask > 0.01) {
                float lum = max(rgb.r, 0.02);
                float3 tintedIris = clamp(params.eyeColor.rgb * (0.30 + 0.88 * lum), 0.0, 1.0);
                rgb = mix(rgb, tintedIris, irisMask);
                return rgb;
            }
        }

        // 2. Neutralize lavender sideburn/hairline bleed outside eyes and neutralize purple upper-eyelid makeup.
        if (params.faceMode != 0 && p.y > 134.0) {
            bool outsideEyes = ax > 6.10 || p.y > 146.5 || p.z < 8.5;
            if (outsideEyes && rgb.b > rgb.g * 1.03) {
                float luma = dot(rgb, float3(0.299, 0.587, 0.114));
                rgb = mix(rgb, float3(luma * 1.06, luma * 0.92, luma * 0.85), 0.90);
            }
            // Purple eyeshadow right above eyelashes (`b > g + 0.02` on dark/mid lid shadow)
            if (p.y > 142.4 && p.y < 146.8 && p.z > 8.5 && rgb.b > rgb.g + 0.015) {
                float luma = dot(rgb, float3(0.299, 0.587, 0.114));
                rgb = float3(luma * 1.04, luma * 0.98, luma * 0.94);
            }
        }

        // 3. Remove Jackie's pink anime under-eye dashes (`faceMode >= 1`) and rosy cheek blush (`faceMode >= 2`).
        if (params.faceMode >= 1 && p.y > 137.0 && p.y < 144.8 && p.z > 7.0 && ax < 7.2) {
            float excessPink = max((rgb.r - rgb.g) - 0.118, 0.0);
            if (params.faceMode == 1) {
                // Sporty (Michelle): only erase the sharp pink anime under-eye bars (`y ∈ [141.4..143.3]`)
                float dashZone = smoothstep(141.2, 141.8, p.y) * (1.0 - smoothstep(143.0, 143.6, p.y));
                float pull = smoothstep(0.03, 0.10, excessPink) * dashZone;
                rgb.r -= excessPink * 0.88 * pull;
                rgb.b = mix(rgb.b, rgb.g - 0.052, 0.75 * pull);
            } else {
                // Male / Warrior / Undead: completely erase all rosy cheek blush & anime dashes
                float pull = smoothstep(0.005, 0.055, excessPink);
                rgb.r -= excessPink * 0.95 * pull;
                rgb.b = mix(rgb.b, min(rgb.b, rgb.g - 0.048), 0.85 * pull);
            }
        }

        // 4. Apply character skin tone ratio smoothly while preserving white eye sclera and dark lashes/pupils.
        if (params.hasCustomSkin > 0.5) {
            float warm = smoothstep(0.028, 0.088, rgb.r - rgb.b) * smoothstep(-0.015, 0.035, rgb.r - rgb.g);
            float notCyan = smoothstep(0.82, 0.93, rgb.g / max(rgb.b, 0.01));
            float lit = smoothstep(0.28, 0.46, rgb.r);
            float mx = max(rgb.r, max(rgb.g, rgb.b));
            float mn = min(rgb.r, min(rgb.g, rgb.b));
            float sat = (mx - mn) / max(mx, 0.004);
            float notWhite = smoothstep(0.045, 0.095, sat);
            float mask = clamp(warm * notCyan * lit * notWhite, 0.0, 1.0);
            rgb = mix(rgb, clamp(rgb * params.skinRatio.rgb, 0.0, 1.0), mask);
        }

        // 5. Character-specific facial markings!
        if (params.faceMode == 3 && p.z > 8.6 && ax > 4.0 && ax < 6.9) {
            // Kachujin: twin crimson martial war-paint stripes across her sculpted cheekbones
            float yLine = 141.15 + 0.24 * (ax - 4.0);
            float d = abs(p.y - yLine);
            float endFade = smoothstep(4.0, 4.35, ax) * (1.0 - smoothstep(6.55, 6.9, ax));
            float stripe = (1.0 - smoothstep(0.24, 0.40, d)) * endFade;
            rgb = mix(rgb, float3(0.64, 0.11, 0.13), stripe * 0.88);
        } else if (params.faceMode == 4 && p.z > 7.2 && p.y > 136.5 && p.y < 146.5) {
            // Cop Zombie: dark sunken bruised eye-sockets & gaunt hollow cheek shading (excludes white sclera)
            float mx = max(rgb.r, max(rgb.g, rgb.b));
            float mn = min(rgb.r, min(rgb.g, rgb.b));
            float isSkin = smoothstep(0.05, 0.11, (mx - mn) / max(mx, 0.004)) * smoothstep(0.28, 0.45, mx);
            float ex = (ax - 3.9) / 2.1, ey = (p.y - 142.8) / 1.65;
            float eyeBag = exp(-(ex * ex + ey * ey)) * smoothstep(8.2, 10.2, p.z);
            float cx = (ax - 5.6) / 1.65, cy = (p.y - 139.2) / 1.85;
            float gauntHollow = exp(-(cx * cx + cy * cy)) * smoothstep(5.0, 8.8, p.z);
            rgb *= mix(float3(1.0), float3(0.62, 0.58, 0.68), clamp(eyeBag * 0.72, 0.0, 0.75) * isSkin);
            rgb *= mix(float3(1.0), float3(0.72, 0.76, 0.73), clamp(gauntHollow * 0.65, 0.0, 0.65) * isSkin);
        }

        return rgb;
    }

    kernel void dress(
        texture2d<float> original [[texture(0)]], texture2d<uint> garments [[texture(1)]],
        texture2d<float> places [[texture(2)]], texture2d<float, access::write> result [[texture(3)]],
        constant Paint *paints [[buffer(0)]], constant SkinParams &params [[buffer(1)]], uint2 at [[thread_position_in_grid]]
    ) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float4 before = original.read(at);
        before.rgb /= max(before.a, 0.004);
        uint2 spot = garments.read(at).rg;
        float4 place = places.sample(smooth, (float2(at) + 0.5) / float2(original.get_width(), original.get_height())) * 300 - 100;
        float3 p = place.xyz;

        // Choker charm component (`Comp 19`) follows choker garment (`25`).
        if (params.faceMode >= 0 && spot.r == 0u && p.y > 132.0 && p.y < 133.6 && abs(p.x) < 0.7 && p.z > 6.3 && p.z < 7.3) {
            constant Paint &chokerPaint = paints[25];
            if (chokerPaint.how.w > 0.5) { result.write(float4(0), at); return; }
            if (chokerPaint.how.z > 0.5) { result.write(float4(chokerPaint.color.rgb, before.a), at); return; }
        }
        // Hide Jackie's dangling lower pigtail stubs on non-Jackie characters.
        if (spot.r == 22u && params.faceMode > 0 && p.y < 137.25 && p.z < -3.85) {
            result.write(float4(0), at);
            return;
        }
        if (spot.r == 0u && params.faceMode < 0) { result.write(before, at); return; }
        if (spot.r == 0u) {
            float3 shaded = shadeSkinAndFace(before.rgb, params, p);
            result.write(float4(shaded, before.a), at);
            return;
        }
        constant Paint &paint = paints[min(spot.r, 25u)];
        if (paint.how.z < 0.5) { result.write(before, at); return; }
        if (paint.how.w > 0.5) { result.write(float4(0), at); return; }

        float3 color = paint.color.rgb;
        float size = paint.how.y;
        bool isArm = abs(p.x) > params.shoulder && p.y > 105;
        float along = isArm ? abs(p.x) : p.y, across = isArm ? p.z : p.x;
        switch (int(paint.how.x)) {
        case 1:
            color = mix(color, paint.second.rgb, band(along, size, size * 0.42));
            break;
        case 2:
            color = mix(color, paint.second.rgb, 1 - smoothstep(size * 0.5 - 0.08, size * 0.5 + 0.08, place.w));
            break;
        case 3: {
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
