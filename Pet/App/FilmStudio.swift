#if DEBUG
import AppKit
import SwiftUI
import SceneKit

/// Development aid: films a move without showing anything on screen, at exactly 60 frames a second.
///
///     Pet --film <folder> --scene push|front|round|fly|rope|roll|big|walk|jog|sprint|back|halt --picture <window.png>
///     Pet --film <folder> --window x,y,width,height --from x --variation n --picture <window.png>
///
/// With `--slow 4` it takes four times as many frames, and `--between 1.2,2.4` only saves those seconds.
/// Saves every frame as a picture and the position of every important joint in `motion.csv`. With `--gpu` it saves
/// no pictures but measures how long the graphics card needs for a frame on a Retina display.
///
///     Pet --sweep <count> [--seed <number>] --picture <window.png>
///
/// Kicks that many windows of random sizes in random places, as fast as it can, and reports anything a body could
/// not do: a foot that misses its mark, slides, or sinks into the floor, a sudden jolt, or a kick that never ends.
final class FilmStudio: NSObject, SCNSceneRendererDelegate {
    private struct Scene {
        var window: CGRect?
        var petX: CGFloat = 330
        var cursor = CGPoint(x: 330, y: 20)
        var variation = 0
        var startsOnWindow = false
        /// Where the cursor moves to once the film begins.
        var goes: CGFloat?
        /// And where to some seconds later. Nil is wherever the pet is by then.
        var thenGoes: (after: Double, x: CGFloat?)?
        var showsEveryone = false
        var does: (() -> Void)?
        /// One after the other, three seconds each.
        var gestures: [() -> Void] = []
        /// Seconds between two outfits.
        var outfitEvery: Double?
        /// How far the cursor moves to either side of where it was, and how many seconds it stays there.
        var wiggle: (reach: CGFloat, every: Double)?
        var wait = 2.2
        var seconds = 8.0
    }

