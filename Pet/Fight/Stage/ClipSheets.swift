#if DEBUG
import AppKit
import SceneKit
import simd

/// Development aid: draws recorded movements as rows of pictures, seen from the side.
///
///     Pet --clips <folder> [--only kick,esquiva] [--figure ninja] [--steps 14]
enum ClipSheets {
    static func run(into folder: URL, only names: [String], figure: Figure, steps: Int) async {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory),
              let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil),
              let body = FighterFigure(figure, outfit: figure.outfits[0]) else { print("CLIPS no character"); return }
        let paths = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" && $0.lastPathComponent != "character.dae" }
            .map { String($0.path.dropFirst(assets.path.count + 1)) }.filter { path in names.isEmpty || names.contains { path.contains($0) } }.sorted()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let studio = SheetStudio()
        studio.scene.rootNode.addChildNode(body.root)
        for path in paths {
            guard let clip = MotionLoader.clip(path) else { print("CLIPS cannot read \(path)"); continue }
            let pictures = (0..<steps).map { step -> (CGImage?, String) in
                let time = clip.duration * Float(step) / Float(max(steps - 1, 1)), pose = clip.pose(at: time)
                body.show(pose, at: .zero, facing: 1, pointsPerCentimetre: 1)
                return (studio.picture(around: simd_float3(pose.hips.z, 0, 0)), String(format: "%.2f  z%.0f x%.0f", time, pose.hips.z, pose.hips.x))
            }
            let name = path.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ".dae", with: "")
            SheetStudio.sheet(pictures, title: path, columns: 7)?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        print("CLIPS \(paths.count) sheets")
    }
}

/// Takes small pictures of a scene and puts them together.
final class SheetStudio {
    let scene = SCNScene()
    private let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    private let camera = SCNNode()
    private let size: CGSize
    private let lighting: PetLighting
    private var clock = 0.0

    init(size: CGSize = CGSize(width: 260, height: 260)) {
        self.size = size
        lighting = PetLighting(scene: scene)
        scene.background.contents = NSColor(white: 0.86, alpha: 1)
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 115
        camera.camera?.zFar = 3000
        scene.rootNode.addChildNode(camera)
        let floor = SCNNode(geometry: SCNBox(width: 4000, height: 2, length: 1, chamferRadius: 0))
        floor.geometry?.firstMaterial?.diffuse.contents = NSColor(white: 0.4, alpha: 1)
        floor.geometry?.firstMaterial?.lightingModel = .constant
        floor.position = SCNVector3(0, -1, -40)
        floor.castsShadow = false
        scene.rootNode.addChildNode(floor)
        renderer.scene = scene
        renderer.pointOfView = camera
    }

    /// `angle` goes round the body, 0 is from the side it is normally seen from.
    func picture(around spot: simd_float3, angle: Float = 0, height: Float = 92, zoom: Double = 115) -> CGImage? {
        camera.camera?.orthographicScale = zoom
        camera.simdPosition = simd_float3(spot.x + sin(angle) * 900, height + 60, spot.z + cos(angle) * 900)
        camera.simdLook(at: simd_float3(spot.x, height, spot.z), up: .up, localFront: simd_float3(0, 0, -1))
        lighting.follow(CGPoint(x: CGFloat(spot.x), y: CGFloat(height - 150)))
        clock += 1.0 / 60
        SCNTransaction.flush()
        return renderer.snapshot(atTime: clock, with: size, antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func sheet(_ pictures: [(CGImage?, String)], title: String, columns: Int, cell: CGSize = CGSize(width: 260, height: 260)) -> Sheet? {
        let rows = (pictures.count + columns - 1) / columns
        let size = CGSize(width: cell.width * CGFloat(min(columns, pictures.count)), height: cell.height * CGFloat(rows) + 24)
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.black]
        (title as NSString).draw(at: CGPoint(x: 6, y: size.height - 21), withAttributes: style)
        for (index, picture) in pictures.enumerated() {
            let x = CGFloat(index % columns) * cell.width, y = size.height - 24 - CGFloat(index / columns + 1) * cell.height
            if let image = picture.0 { context.draw(image, in: CGRect(origin: CGPoint(x: x, y: y), size: cell)) }
            (picture.1 as NSString).draw(at: CGPoint(x: x + 5, y: y + cell.height - 20), withAttributes: style)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage().map(Sheet.init)
    }

    struct Sheet {
        let image: CGImage
        func write(to url: URL) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
