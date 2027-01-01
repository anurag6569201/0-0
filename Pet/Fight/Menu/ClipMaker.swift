import AppKit
import AVFoundation
import SceneKit
import UniformTypeIdentifiers

/// Saves the replay as a film. Only the two fighters and their things are in it, in front of a plain background: nothing of the
/// desktop, so it can be shown to anyone.
enum ClipMaker {
    enum Shape: String, CaseIterable, Hashable {
        case wide, square, tall
        var name: String { ["wide": "16:9", "square": "1:1", "tall": "9:16"][rawValue]! }
        var size: CGSize {
            switch self {
            case .wide: CGSize(width: 1920, height: 1080)
            case .square: CGSize(width: 1080, height: 1080)
            case .tall: CGSize(width: 1080, height: 1920)
            }
        }
    }

    enum State: Equatable {
        case idle
        /// How much of it is done.
        case making(Double)
        case saved(URL)
        case failed(String)

        var isBusy: Bool { if case .making = self { true } else { false } }
        var label: String {
            switch self {
            case .idle, .failed: "Save Clip…"
            case .making(let share): "Saving \(Int(share * 100))%"
            case .saved: "Save Another…"
            }
        }
    }

    static func save(_ memory: FightMemory, title: String, shape: Shape, hasSound: Bool, progress: @escaping (Double) -> Void) async -> State {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "\(title).mp4"
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 4)
        guard panel.runModal() == .OK, let url = panel.url else { return .idle }
        do {
            try await make(memory, title: title, size: shape.size, hasSound: hasSound, into: url, progress: progress)
            return .saved(url)
        } catch {
            return .failed("The clip could not be saved. \(error.localizedDescription)")
        }
    }

    private struct Trouble: LocalizedError { let errorDescription: String? }
    private static let rate = 60

    static func make(_ memory: FightMemory, title: String, size: CGSize, hasSound: Bool = true, into url: URL, progress: @escaping (Double) -> Void) async throws {
        let bodies = await Task.detached(priority: .userInitiated) { zip(memory.figures, memory.outfits).compactMap { FighterFigure($0, outfit: $1) } }.value
        guard bodies.count == 2, memory.frames.count > 60 else { throw Trouble(errorDescription: "There is nothing to show.") }
        let stage = ReplayStage(memory, figures: bodies), renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = stage.scene
        renderer.pointOfView = stage.camera

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 16_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        let track = hasSound ? await Task.detached(priority: .userInitiated) { ClipSound.track(of: memory, seconds: ReplayClock.length + 0.3) }.value : nil
        let hearing = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: SoundMaker.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000])
        hearing.expectsMediaDataInRealTime = false
        if track != nil { writer.add(hearing) }
        guard writer.startWriting() else { throw writer.error ?? Trouble(errorDescription: "The file cannot be written.") }
        writer.startSession(atSourceTime: .zero)
        // Pictures and sound have to come along together: whichever the film is waiting for goes in.
        let pieces = Int(((ReplayStage.length + 0.3) / 0.1).rounded())
        var heard = 0
        func hear() throws {
            while let track, heard < pieces, hearing.isReadyForMoreMediaData, let piece = track.piece(from: Double(heard) * 0.1, seconds: 0.1) {
                guard hearing.append(piece) else { throw writer.error ?? Trouble(errorDescription: "The sound broke off.") }
                heard += 1
                // Or the film would wait for more of it, and take no more pictures.
                if heard == pieces { hearing.markAsFinished() }
            }
        }
        let caption = self.caption(title, size), count = Int((ReplayStage.length + 0.3) * Double(rate)), began = CACurrentMediaTime()
        for frame in 0..<count {
            stage.show(at: min(Double(frame) / Double(rate), ReplayStage.length), aspect: size.width / size.height)
            SCNTransaction.flush()
            let picture = renderer.snapshot(atTime: began + Double(frame) / Double(rate), with: size, antialiasingMode: .multisampling4X)
            guard let pool = adaptor.pixelBufferPool, let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Trouble(errorDescription: "A picture is missing.") }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Trouble(errorDescription: "There is not enough memory.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ) {
                let full = CGRect(origin: .zero, size: size), time = Double(frame) / Double(rate)
                context.draw(image, in: full)
                // The name comes when the blow has landed.
                context.setAlpha(min(max((time - 2.9) / 0.3, 0), 1))
                context.draw(caption.title, in: full)
                context.setAlpha(1)
                context.draw(caption.mark, in: full)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try hear()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? Trouble(errorDescription: "The film broke off.") }
                try hear()
                try await Task.sleep(for: .milliseconds(2))
            }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(rate))) else { throw writer.error ?? Trouble(errorDescription: "The film broke off.") }
            if frame % 12 == 0 { progress(Double(frame) / Double(count)); await Task.yield() }
        }
        input.markAsFinished()
        while track != nil, heard < pieces, writer.status == .writing { try hear(); try await Task.sleep(for: .milliseconds(1)) }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? Trouble(errorDescription: "The film was not finished.") }
    }

    /// The winner's name, and the name of the game in the corner.
    private static func caption(_ title: String, _ size: CGSize) -> (title: CGImage, mark: CGImage) {
        let unit = min(size.width, size.height) / 1080, shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
        shadow.shadowBlurRadius = 14 * unit
        shadow.shadowOffset = CGSize(width: 0, height: -3 * unit)
        func picture(_ text: String, _ font: NSFont, _ color: NSColor, _ place: (CGSize) -> CGPoint) -> CGImage {
            ArenaArtwork.draw(size) { _ in
                let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .shadow: shadow])
                words.draw(at: place(words.size()))
            }
        }
        let heavy = NSFont.systemFont(ofSize: 92 * unit, weight: .heavy, width: .condensed), small = NSFont.systemFont(ofSize: 30 * unit, weight: .semibold)
        return (
            picture(title, heavy, .white) { CGPoint(x: (size.width - $0.width) / 2, y: 92 * unit) },
            picture("Dock Fight", small, NSColor.white.withAlphaComponent(0.72)) { CGPoint(x: size.width - $0.width - 44 * unit, y: size.height - $0.height - 40 * unit) }
        )
    }
}