    /// Windows are measured from the lower left corner of the screen.
    private static let scenes: [String: Scene] = [
        "push": Scene(window: CGRect(x: 760, y: 120, width: 520, height: 440), variation: 0),
        "front": Scene(window: CGRect(x: 760, y: 120, width: 520, height: 440), variation: 1),
        "round": Scene(window: CGRect(x: 760, y: 120, width: 520, height: 440), variation: 2),
        "fly": Scene(window: CGRect(x: 760, y: 270, width: 520, height: 440)),
        "rope": Scene(window: CGRect(x: 700, y: 600, width: 430, height: 300), seconds: 16),
        "roll": Scene(window: CGRect(x: 520, y: 60, width: 460, height: 330), petX: 640, cursor: CGPoint(x: 640, y: 400), startsOnWindow: true, seconds: 10),
        "stomp": Scene(window: CGRect(x: 480, y: 170, width: 520, height: 400), petX: 640, cursor: CGPoint(x: 640, y: 600), startsOnWindow: true, seconds: 7),
        "inside": Scene(window: CGRect(x: 420, y: 60, width: 760, height: 560), petX: 640, cursor: CGPoint(x: 640, y: 20)),
        "big": Scene(window: CGRect(x: 230, y: 70, width: 1010, height: 760), petX: 120),
        // Following the cursor, over a short, a medium and a long distance.
        "walk": Scene(petX: 300, cursor: CGPoint(x: 300, y: 20), goes: 720, seconds: 5),
        "jog": Scene(petX: 250, cursor: CGPoint(x: 250, y: 20), goes: 1130, seconds: 4.5),
        "sprint": Scene(petX: 40, cursor: CGPoint(x: 40, y: 20), goes: 1440, seconds: 4.5),
        // The cursor changes its mind halfway: back the other way, or to a stop right here.
        "back": Scene(petX: 40, cursor: CGPoint(x: 40, y: 20), goes: 1440, thenGoes: (1.6, 60), seconds: 5),
        // Small moves of the cursor from side to side: a little, and a little more.
        "fidget": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), wiggle: (55, 0.45), seconds: 6),
        "wiggle": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), wiggle: (130, 0.7), seconds: 6),
        // Puts on one outfit after the other.
        "wardrobe": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), outfitEvery: 1.5, seconds: 13),
        "sit": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), does: { PetActions.goSit() }, seconds: 15),
        "climb": Scene(
            window: CGRect(x: 760, y: 40, width: 520, height: 420), petX: 560, cursor: CGPoint(x: 560, y: 20),
            does: { _ = PetActions.climbAndPerchOnWindowAutonomously() }, seconds: 18
        ),
        "gestures": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), gestures: [
            { PetActions.playArmStretch() }, { PetActions.playNeckStretch() }, { PetActions.playYawn() }, { PetActions.playLookAround() },
            { PetActions.playDoubleHandWave() }, { PetActions.playSurprise() }, { PetActions.playAngry() }, { PetActions.playPointing() },
            { PetActions.playTextingStyle1() }, { PetActions.playFreeTestPack() }
        ], seconds: CommandLine.arguments.contains("--short") ? 24 : 30),
        "portrait": Scene(petX: 700, cursor: CGPoint(x: 730, y: 320), seconds: 2),
        "everyone": Scene(petX: 700, cursor: CGPoint(x: 700, y: 20), showsEveryone: true, seconds: 10),
        "halt": Scene(petX: 40, cursor: CGPoint(x: 40, y: 20), goes: 1440, thenGoes: (1.6, nil), seconds: 4),
    ]

    private let folder: URL
    private let scene: Scene
    private let picture: CGImage?
    private let pet = PetController.shared
    private let size = CGSize(width: 1470, height: 956)
    private var log = "time,phase,x,y,yaw,hipsX,hipsY,headX,headY,LankleX,LankleY,LtoeX,LtoeY,RankleX,RankleY,RtoeX,RtoeY,LhandX,LhandY,RhandX,RhandY,winX,winY,winAngle,feet,clip,gap\n"
    private var start: TimeInterval = 0
    private static var running: FilmStudio?

    static func runIfRequested() -> Bool {
        let arguments = CommandLine.arguments
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        if let figure = Figure.all.first(where: { $0.id == value("--figure") }) { Wardrobe.shared.choose(figure, hurries: true) }
        if let cardsDir = value("--make-wardrobe-cards") {
            KickSounds.isSilent = true
            let studio = FilmStudio(folder: URL(fileURLWithPath: cardsDir, isDirectory: true), scene: Scene(), picture: nil)
            running = studio
            Task {
                await studio.renderWardrobeCards()
                NSApp.terminate(nil)
            }
            return true
        }
        if let folder = value("--clips") {
            let figure = Figure.all.first { $0.id == value("--figure") } ?? .jackie
            Task {
                await ClipSheets.run(
                    into: URL(fileURLWithPath: folder, isDirectory: true), only: (value("--only") ?? "").split(separator: ",").map(String.init),
                    figure: figure, steps: value("--steps").flatMap(Int.init) ?? 14
                )
                NSApp.terminate(nil)
            }
            return true
        }
        if let name = value("--fightlab") {
            func figure(_ option: String, _ usual: Figure) -> Figure { Figure.all.first { $0.id == value(option) } ?? usual }
            Task {
                await FightLab.run(
                    name, into: URL(fileURLWithPath: value("--into") ?? "/tmp", isDirectory: true), figure("--a", .jackie), figure("--b", .aj),
                    only: (value("--only") ?? "").split(separator: ",").map(String.init)
                )
                NSApp.terminate(nil)
            }
            return true
        }
        if let folder = value("--fight-stills") {
            func figure(_ option: String, _ usual: Figure) -> Figure { Figure.all.first { $0.id == value(option) } ?? usual }
            let background = value("--background").flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            Task {
                await FightStills.run(
                    into: URL(fileURLWithPath: folder, isDirectory: true), figure("--a", .jackie), figure("--b", .ninja),
                    at: (value("--at") ?? "60,200").split(separator: ",").compactMap { Int($0) }, background: background, measures: arguments.contains("--gpu")
                )
                NSApp.terminate(nil)
            }
            return true
        }
        if let folder = value("--power-stills") {
            func figure(_ option: String, _ usual: Figure) -> Figure { Figure.all.first { $0.id == value(option) } ?? usual }
            Task {
                await FightStills.powers(
                    into: URL(fileURLWithPath: folder, isDirectory: true), figure("--a", .jackie), figure("--b", .ninja), only: (value("--only") ?? "").split(separator: ",").map(String.init)
                )
                NSApp.terminate(nil)
            }
            return true
        }
        if let file = value("--fight-film") {
            func figure(_ option: String, _ usual: Figure) -> Figure { Figure.all.first { $0.id == value(option) } ?? usual }
            Task {
                await FightFilm.run(
                    into: URL(fileURLWithPath: file), figure("--a", .jackie), figure("--b", .ninja), seconds: value("--seconds").flatMap(Double.init) ?? 16, seed: value("--seed").flatMap(UInt64.init) ?? 5,
                    skill: Brain.Skill.allCases.first { $0.name.lowercased() == value("--skill") } ?? .hard, hasApps: !arguments.contains("--plain")
                )
                NSApp.terminate(nil)
            }
            return true
        }
        if arguments.contains("--check-fight") {
            Task { exit(await FightCheck.run(games: value("--check-fight").flatMap(Int.init) ?? 8) ? 0 : 1) }
            return true
        }
        if let what = value("--fight-pilot") {
            // For this one the pet has to be there too.
            let needsPet = what == "pet"
            Task {
                if needsPet { try? await Task.sleep(for: .seconds(4)) }
                await FightPilot(what, into: URL(fileURLWithPath: value("--into") ?? "/tmp", isDirectory: true)).run(a: value("--a"), b: value("--b"), code: value("--code") ?? "QX7KM", boss: value("--boss").flatMap(Boss.init))
                NSApp.terminate(nil)
            }
            return !needsPet
        }
        if let folder = value("--menu-stills") {
            Task {
                await MenuStills.run(into: URL(fileURLWithPath: folder, isDirectory: true), only: (value("--only") ?? "").split(separator: ",").map(String.init))
                NSApp.terminate(nil)
            }
            return true
        }
        if let name = value("--lab") {
            let figure = Figure.all.first { $0.id == value("--figure") } ?? .jackie
            Task {
                await MotionLab.run(name, into: URL(fileURLWithPath: value("--into") ?? "/tmp", isDirectory: true), figure: figure)
                NSApp.terminate(nil)
            }
            return true
        }
        if arguments.contains("--solid") {
            let figures = value("--figure").map { id in Figure.all.filter { $0.id == id } } ?? Figure.all
            Task {
                await SolidCheck.run(figures, table: value("--table"))
                NSApp.terminate(nil)
            }
            return true
        }
        if let count = value("--sweep").flatMap(Int.init) {
            KickSounds.isSilent = true
            let picture = value("--picture").flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            let studio = FilmStudio(folder: URL(fileURLWithPath: "/"), scene: Scene(), picture: picture)
            running = studio
            Task {
                await studio.sweep(count: count, seed: value("--seed").flatMap(UInt64.init) ?? 1)
                NSApp.terminate(nil)
            }
            return true
        }
        if let file = value("--wardrobe-picture") {
            // What the wardrobe window looks like, with the page for making an outfit open.
            if value("--figure") == nil { Wardrobe.shared.wear(Wardrobe.shared.custom) }
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 580, height: 1120), styleMask: [.titled], backing: .buffered, defer: false)
            let view = NSHostingView(rootView: WardrobeView())
            window.contentView = view
            Task {
                try? await Task.sleep(for: .seconds(1))
                if let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                    view.cacheDisplay(in: view.bounds, to: picture)
                    try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                }
                NSApp.terminate(nil)
            }
            return true
        }
        guard let folder = value("--film") else { return false }
        for name in (value("--with") ?? "").split(separator: ",") { Accessory(rawValue: String(name)).map { Wardrobe.shared.setWorn(true, $0) } }
        if let outfit = Wardrobe.shared.figure.outfits.first(where: { $0.id == value("--outfit") }) { Wardrobe.shared.wear(outfit, takesTime: false) }
        KickSounds.isSilent = true
        // Any other situation: --window x,y,width,height --from x --variation n, and with --towards x the pet is
        // on its way there when the kick begins, --after seconds later.
        let custom = value("--window").map { text -> Scene in
            let n = text.split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }, from = CGFloat(value("--from").flatMap(Double.init) ?? 330)
            return Scene(
                window: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), petX: from, cursor: CGPoint(x: value("--towards").flatMap(Double.init).map { CGFloat($0) } ?? from, y: 20),
                variation: value("--variation").flatMap(Int.init) ?? 0, wait: value("--after").flatMap(Double.init) ?? 2.2
            )
        }
        guard let scene = custom ?? scenes[value("--scene") ?? "push"] else { print("FILM unknown scene"); NSApp.terminate(nil); return true }
        let picture = value("--picture").flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let studio = FilmStudio(folder: URL(fileURLWithPath: folder, isDirectory: true), scene: scene, picture: picture)
        running = studio
        Task {
            await studio.film()
            NSApp.terminate(nil)
        }
        return true
    }

    private init(folder: URL, scene: Scene, picture: CGImage?) {
        self.folder = folder
        self.scene = scene
        self.picture = picture
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ (state >> 29)
        }
    }

    private func sweep(count: Int, seed: UInt64) async {
        guard let picture else { print("SWEEP needs a picture"); return }
        MacPetEnvironment.stageWindows = []
        pet.stageCursor = CGPoint(x: 700, y: 20)
        pet.configure(with: size)
        pet.currentScreenFrame = CGRect(origin: .zero, size: size)
        pet.activeDesktopIndex = 0
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = pet.scene
        renderer.pointOfView = pet.makeCameraNode(for: 0, screenSize: size)
        renderer.delegate = self
        var dice = Dice(state: seed &* 7919 &+ 17), time = CACurrentMediaTime(), frames = 0
        func step() async {
            time += 1.0 / 60
            frames += 1
            renderer.update(atTime: time)
            if frames % 4 == 0 { try? await Task.sleep(for: .milliseconds(1)) }
        }
        func joint(_ name: String) -> CGPoint {
            let p = pet.characterNode.childNode(withName: "mixamorig_" + name, recursively: true)?.presentation.worldPosition ?? SCNVector3Zero
            return CGPoint(x: p.x, y: p.y)
        }
        var misses: [CGFloat] = [], kinds: [String: Int] = [:], stuck = 0, detours = 0, problems: [String] = []
        for _ in 0..<150 { await step() }
        for round in 0..<count {
            let w = CGFloat.random(in: 260...1000, using: &dice), h = CGFloat.random(in: 180...700, using: &dice)
            let frame = CGRect(x: .random(in: 0...(1470 - w), using: &dice), y: .random(in: 0...(930 - h), using: &dice), width: w, height: h)
            pet.characterNode.position.x = .random(in: 30...1440, using: &dice)
            let isRushed = Bool.random(using: &dice)
            pet.stageCursor = CGPoint(x: isRushed ? .random(in: 30...1440, using: &dice) : pet.characterNode.position.x, y: 20)
            // Sometimes the pet is standing still, and sometimes it is in the middle of something.
            for _ in 0..<(isRushed ? .random(in: 5...60, using: &dice) : 60) { await step() }
            // Some of the time it stands on top of the window.
            let isOnTop = Bool.random(using: &dice) && Bool.random(using: &dice) && frame.maxY < 640
            if isOnTop {
                let window = MacPetWindow(
                    id: 100 + round, pid: 1, app: "prop", title: "", frame: MacPetFrame(x: frame.minX, y: size.height - frame.maxY, w: w, h: h),
                    display: 1, space: 1, isVisible: true, isMinimized: false, isHidden: false
                )
                MacPetEnvironment.stageWindows = [window]
                pet.stageCursor = CGPoint(x: frame.minX + w * .random(in: 0.1...0.9, using: &dice), y: frame.maxY + 40)
                pet.perch(on: window, x: pet.stageCursor!.x)
                for _ in 0..<30 { await step() }
            }
            let from = pet.characterNode.position.x, variation = Int.random(in: 0...2, using: &dice)
            pet.kickVariation = variation
            pet.lastKickMiss = nil
            let quartz = CGRect(x: frame.minX, y: size.height - frame.maxY, width: w, height: h)
            pet.kick(.prop(id: 100 + round, frame: quartz, picture: picture, screen: size, onMove: {}))
            MacPetEnvironment.stageWindows = []
            var hips: [CGPoint] = [], phases: [String] = [], jolt: (CGFloat, String) = (0, ""), sunk: (CGFloat, String) = (0, ""), used = 0
            for _ in 0..<900 {
                await step()
                used += 1
                let phase = pet.kickPhaseName
                if phases.last != phase { phases.append(phase) }
                if phase == "none", used > 2 { break }
                hips.append(joint("Hips"))
                if hips.count > 2 {
                    let a = hips[hips.count - 3], b = hips[hips.count - 2], c = hips[hips.count - 1]
                    let g = hypot(c.x - 2 * b.x + a.x, c.y - 2 * b.y + a.y) * 3600 / 1717
                    if g > jolt.0 { jolt = (g, phase) }
                }
                let low = min(joint("LeftFoot").y - 14.3, joint("RightFoot").y - 14.3, joint("LeftToe_End").y - 1.2, joint("RightToe_End").y - 1.2)
                if low < sunk.0 { sunk = (low, phase) }
            }
            let kind = phases.contains("stomping") ? "stomp" : phases.contains("pulling") ? "rope" : phases.contains("kicking") ? "kick" : "neither"
            kinds[kind, default: 0] += 1
            var trouble: [String] = []
            if used >= 900 { stuck += 1; trouble.append("never finished, in \(phases.last ?? "?")") }
            if isOnTop != (kind == "stomp") { trouble.append("stood on it: \(isOnTop), but did: \(kind)") }
            if phases.contains("backingUp") { detours += 1 }
            if kind == "neither" { trouble.append("did nothing") }
            if let miss = pet.lastKickMiss {
                misses.append(miss)
                if miss > 4 { trouble.append("missed by \(Int(miss))") }
            }
            if jolt.0 > 14 { trouble.append("jolt of \(Int(jolt.0)) g while \(jolt.1)") }
            if sunk.0 < -6 { trouble.append("foot \(Int(-sunk.0)) points into the floor while \(sunk.1)") }
            if !trouble.isEmpty { problems.append("  #\(round) window \(Int(frame.minX)),\(Int(frame.minY)) \(Int(w))x\(Int(h)) from x=\(Int(from)) variation \(variation): \(trouble.joined(separator: ", ")) [\(phases.joined(separator: " "))]") }
            pet.returnKickedWindow()
        }
        let sorted = misses.sorted()
        print("SWEEP \(count) windows: \(kinds), \(stuck) stuck, \(detours) had to walk round it, \(problems.count) with a problem. Sole off by \(sorted.isEmpty ? 0 : (sorted[sorted.count / 2] * 10).rounded() / 10) points typically, \((sorted.last ?? 0).rounded()) at worst")
        problems.prefix(30).forEach { print($0) }
    }

    private func film() async {
        let screen = CGRect(origin: .zero, size: size)
        let quartz = scene.window.map { CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height) }
        MacPetEnvironment.stageWindows = quartz.map {
            [MacPetWindow(
                id: 1, pid: 1, app: "prop", title: "", frame: MacPetFrame(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height),
                display: 1, space: 1, isVisible: true, isMinimized: false, isHidden: false
            )]
        } ?? []
        pet.stageCursor = scene.cursor
        pet.configure(with: size)
        pet.currentScreenFrame = screen
        pet.activeDesktopIndex = 0
        pet.characterNode.position = SCNVector3(scene.petX, 0, 0)
        pet.kickVariation = scene.variation

        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = pet.scene
        renderer.pointOfView = pet.makeCameraNode(for: 0, screenSize: size)
        renderer.delegate = self
        pet.scene.background.contents = NSColor.clear
        // A camera close by that goes round the pet's upper body once every four seconds.
        let orbit = CommandLine.arguments.contains("--orbit") ? SCNNode() : nil
        if let orbit {
            orbit.camera = SCNCamera()
            orbit.camera?.usesOrthographicProjection = true
            orbit.camera?.orthographicScale = CommandLine.arguments.contains("--whole") ? 190 : 78
            orbit.camera?.zFar = 2000
            pet.scene.rootNode.addChildNode(orbit)
            renderer.pointOfView = orbit
        }

        // The real window, until the kick swaps it for its picture.
        let standIn = scene.window.flatMap { frame in
            picture.map { picture in
                let plane = SCNPlane(width: frame.width, height: frame.height)
                plane.materials = [KickArtwork.material(KickArtwork.standardColors(picture))]
                let node = SCNNode(geometry: plane)
                node.renderingOrder = -30
                return node
            }
        }
        if let standIn, let frame = scene.window {
            standIn.position = SCNVector3(frame.midX, frame.midY, -45)
            pet.scene.rootNode.addChildNode(standIn)
        }

        start = CACurrentMediaTime()
        let writing = DispatchGroup(), queue = DispatchQueue(label: "film", attributes: .concurrent), room = DispatchSemaphore(value: 8)
        let meter = CommandLine.arguments.contains("--gpu") ? GraphicsMeter(size: CGSize(width: size.width * 2, height: size.height * 2)) : nil
        var frame = 0, asked = false, warmUp = scene.wait
        if scene.startsOnWindow { pet.climbAndPerchOnWindowAutonomously(wallSitAfterClimb: false); warmUp = 12 }
        let arguments = CommandLine.arguments
        func value(_ name: String) -> String? { arguments.firstIndex(of: name).map { arguments[$0 + 1] } }
        let rate = 60 * (value("--slow").flatMap(Double.init) ?? 1)
        let between = value("--between").map { $0.split(separator: ",").compactMap { Double($0) } } ?? [0, scene.seconds]
        while true {
            // Otherwise it would sit down out of boredom before the film begins.
            if !asked { pet.stayAwake() }
            let time = Double(frame) / rate
            if let orbit {
                let angle = CGFloat(time) / 4 * 2 * .pi, spot = pet.characterNode.position, height = (CommandLine.arguments.contains("--whole") ? 92 : 142) * pet.characterNode.scale.y
                orbit.position = SCNVector3(spot.x + sin(angle) * 600, spot.y + height + 60, spot.z + cos(angle) * 600)
                orbit.look(at: SCNVector3(spot.x, spot.y + height, spot.z))
            }
            var image = NSImage()
            if let meter { meter.render(renderer, at: start + time, phase: asked ? pet.kickPhaseName : nil) } else {
                image = renderer.snapshot(atTime: start + time, with: size, antialiasingMode: .multisampling4X)
            }
            if !asked, time >= warmUp || (scene.startsOnWindow && pet.isOnWindowTop && time > 1) {
                asked = true
                log = String(log.prefix(while: { $0 != "\n" })) + "\n"
                start += time
                frame = 0
                scene.does?()
                if let x = scene.goes { pet.stageCursor = CGPoint(x: x, y: 20) }
                if scene.does == nil, let quartz, let picture { pet.kick(.prop(id: 1, frame: quartz, picture: picture, screen: size, onMove: { standIn?.isHidden = true })) }
                continue
            }
            if asked, let next = scene.thenGoes, frame == Int(next.after * rate) {
                pet.stageCursor = CGPoint(x: next.x ?? pet.characterNode.position.x, y: 20)
            }
            if asked, frame % Int(rate * 3) == 0, scene.gestures.indices.contains(frame / Int(rate * 3)) { scene.gestures[frame / Int(rate * 3)]() }
            if scene.showsEveryone, asked, frame % Int(rate * 1.5) == Int(rate * 0.5), frame / Int(rate * 1.5) < Figure.all.count {
                Wardrobe.shared.choose(Figure.all[(frame / Int(rate * 1.5) + 1) % Figure.all.count])
                try? await Task.sleep(for: .milliseconds(900))
            }
            if let every = scene.outfitEvery, Int(time / every) != Int((time - 1 / rate) / every), Int(time / every) < Outfit.all.count {
                Wardrobe.shared.wear(Outfit.all[Int(time / every)])
                try? await Task.sleep(for: .milliseconds(300))
            }
            if asked, let wiggle = scene.wiggle {
                // Moves over within a tenth of a second, like a hand does.
                let turn = Int(time / wiggle.every), within = min((time - Double(turn) * wiggle.every) / 0.1, 1)
                let to = turn % 2 == 0 ? wiggle.reach : -wiggle.reach, from = turn == 0 ? 0 : -to
                pet.stageCursor = CGPoint(x: scene.cursor.x + from + (to - from) * within, y: 20)
            }
            if asked {
                if time > between[1] { break }
                let url = folder.appendingPathComponent(String(format: "%04d.png", frame))
                if meter == nil, time >= between[0] { room.wait(); queue.async(group: writing) {
                    if let data = image.tiffRepresentation, let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [.compressionFactor: 0.1]) {
                        try? png.write(to: url)
                    }
                    room.signal()
                } }
            }
            frame += 1
            // Keep pace with the clock, and let the main thread finish what the pet has asked of it.
            // Measuring the graphics card needs it to run at full speed, so then there is no waiting.
            let ahead = meter == nil ? start + Double(frame) / rate - CACurrentMediaTime() : 0
            try? await Task.sleep(for: .seconds(max(ahead, 0.0005)))
        }
        writing.wait()
        if let meter { print(meter.report()) }
        try? log.write(to: folder.appendingPathComponent("motion.csv"), atomically: true, encoding: .utf8)
        print(String(format: "FILM %d frames, sole missed by %.1f points", frame, pet.lastKickMiss ?? -1))
    }

    /// Renders crisp 4x-MSAA transparent face portraits and full-body outfit cards for every character.
    private func renderWardrobeCards() async {
        MacPetEnvironment.stageWindows = []
        pet.stageCursor = CGPoint(x: 735, y: 315)
        pet.configure(with: size)
        pet.currentScreenFrame = CGRect(origin: .zero, size: size)
        pet.activeDesktopIndex = 0
        pet.characterNode.position = SCNVector3(700, 0, 0)

        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = pet.scene
        renderer.pointOfView = pet.makeCameraNode(for: 0, screenSize: size)
        renderer.delegate = self
        pet.scene.background.contents = NSColor.clear

        var simTime = CACurrentMediaTime()
        func advanceFrames(_ count: Int) async {
            for i in 0..<count {
                pet.stayAwake()
                simTime += 1.0 / 60.0
                renderer.update(atTime: simTime)
                if i % 6 == 0 { try? await Task.sleep(for: .milliseconds(2)) }
            }
        }
        func saveCropped(_ snapshot: NSImage, rect: CGRect, outSize: CGSize, to name: String) {
            guard let cg = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let scaleX = CGFloat(cg.width) / size.width, scaleY = CGFloat(cg.height) / size.height
            let pxRect = CGRect(
                x: (rect.minX * scaleX).rounded(),
                y: ((size.height - rect.maxY) * scaleY).rounded(),
                width: (rect.width * scaleX).rounded(),
                height: (rect.height * scaleY).rounded()
            ).intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            guard let cropped = cg.cropping(to: pxRect) else { return }
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(outSize.width), pixelsHigh: Int(outSize.height),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            )
            guard let rep else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSGraphicsContext.current?.imageInterpolation = .high
            NSImage(cgImage: cropped, size: outSize).draw(in: CGRect(origin: .zero, size: outSize))
            NSGraphicsContext.restoreGraphicsState()
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent(name))
            }
        }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await advanceFrames(45)

        for figure in Figure.all {
            Wardrobe.shared.choose(figure, hurries: true)
            // A body of its own takes a moment to load.
            for _ in 0..<200 where !Wardrobe.shared.isSettled {
                try? await Task.sleep(for: .milliseconds(20))
                await advanceFrames(1)
            }
            await advanceFrames(8)

            for (idx, outfit) in figure.outfits.enumerated() {
                Wardrobe.shared.wear(outfit, takesTime: false)
                try? await Task.sleep(for: .milliseconds(70))
                pet.stageCursor = CGPoint(x: 728, y: 300)
                await advanceFrames(10)
                let snap = renderer.snapshot(atTime: simTime, with: size, antialiasingMode: .multisampling4X)

                // Framed by how tall they are. The numbers are Jackie's.
                let head = CGFloat(pet.characterNode.childNode(withName: "mixamorig_Head", recursively: true)?.presentation.worldPosition.y ?? 238)
                let tall = max(316, head + 84), wide = tall * 140 / 316
                if idx == 0, figure != .jackie {
                    // 200x200 close-up head & collar portrait matching face-jackie.png framing
                    saveCropped(
                        snap,
                        rect: CGRect(x: 652, y: head - 34, width: 98, height: 98),
                        outSize: CGSize(width: 200, height: 200),
                        to: "face-\(figure.id).png"
                    )
                }
                if figure != .jackie {
                    saveCropped(
                        snap,
                        rect: CGRect(x: 702 - wide / 2, y: -4, width: wide, height: tall),
                        outSize: CGSize(width: 150, height: 338),
                        to: "\(figure.id)-\(outfit.id).png"
                    )
                }
            }
        }
        print("WARDROBE CARDS rendered for \(Figure.all.count) characters into \(folder.path)")
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        pet.update(atTime: time, screenSize: size)
    }

    func renderer(_ renderer: SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
        pet.applySurfaceContactAndRootStabilization()
    }

    func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        func joint(_ name: String) -> String {
            guard let p = pet.characterNode.childNode(withName: "mixamorig_" + name, recursively: true)?.presentation.worldPosition else { return "0,0" }
            return String(format: "%.2f,%.2f", p.x, p.y)
        }
        guard start > 0 else { return }
        let node = pet.characterNode.presentation
        let joints = ["Hips", "Head", "LeftFoot", "LeftToe_End", "RightFoot", "RightToe_End", "LeftHand", "RightHand"].map(joint).joined(separator: ",")
        let body = pet.flyingBodies.last
        // How far the left foot is to the left of the right one, in centimetres. Below zero the legs are crossed.
        func toe(_ side: String) -> SCNVector3 { pet.characterNode.childNode(withName: "mixamorig_\(side)ToeBase", recursively: true)?.presentation.worldPosition ?? SCNVector3Zero }
        let l = toe("Left"), r = toe("Right"), yaw = node.eulerAngles.y
        let gap = ((l.x - r.x) * cos(yaw) - (l.z - r.z) * sin(yaw)) / 1.75
        log += String(format: "%.4f,%@,%.2f,%.2f,%.3f,%@,%.2f,%.2f,%.4f,%@,%@,%.1f\n", time - start, pet.kickPhaseName, node.position.x, node.position.y, node.eulerAngles.y, joints, body?.center.x ?? 0, body?.center.y ?? 0, body?.angle ?? 0, pet.footStates, pet.activity, gap)
    }
}

