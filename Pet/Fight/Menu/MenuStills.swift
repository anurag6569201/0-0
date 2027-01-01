#if DEBUG
import AppKit
import SceneKit
import SwiftUI

/// Development aid: draws every menu, the replay and a saved clip, without showing anything.
///
///     Pet --menu-stills <folder> [--only lobby,reveal,draw,pause,result,keys,replay,clip]
enum MenuStills {
    static func run(into folder: URL, only: [String]) async {
        KickSounds.isSilent = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1470, height: 956), game = FightGame.shared
        func wants(_ name: String) -> Bool { only.isEmpty || only.contains(name) }
        func draw(_ view: some View, _ name: String, size: CGSize = size) async {
            let host = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity).environment(\.colorScheme, .dark).tint(FightLook.gold)), window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            host.frame = CGRect(origin: .zero, size: size)
            window.contentView = host
            try? await Task.sleep(for: .milliseconds(700))
            host.layoutSubtreeIfNeeded()
            guard let over = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: over)
            guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            let full = CGRect(origin: .zero, size: size)
            NSGradient(starting: NSColor(srgbRed: 0.13, green: 0.22, blue: 0.36, alpha: 1), ending: NSColor(srgbRed: 0.36, green: 0.42, blue: 0.46, alpha: 1))?.draw(in: full, angle: 75)
            NSImage(data: over.tiffRepresentation ?? Data())?.draw(in: full)
            NSGraphicsContext.restoreGraphicsState()
            try? picture.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
            print("MENUS \(name)")
        }
        game.pretend(.lobby)
        if wants("lobby") {
            await draw(LobbyView(game: game).padding(.top, 37), "lobby")
            game.setup.mode = .arcade
            await draw(LobbyView(game: game).padding(.top, 37), "lobby-arcade")
            game.setup.mode = .computer
        }
        if wants("reveal") { await draw(RevealView(game: game), "reveal") }
        if wants("draw") { await draw(DrawingView(game: game, who: 0), "draw") }
        if wants("pause") { await draw(PauseView(game: game), "pause") }
        if wants("keys") { await draw(KeysView(controls: nil).background(Color(white: 0.16)), "keys", size: CGSize(width: 470, height: 560)) }
        guard wants("result") || wants("replay") || wants("clip") else { return }
        guard let memory = await fight() else { print("MENUS no fight"); return }
        if wants("result") { game.pretend(.over(memory.winner), memory); await draw(ResultView(game: game, winner: memory.winner).padding(.top, 37), "result") }
        if wants("replay") {
            let bodies = zip(memory.figures, memory.outfits).compactMap { FighterFigure($0, outfit: $1) }, stage = ReplayStage(memory, figures: bodies), renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = stage.scene
            renderer.pointOfView = stage.camera
            var pictures: [(CGImage?, String)] = []
            for round in 0..<2 {
                for step in 0..<6 {
                    let time = [0.1, 1.3, 2.2, 3.4, 4.4, 5.8][step]
                    stage.show(at: time, round: round)
                    pictures.append((renderer.snapshot(atTime: CACurrentMediaTime(), with: CGSize(width: 960, height: 540), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil), "\(time)"))
                }
            }
            SheetStudio.sheet(pictures, title: "replay", columns: 3, cell: CGSize(width: 640, height: 360))?.write(to: folder.appendingPathComponent("replay.png"))
            print("MENUS replay, knockout at \(memory.knockout) of \(memory.frames.count)")
        }
        if wants("clip") {
            let start = CACurrentMediaTime(), url = folder.appendingPathComponent("clip.mp4")
            do {
                try await ClipMaker.make(memory, title: "\(memory.figures[memory.winner].name) wins", size: ClipMaker.Shape.tall.size, into: url) { _ in }
                print(String(format: "MENUS clip made in %.1f s", CACurrentMediaTime() - start))
            } catch { print("MENUS clip failed: \(error)") }
        }
    }

    /// Lets two computers fight until one is down for good.
    private static func fight() async -> FightMemory? {
        let a = Figure.all[0], b = Figure.all[3], size = CGSize(width: 1470, height: 956)
        guard let library = await MotionLibrary.load(), let first = FighterKit(a, library: library), let second = FighterKit(b, library: library),
              let session = FightSession(FightSession.Setup(
                kits: [first, second], outfits: [a.outfits[0], b.outfits[0]], players: [.computer(Brain(.hard, seed: 21)), .computer(Brain(.normal, seed: 4))], rules: Match.Rules(wins: 1), size: size, scale: 2.3
              ), input: FightInput()) else { return nil }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        session.enter()
        renderer.scene = session.stage.scene
        renderer.delegate = session
        var time = CACurrentMediaTime()
        for frame in 0..<9000 {
            time += 1.0 / 60
            renderer.update(atTime: time)
            if let ending = session.ending { return ending }
            if frame % 60 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        }
        return nil
    }
}
#endif
