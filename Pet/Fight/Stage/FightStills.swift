#if DEBUG
import AppKit
import SceneKit
import SwiftUI
import simd

/// Development aid: takes pictures of a fight as it looks on the desktop, without showing anything.
///
///     Pet --fight-stills <folder> --a jackie --b ninja [--at 120,300,480] [--background desktop.png] [--gpu]
final class FightStills {
    static func run(into folder: URL, _ a: Figure, _ b: Figure, at moments: [Int], background: CGImage?, measures: Bool) async {
        KickSounds.isSilent = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1470, height: 956)
        guard let library = await MotionLibrary.load(), let first = FighterKit(a, library: library), let second = FighterKit(b, library: library),
              let session = FightSession(FightSession.Setup(
                kits: [first, second], outfits: [a.outfits[0], b.outfits[min(1, b.outfits.count - 1)]], players: [.computer(Brain(.hard, seed: 5)), .computer(Brain(.hard, seed: 9))],
                rules: Match.Rules(), size: size, scale: 2.1
              ), input: FightInput()) else { print("STILLS cannot load"); return }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        session.enter()
        renderer.scene = session.stage.scene
        renderer.pointOfView = session.stage.camera
        renderer.delegate = session
        session.stage.scene.background.contents = NSColor.clear
        let hud = NSHostingView(rootView: FightHUD(display: session.display, top: 37))
        hud.frame = CGRect(origin: .zero, size: size)
        let holder = NSWindow(contentRect: hud.frame, styleMask: .borderless, backing: .buffered, defer: false)
        holder.contentView = hud
        var time = CACurrentMediaTime(), works: [Double] = []
        for frame in 0...(moments.max() ?? 0) {
            time += 1.0 / 60
            let began = CACurrentMediaTime()
            guard moments.contains(frame) else {
                renderer.update(atTime: time)
                works.append(CACurrentMediaTime() - began)
                if frame % 10 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
                continue
            }
            let scene = renderer.snapshot(atTime: time, with: CGSize(width: size.width * 2, height: size.height * 2), antialiasingMode: .multisampling4X)
            try? await Task.sleep(for: .milliseconds(60))
            hud.layoutSubtreeIfNeeded()
            guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let over = hud.bitmapImageRepForCachingDisplay(in: hud.bounds) else { continue }
            hud.cacheDisplay(in: hud.bounds, to: over)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            let full = CGRect(origin: .zero, size: size)
            if let background { NSImage(cgImage: background, size: size).draw(in: full) } else { NSGradient(starting: NSColor(srgbRed: 0.2, green: 0.38, blue: 0.62, alpha: 1), ending: NSColor(srgbRed: 0.72, green: 0.8, blue: 0.86, alpha: 1))?.draw(in: full, angle: 75) }
            NSColor.black.withAlphaComponent(0.22).setFill()
            full.fill(using: .sourceOver)
            scene.draw(in: full)
            NSImage(data: over.tiffRepresentation ?? Data())?.draw(in: full)
            NSGraphicsContext.restoreGraphicsState()
            try? picture.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(String(format: "still-%04d.png", frame)))
        }
        works.sort()
        print(String(format: "STILLS our code and SceneKit's update take %.2f ms a frame typically, %.2f in the worst hundredth", works[works.count / 2] * 1000, works[works.count * 99 / 100] * 1000))
        if measures, let meter = GraphicsMeter(size: CGSize(width: size.width * 2, height: size.height * 2)) {
            for _ in 0..<240 { time += 1.0 / 60; meter.render(renderer, at: time, phase: "fight") }
            print(meter.report())
        }
    }

    /// Tries out every power and every tool, and draws a row of moments of each.
    ///
    ///     Pet --power-stills <folder> [--only meeting,undo,draw]
    static func powers(into folder: URL, _ a: Figure, _ b: Figure, only: [String]) async {
        KickSounds.isSilent = true
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let size = CGSize(width: 1180, height: 560)
        guard let library = await MotionLibrary.load(), let first = FighterKit(a, library: library), let second = FighterKit(b, library: library) else { print("POWERS cannot load"); return }
        struct Trial { let name: String; let frames: [Int]; let act: (Int, inout Match) -> Void; var power = AppPower.heavy; var far: Float = 300 }
        var trials = AppPower.allCases.map { power in
            Trial(name: power.rawValue, frames: [36, 62, 84, 104, 130, 170, 230, 300], act: { tick, match in
                if tick == 4 { match.order(0, .take(slot: 0)) }
                if tick == 58 { match.order(0, .cast(power)) }
            }, power: power, far: power == .trash ? 420 : 300)
        }
        trials += MacPower.allCases.map { power in
            Trial(name: power.rawValue, frames: [20, 40, 60, 76, 96, 130, 170, 230], act: { tick, match in
                if power == .undo, tick == 4 || tick == 60 { match.strike(0, .sideKick) }
                if tick == (power == .undo ? 120 : 8) { match.order(0, .invoke(power)) }
            })
        }
        trials.append(Trial(name: "forceQuit", frames: [10, 30, 44, 56, 70, 90, 120, 160], act: { tick, match in
            if tick == 2 { match.fighters[1].health = 8 }
            if tick == 8 { match.order(0, .forceQuit) }
        }))
        trials.append(Trial(name: "hit", frames: [20, 40, 52, 58, 62, 66, 74, 90], act: { tick, match in
            if tick == 4 { match.order(0, .take(slot: 0)) }
            if tick == 46 { match.strike(0, .jab) }
        }, far: 130))
        trials.append(Trial(name: "toss", frames: [36, 46, 56, 62, 68, 74, 84, 110], act: { tick, match in
            if tick == 4 { match.order(0, .take(slot: 0)) }
            if tick == 46 { match.order(0, .toss) }
        }))
        for n in 0..<5 {
            trials.append(Trial(name: "draw\(n)", frames: [3, 16, 40, 80, 104, 112, 117, 128], act: { tick, match in
                if tick == 1 {
                    var dice = Dice(seed: 1)
                    // One of every kind.
                    var found: [Drawing] = []
                    while found.count < 40 { found.append(.sketch(&dice)) }
                    let kinds = found.sorted { Drawing.shape(of: $0.samples).shape.reach > Drawing.shape(of: $1.samples).shape.reach }
                    match.give(kinds[n * 9], to: 0)
                }
                if tick == 60, let thing = match.arena.things.first { match.order(0, .pick(thing: thing.id)) }
                if tick == 98 { match.strike(0, .jab) }
            }, far: 170))
        }
        for trial in trials where only.isEmpty || only.contains(trial.name) {
            let slots = [AppSlot(bundleID: "com.apple.\(trial.power.rawValue)", name: trial.power.name, power: trial.power), AppSlot(bundleID: "com.apple.iCal", name: "Calendar", power: .meeting)]
            guard let session = FightSession(FightSession.Setup(
                kits: [first, second], outfits: [a.outfits[0], b.outfits[0]], loadouts: [Fighter.Loadout(slots: slots), Fighter.Loadout(slots: slots)], players: [.dummy([]), .dummy([])],
                rules: Match.Rules(seconds: nil), size: size, scale: 2.4
            ), input: FightInput()) else { continue }
            session.change { $0.stage(distance: trial.far) }
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            session.enter()
            renderer.scene = session.stage.scene
            renderer.pointOfView = session.stage.camera
            renderer.delegate = session
            session.stage.scene.background.contents = trial.name == "darkMode" ? NSColor(srgbRed: 0.07, green: 0.08, blue: 0.1, alpha: 1) : NSColor(srgbRed: 0.62, green: 0.69, blue: 0.76, alpha: 1)
            var time = CACurrentMediaTime(), pictures: [(CGImage?, String)] = []
            for frame in 0...trial.frames.last! {
                time += 1.0 / 60
                session.change { trial.act(frame, &$0) }
                if trial.frames.contains(frame) {
                    pictures.append((renderer.snapshot(atTime: time, with: CGSize(width: 885, height: 420), antialiasingMode: .multisampling4X).cgImage(forProposedRect: nil, context: nil, hints: nil), "\(frame)"))
                } else { renderer.update(atTime: time) }
                if frame % 12 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
            }
            let health = session.state.fighters.map { Int($0.health) }
            SheetStudio.sheet(pictures, title: "\(trial.name)   health \(health[0]) and \(health[1])", columns: 4, cell: CGSize(width: 590, height: 280))?.write(to: folder.appendingPathComponent("\(trial.name).png"))
            print("POWERS \(trial.name) done, health \(health)")
        }
    }
}
#endif