/// Renders frames into a texture and asks the graphics card how long each one took.
final class GraphicsMeter {
    private let queue: MTLCommandQueue
    private let pass = MTLRenderPassDescriptor()
    private let size: CGSize
    private var times: [String: [Double]] = [:]
    private var slow: [String] = []
    private var frame = 0

    init?(size: CGSize) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        self.size = size
        func texture(_ format: MTLPixelFormat, samples: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width), height: Int(size.height), mipmapped: false)
            descriptor.textureType = samples > 1 ? .type2DMultisample : .type2D
            descriptor.sampleCount = samples
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        pass.colorAttachments[0].texture = texture(.bgra8Unorm_srgb, samples: 4)
        pass.colorAttachments[0].resolveTexture = texture(.bgra8Unorm_srgb, samples: 1)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = texture(.depth32Float, samples: 4)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
    }

    func render(_ renderer: SCNRenderer, at time: TimeInterval, phase: String?) {
        guard let commands = queue.makeCommandBuffer() else { return }
        let began = CACurrentMediaTime()
        renderer.render(atTime: time, viewport: CGRect(origin: .zero, size: size), commandBuffer: commands, passDescriptor: pass)
        // Whatever the graphics card has never drawn before is prepared here, which holds up the frame.
        let taken = (CACurrentMediaTime() - began) * 1000
        frame += 1
        if taken > 9 { slow.append(String(format: "%.0f ms in frame %d (%@)", taken, frame, phase ?? "warming up")) }
        commands.commit()
        commands.waitUntilCompleted()
        if let phase { times[phase, default: []].append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
    }

    func report() -> String {
        "GPU ms per frame (a frame lasts 16.7): " + times.sorted { $0.key < $1.key }.map { name, values in
            let sorted = values.sorted()
            return String(format: "%@ %.1f (worst %.1f)", name, sorted[sorted.count / 2], sorted[Int(Double(sorted.count - 1) * 0.98)])
        }.joined(separator: ", ") + "\nSLOW " + (slow.isEmpty ? "none" : slow.joined(separator: ", "))
    }
}
#endif
