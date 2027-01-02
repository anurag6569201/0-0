#if DEBUG
import AppKit
import AVFoundation
import SceneKit

/// Development aid: films a whole fight between two computer players, exactly as it looks on the desktop, without showing anything.
/// Next to the film go its sound and a list of everything that happened, by frame, so that the moments that matter can be found again.
///
///     Pet --fight-film <file.mp4> --a jackie --b ninja [--seconds 16] [--seed 5] [--skill hard] [--plain]
///
/// The same seed makes the same fight, so a change can be judged against the film from before it.
enum FightFilm {
    /// What to press in which frame, for somebody on the left.
    static let moves: [(name: String, keys: [(Buttons, Int)])] = [
        ("run and stop", [(.right, 3), ([], 2), (.right, 50), ([], 70)]), ("back off", [(.left, 3), ([], 2), (.left, 4), ([], 20), (.left, 3), ([], 2), (.left, 4), ([], 24), (.left, 3), ([], 2), (.left, 4), ([], 40)]),
        ("run and kick", [(.right, 3), ([], 2), (.right, 30), ([.right, .kick], 3), ([], 130)]), ("jump back", [([.up, .left], 12), ([], 60)]), ("jump back again", [([.up, .left], 12), ([], 70)]),
        ("jump up", [(.up, 14), ([], 76)]), ("jump ahead", [([.up, .right], 12), ([], 70)]), ("jump back once more", [([.up, .left], 12), ([], 60)]),
        ("step away", [(.up, 4), ([], 60)]), ("step near", [(.down, 4), ([], 60)]), ("walk round", [(.up, 4), ([], 8), (.up, 60), ([], 70)]), ("walk round near", [(.down, 4), ([], 8), (.down, 60), ([], 70)]),
        ("slip in", [([.down, .right], 4), ([], 50)]), ("slip back", [([.down, .left], 4), ([], 60)]), ("jump kick", [([.up, .right], 14), (.kick, 3), ([], 130)]),
    ]
    static func moves(at frame: Int) -> Buttons {
        var left = frame
        for key in moves.flatMap(\.keys) { if left < key.1 { return left < 0 ? [] : key.0 }; left -= key.1 }
        return []
    }

    static func run(into url: URL, _ a: Figure, _ b: Figure, seconds: Double, seed: UInt64, skill: Brain.Skill, hasApps: Bool) async {
        KickSounds.isSilent = true
        let size = CGSize(width: 1470, height: 956), pixels = CGSize(width: 2940, height: 1912)
        guard let library = await MotionLibrary.load(), let first = FighterKit(a, library: library), let second = FighterKit(b, library: library),
              let session = FightSession(FightSession.Setup(
                kits: [first, second], outfits: [a.outfits[0], b.outfits[a == b ? 1 : 0]], loadouts: hasApps ? [FightCheck.loadout(Int(seed)), FightCheck.loadout(Int(seed) + 4)] : [Fighter.Loadout(), Fighter.Loadout()],
                players: [.computer(Brain(skill, seed: seed)), .computer(Brain(skill, seed: seed + 50))], rules: Match.Rules(wins: 1), size: size, scale: FightGame.scale(for: size)
              ), input: FightInput()) else { print("FILM cannot load"); return }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        session.enter()
        renderer.scene = session.stage.scene
        renderer.pointOfView = session.stage.camera
        renderer.delegate = session
        session.stage.scene.background.contents = NSColor.clear
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        // Only the lower part, where they fight, at the full sharpness of the display.
        let crop = CGRect(x: 0, y: 0, width: pixels.width, height: 1120)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(crop.width), AVVideoHeightKey: Int(crop.height), AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 60_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(crop.width), kCVPixelBufferHeightKey as String: Int(crop.height),
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        session.heard = []
        let start = CACurrentMediaTime()
        var time = start, log: [String] = [], seen = -1
        for frame in 0..<Int(seconds * 60) {
            time += 1.0 / 60
            // One of them goes through every way of getting about, and the other one stands there.
            if CommandLine.arguments.contains("--moves") {
                if frame == 0 { for i in 0..<2 { session.setPlayer(i, .dummy([])) } }
                session.setPlayer(0, .dummy(Self.moves(at: frame - 100)))
            }
            if frame == 100, let at = CommandLine.arguments.firstIndex(of: "--break") { for i in 0..<2 { session.setPlayer(i, .dummy([])) }; session.change { $0.rehearse(by: CommandLine.arguments[at + 1] == "1" ? 1 : 0) } }
            let picture = renderer.snapshot(atTime: time, with: pixels, antialiasingMode: .multisampling4X), match = session.state
            if match.ticks != seen {
                seen = match.ticks
                for event in match.events { log.append("\(frame)\t\(event.who)\t\(event.kind)") }
                log.append("\(frame)\t-\t\(match.fighters.map { "\($0.summary) health \(Int($0.health))" }.joined(separator: " | ")) pace \(String(format: "%.2f", match.pace)) at \(match.fighters.map { "\(Int(pixels.width / 2 + session.stage.point($0.onScreen($0.root)).x * 2))" }.joined(separator: " "))")
            }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool, let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { break }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { break }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: Int(crop.width), height: Int(crop.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                context.setFillColor(CGColor(srgbRed: 0.47, green: 0.55, blue: 0.62, alpha: 1))
                context.fill(CGRect(origin: .zero, size: crop.size))
                context.draw(image, in: CGRect(origin: .zero, size: pixels))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(1)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60))
            if frame % 20 == 0 { await Task.yield() }
        }
        input.markAsFinished()
        await writer.finishWriting()
        // The sound goes into a file of its own, and Tools/judge/film.sh puts the two together.
        let heard = (session.heard ?? []).map { ClipSound.Heard(cue: $0.cue, time: max($0.time - start, 0)) }
        try? ClipSound.mix(heard, seconds: seconds).write(to: url.deletingPathExtension().appendingPathExtension("wav"))
        try? log.joined(separator: "\n").write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        print("FILM \(url.lastPathComponent) done, \(writer.status == .completed ? "ok" : "\(String(describing: writer.error))")")
    }
}
#endif
