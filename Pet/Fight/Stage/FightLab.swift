#if DEBUG
import AppKit
import AVFoundation
import SceneKit
import simd

/// Development aid: plays fights without showing them, and draws moments of them.
///
///     Pet --fightlab blows|guards|falls|stack|wear|moves|peaks|sounds --into <folder> --a jackie --b aj [--only jab,cross]
enum FightLab {
    struct Moment {
        let fighters: [Fighter]
        let events: [FightEvent]
        let phase: Match.Phase
    }

    static func run(_ name: String, into folder: URL, _ a: Figure, _ b: Figure, only: [String]) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let library = await MotionLibrary.load(), let first = FighterKit(a, library: library), let second = FighterKit(b, library: library) else { print("FIGHT cannot load"); return }
        let kits = [first, second]
        switch name {
        case "blows", "guards":
            let painter = Painter(kits)
            let isGuarded = name == "guards"
            for id in Blow.ID.allCases where only.isEmpty || only.contains(id.rawValue) {
                guard let blow = first.blows[id], let reach = first.reaches[id] else { continue }
                var match = Match(kits)
                match.stage(distance: reach.spot.z + reach.travel + 24)
                let film = play(&match, ticks: 110) { tick, match in
                    if tick == 20 { match.strike(0, id) }
                    return [[], isGuarded ? (blow.level == .low ? [.right, .down] : [.right]) : []]
                }
                let contact = film.firstIndex { $0.events.contains { event in
                    switch event.kind { case .hit, .blocked: true; default: false }
                } }
                let lands = contact ?? 20 + Int(blow.startup)
                let frames = [lands - 12, lands - 6, lands - 2, lands, lands + 4, lands + 9, lands + 16, lands + 30].map { min(max($0, 0), film.count - 1) }
                var title = "\(blow.name) (\(id.rawValue))  \(contact == nil ? "MISSED" : "lands after \(lands - 20)")"
                if contact != nil { title += String(format: "  health %.0f", film.last!.fighters[1].health) }
                painter.sheet(film, frames, title: title)?.write(to: folder.appendingPathComponent("\(name)-\(id.rawValue).png"))
                print("FIGHT \(title)")
            }
        case "falls":
            let painter = Painter(kits)
            for id in Blow.ID.allCases where only.contains(id.rawValue) {
                guard let blow = first.blows[id], let reach = first.reaches[id] else { continue }
                var match = Match(kits)
                match.stage(distance: reach.spot.z + reach.travel + 24)
                let film = play(&match, ticks: 290) { tick, match in
                    if tick == 20 { match.strike(0, id) }
                    return [[], []]
                }
                guard let lands = film.firstIndex(where: { $0.events.contains { if case .hit = $0.kind { true } else { false } } }) else { print("FIGHT \(id) missed"); continue }
                painter.sheet(film, (0..<32).map { min(lands + $0 * 6 - 4, film.count - 1) }, title: "\(blow.name), and getting up")?.write(to: folder.appendingPathComponent("fall-\(id.rawValue).png"))
                let low = film.map { $0.fighters[1].body.place(.hips).y }.min() ?? 0
                print(String(format: "FIGHT %@ lands at %d, hips as low as %.0f, lies from %d, up at %d", id.rawValue, lands, low,
                             film.firstIndex { if case .lying = $0.fighters[1].state { true } else { false } } ?? -1, film.lastIndex { $0.fighters[1].isDown }.map { $0 + 1 } ?? -1))
            }
        case "sounds":
            // Everything that can be heard, as it is and as it was made before there were recordings.
            func write(_ samples: [Float], _ name: String) {
                let form: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SoundMaker.rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
                guard !samples.isEmpty, let file = try? AVAudioFile(forWriting: folder.appendingPathComponent("\(name).wav"), settings: form), let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
                buffer.frameLength = buffer.frameCapacity
                for (n, sample) in samples.enumerated() { buffer.floatChannelData?[0][n] = sample }
                try? file.write(from: buffer)
            }
            for sound in FightSounds.Sound.allCases {
                write(sound.make(), "\(sound)-heard")
                write(sound.made(), "\(sound)-made")
            }
            print("FIGHT \(FightSounds.Sound.allCases.count) sounds")
        case "drops":
            // How high the lowest part of the body is during every kind of fall. Below zero it is in the floor, and high above it, it hangs in the air.
            for kind in MotionSet.Drop.allCases {
                var match = Match(kits), line = ""
                match.stage(distance: 200)
                for _ in 0..<20 { match.tick([[], []]) }
                match.putDown(1, kind)
                for tick in 0..<220 {
                    match.tick([[], []])
                    let one = match.fighters[1], low = match.hull(1).rods.map { min($0.a.y, $0.b.y) - $0.radius * 0.9 }.min() ?? 0, soles = one.kit.rig.soles.map { one.outside(one.body.place($0)).y }
                    if tick % 6 == 0 { line += String(format: " %.0f/%.0f", low, min(soles.min() ?? 0, 99)) }
                    if !one.isDown { break }
                }
                print("DROP \(second.figure.id) \(kind):\(line)")
            }
        case "human":
            // What the limits do to every recording: how many moments were beyond them, and how far hands and feet move.
            JointStudy.limits(Anatomy(library.rig), Figure.all.compactMap { FighterKit($0, library: library) }, only)
        case "skin":
            // Whether skin goes through skin, in as many fights as `--only` says.
            let everyone = Figure.all.compactMap { FighterKit($0, library: library) }, tally = await SkinCheck.fights(everyone, count: only.first.flatMap(Int.init) ?? 12, isSolid: !only.contains("plain"))
            print("SKIN \(tally.moments) moments")
            tally.report()
        case "twitch":
            // Whether solid bodies make anything shake or jump.
            await SkinCheck.twitches(Figure.all.compactMap { FighterKit($0, library: library) }, count: only.first.flatMap(Int.init) ?? 12)
        case "close":
            // `--only <game>,<fighter or ->,<tick>,<tick>...`
            guard only.count > 2, let game = Int(only[0]) else { return }
            SkinCheck.closeUps(Figure.all.compactMap { FighterKit($0, library: library) }, game: game, ticks: only.dropFirst(2).compactMap { Int($0) }, around: Int(only[1]), into: folder.appendingPathComponent("close-\(only.prefix(3).joined(separator: "-")).png"))
        case "story":
            // `--only <game>,<from>,<to>,<fighter>,<bone>`
            guard only.count == 5, let game = Int(only[0]), let from = Int(only[1]), let to = Int(only[2]), let who = Int(only[3]), let bone = Bone.allCases.first(where: { "\($0)" == only[4] }) else { return }
            await SkinCheck.story(Figure.all.compactMap { FighterKit($0, library: library) }, game: game, from: from, to: to, who: who, bone)
        case "joints":
            // What every joint does in all recordings, or in fights with `--only fights`. In degrees.
            let study = JointStudy(Anatomy(library.rig))
            if only.contains("fights") {
                let everyone = Figure.all.compactMap { FighterKit($0, library: library) }
                await study.fights(everyone)
            } else { study.recordings(only) }
            study.report(into: folder)
        case "stack":
            // How deep a step goes: the same fight on threads with less and less room. The last size printed is the one that was enough.
            for size in [4096, 2048, 1024, 768, 512, 384, 256, 192, 128, 96, 64] {
                let done = DispatchSemaphore(value: 0), pair = kits
                let thread = Thread {
                    var match = Match(pair, loadouts: [FightCheck.loadout(0), FightCheck.loadout(4)]), a = Brain(.hard, seed: 1), b = Brain(.hard, seed: 2)
                    let start = CACurrentMediaTime()
                    for _ in 0..<900 { match.tick([a.buttons(for: 0, in: match), b.buttons(for: 1, in: match)]) }
                    fputs(String(format: "STACK %d KB is enough, %.2f ms a step\n", size, (CACurrentMediaTime() - start) / 900 * 1000), stderr)
                    done.signal()
                }
                thread.stackSize = size * 1024
                thread.start()
                done.wait()
            }
        case "wear":
            // How the clothes look after more and more of a fight.
            let studio = SheetStudio(size: CGSize(width: 520, height: 700))
            var pictures: [(CGImage?, String)] = []
            for figure in Figure.all {
                guard let kit = FighterKit(figure, library: library), let body = FighterFigure(figure, outfit: figure.outfits[0]) else { continue }
                studio.scene.rootNode.addChildNode(body.root)
                let match = Match([kit, kit])
                for wear in [Float(0), 0.35, 0.7, 1] {
                    body.show(match.fighters[0].pose, at: .zero, facing: 1, yaw: -0.5, pointsPerCentimetre: 1)
                    body.setWear(wear)
                    pictures.append((studio.picture(around: .zero, angle: 0, zoom: 100), "\(figure.name) \(Int(wear * 100))%"))
                }
                body.root.removeFromParentNode()
            }
            SheetStudio.sheet(pictures, title: "wear", columns: 8, cell: CGSize(width: 300, height: 404))?.write(to: folder.appendingPathComponent("wear.png"))
        case "moves":
            // Walking, dashing, stepping aside, ducking and guarding, as the keys would do it.
            let painter = Painter(kits)
            let scenes: [(String, [(Range<Int>, Buttons)])] = [
                ("walk forward", [(5..<75, .right)]), ("walk back", [(5..<75, .left)]), ("dash in", [(5..<9, .right), (12..<16, .right)]), ("dash back", [(5..<9, .left), (12..<16, .left)]),
                ("step aside", [(5..<9, .up), (40..<44, .up)]), ("duck", [(5..<45, .down)]), ("guard, then low", [(5..<30, .left), (30..<60, [.left, .down])]),
            ]
            var pictures: [(CGImage?, String)] = []
            for (title, keys) in scenes {
                var match = Match(kits)
                match.stage(distance: title.contains("forward") || title.contains("dash in") ? 330 : 190)
                let film = play(&match, ticks: 80) { tick, _ in [keys.reduce([]) { $1.0.contains(tick) ? $0.union($1.1) : $0 }, []] }
                for (n, frame) in [6, 14, 20, 26, 32, 38, 46, 60].enumerated() { pictures.append((painter.picture(film[frame], around: 0), n == 0 ? title : "\(frame)")) }
            }
            SheetStudio.sheet(pictures, title: "moves", columns: 8, cell: CGSize(width: 330, height: 240))?.write(to: folder.appendingPathComponent("moves.png"))
        case "peaks":
            // For every recording: when each limb is fastest and when it is furthest forward, and what the head does. `only` is part of the file name.
            guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory), let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return }
            let paths = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" }.map { String($0.path.dropFirst(assets.path.count + 1)) }.filter { path in only.contains { path.contains($0) } }.sorted()
            for path in paths {
                guard let raw = MotionLoader.clip(path) else { print("PEAK cannot read \(path)"); continue }
                let rig = library.rig, clip = Recording(raw, rig: rig).clip, bodies = clip.frames.map { Body(rig, $0) }
                print(String(format: "PEAK %@  %.2f s  goes %.0f %.0f", path, clip.duration, clip.frames.last!.hips.x - clip.frames[0].hips.x, clip.frames.last!.hips.z - clip.frames[0].hips.z))
                func line(_ name: String, _ place: (Body) -> simd_float3, least: Float) {
                    let spots = bodies.map(place), paces = spots.indices.map { $0 == 0 ? 0 : simd_length(spots[$0] - spots[$0 - 1]) * 30 }
                    let far = spots.indices.map { spots[$0].z - clip.frames[$0].hips.z }, fast = paces.indices.max { paces[$0] < paces[$1] }!, most = far.indices.max { far[$0] < far[$1] }!
                    guard paces[fast] > least else { return }
                    let start = (0..<fast).last { paces[$0] < 110 } ?? 0
                    print(String(format: "PEAK    %-7@ leaves %.2f  fastest %.2f (%.0f cm/s at %.0f %.0f %.0f)  furthest %.2f (%.0f %.0f %.0f)  hips there %.0f %.0f", name as NSString, Float(start) / 30, Float(fast) / 30, paces[fast], spots[fast].x - clip.frames[fast].hips.x, spots[fast].y, far[fast],
                                 Float(most) / 30, spots[most].x - clip.frames[most].hips.x, spots[most].y, far[most], clip.frames[most].hips.x - clip.frames[0].hips.x, clip.frames[most].hips.z - clip.frames[0].hips.z))
                }
                for side in Side.allCases {
                    line(side == .left ? "L fist" : "R fist", { $0.place(rig.fists[side.rawValue]) }, least: 420)
                    line(side == .left ? "L elbow" : "R elbow", { $0.place(side.foreArm) }, least: 420)
                    line(side == .left ? "L foot" : "R foot", { ($0.place(side.foot) + $0.place(side.toe)) / 2 }, least: 520)
                    line(side == .left ? "L knee" : "R knee", { $0.place(side.leg) }, least: 420)
                }
                line("head", { $0.place(.head) }, least: 90)
            }
        default: print("FIGHT knows no \(name)")
        }
    }

    static func play(_ match: inout Match, ticks: Int, _ input: (Int, inout Match) -> [Buttons]) -> [Moment] {
        var film: [Moment] = []
        for tick in 0..<ticks {
            let buttons = input(tick, &match)
            match.tick(buttons)
            film.append(Moment(fighters: match.fighters, events: match.events, phase: match.phase))
        }
        return film
    }

    /// Draws both fighters as they were.
    final class Painter {
        private let studio = SheetStudio(size: CGSize(width: 330, height: 240))
        private let figures: [FighterFigure]

        init(_ kits: [FighterKit]) {
            figures = kits.compactMap { FighterFigure($0.figure, outfit: $0.figure.outfits[0]) }
            for figure in figures { studio.scene.rootNode.addChildNode(figure.root) }
        }

        /// `who` keeps the camera on one of them.
        func picture(_ moment: Moment, around who: Int? = nil, angle: Float = 0, zoom: Double = 108) -> CGImage? {
            for (figure, fighter) in zip(figures, moment.fighters) {
                figure.show(fighter.pose, at: fighter.onScreen(fighter.root), facing: fighter.facing, yaw: fighter.yaw, grips: fighter.grips, pointsPerCentimetre: 1)
            }
            let middle = (moment.fighters[0].onScreen(moment.fighters[0].root) + moment.fighters[1].onScreen(moment.fighters[1].root)) / 2
            return studio.picture(around: simd_float3(who.map { moment.fighters[$0].onScreen(moment.fighters[$0].root).x } ?? middle.x, 0, 0), angle: angle, zoom: zoom)
        }

        func sheet(_ film: [Moment], _ frames: [Int], title: String, angle: Float = 0, columns: Int = 8) -> SheetStudio.Sheet? {
            SheetStudio.sheet(frames.map { (picture(film[$0], angle: angle), "\($0)") }, title: title, columns: columns, cell: CGSize(width: 330, height: 240))
        }
    }
}
#endif
