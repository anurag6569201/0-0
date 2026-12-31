import CoreGraphics
import SceneKit

/// Draws the pictures used by the kick.
nonisolated enum KickArtwork {
    /// A material for one of the small pictures below. It goes straight onto the graphics card and stays there.
    /// SceneKit would throw an image away when nothing uses it for a while, and then draw one frame without it.
    static func sprite(_ image: CGImage) -> SCNMaterial {
        material(Glass.texture(image) ?? image)
    }

    /// `contents` is a finished texture, or a colour.
    static func material(_ contents: Any) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = contents
        material.diffuse.mipFilter = .linear
        material.isDoubleSided = true
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        return material
    }

    /// The same picture in standard colours, whatever the display it was taken from uses.
    static func standardColors(_ picture: CGImage) -> CGImage {
        draw(CGSize(width: picture.width, height: picture.height), scale: 1) { context in
            context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        }
    }

    /// A plain window with the app's icon, for when its real contents may not be seen.
    static func standIn(size: CGSize, icon: CGImage?, isDark: Bool, scale: CGFloat) -> CGImage {
        draw(size, scale: scale) { context in
            let box = CGRect(origin: .zero, size: size), bar = CGRect(x: 0, y: size.height - 38, width: size.width, height: 38)
            context.addPath(CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil))
            context.clip()
            context.setFillColor(CGColor(gray: isDark ? 0.13 : 0.97, alpha: 1))
            context.fill(box)
            context.setFillColor(CGColor(gray: isDark ? 0.2 : 0.92, alpha: 1))
            context.fill(bar)
            for (index, color) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.78, 0.25)].enumerated() {
                context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
                context.fillEllipse(in: CGRect(x: 14 + CGFloat(index) * 20, y: bar.midY - 6, width: 12, height: 12))
            }
            if let icon {
                let side = min(128, size.width * 0.4, size.height * 0.4)
                context.draw(icon, in: CGRect(x: box.midX - side / 2, y: (size.height - 38 - side) / 2, width: side, height: side))
            }
        }
    }

    /// A short piece of twisted rope that repeats along its length, darker towards the edges so it looks round.
    static func ropePattern() -> CGImage {
        draw(CGSize(width: 8, height: 14), scale: 6) { context in
            context.setFillColor(CGColor(srgbRed: 0.77, green: 0.63, blue: 0.44, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 14))
            context.setStrokeColor(CGColor(srgbRed: 0.5, green: 0.37, blue: 0.23, alpha: 1))
            context.setLineWidth(1.3)
            for y in stride(from: CGFloat(-7), through: 14, by: 7) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addCurve(to: CGPoint(x: 8, y: y + 7), control1: CGPoint(x: 3, y: y + 0.5), control2: CGPoint(x: 5, y: y + 6.5))
            }
            context.strokePath()
            let round = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
                CGColor(gray: 0, alpha: 0.5), CGColor(gray: 0, alpha: 0.05), CGColor(gray: 1, alpha: 0.16), CGColor(gray: 0, alpha: 0.08), CGColor(gray: 0, alpha: 0.6),
            ] as CFArray, locations: [0, 0.25, 0.42, 0.65, 1])!
            context.drawLinearGradient(round, start: .zero, end: CGPoint(x: 8, y: 0), options: [])
        }
    }

    /// The blurred shadow of a few shapes, whose points are measured from the middle. It is soft anyway, so a small
    /// picture is enough.
    static func shadow(of outlines: [[CGPoint]], size: CGSize, margin: CGFloat) -> CGImage {
        let full = CGSize(width: size.width + margin * 2, height: size.height + margin * 2), scale: CGFloat = 0.25
        return draw(full, scale: scale) { context in
            // Drawn out of sight, so that only the shadow of the shapes is in the picture.
            let away = full.width * 2
            context.setShadow(
                offset: CGSize(width: away * scale, height: 0), blur: 15 * scale * 2,
                color: CGColor(srgbRed: 0.03, green: 0.03, blue: 0.08, alpha: PetLighting.shadowStrength)
            )
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            for outline in outlines {
                context.addLines(between: outline.map { CGPoint(x: $0.x + full.width / 2 - away, y: $0.y + full.height / 2) })
                context.closePath()
            }
            context.fillPath()
            context.endTransparencyLayer()
        }
    }

    /// The shadow of something small.
    static func softSpot() -> CGImage {
        draw(CGSize(width: 32, height: 32), scale: 1) { context in
            let dark = CGColor(srgbRed: 0.03, green: 0.03, blue: 0.08, alpha: 0.24)
            let spot = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                colors: [dark, dark.copy(alpha: 0.13)!, dark.copy(alpha: 0)!] as CFArray, locations: [0, 0.5, 1]
            )!
            let middle = CGPoint(x: 16, y: 16)
            context.drawRadialGradient(spot, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 16, options: [])
        }
    }

    /// Dark in the middle and nothing at the sides.
    static func softLine() -> CGImage {
        draw(CGSize(width: 32, height: 4), scale: 1) { context in
            for x in 0..<32 {
                let side = (CGFloat(x) + 0.5) / 16 - 1
                context.setFillColor(CGColor(srgbRed: 0.03, green: 0.03, blue: 0.08, alpha: 0.3 * exp(-side * side * 5) * (1 - side * side)))
                context.fill(CGRect(x: x, y: 0, width: 1, height: 4))
            }
        }
    }

    static func puff() -> CGImage {
        draw(CGSize(width: 64, height: 64), scale: 2) { context in
            let gray = CGColor(srgbRed: 0.82, green: 0.8, blue: 0.77, alpha: 1)
            let cloud = CGGradient(
                colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                colors: [gray.copy(alpha: 0.9)!, gray.copy(alpha: 0.45)!, gray.copy(alpha: 0)!] as CFArray, locations: [0, 0.45, 1]
            )!
            let middle = CGPoint(x: 32, y: 32)
            context.drawRadialGradient(cloud, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 32, options: [])
        }
    }

    private static func draw(_ size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) -> CGImage {
        let context = CGContext(
            data: nil, width: max(1, Int(size.width * scale)), height: max(1, Int(size.height * scale)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.scaleBy(x: scale, y: scale)
        body(context)
        return context.makeImage()!
    }
}
