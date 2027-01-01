#if DEBUG
import AppKit
import SceneKit
import simd
import SwiftUI

/// Plays the whole game on the real screen, the way a person would: presses the buttons in the menus, draws with a mouse of
/// its own, and fights with key presses. None of that leaves this app, so the real keyboard and mouse are left alone, and
/// nothing is kept (see `FightStore`).
///
///     Pet --fight-pilot <what> --into <folder> [--code ABCDE] [--boss inbox] [--a jackie] [--b ninja]
///
/// `what` is one of solo, together, arcade, boss, training, ghost, watch, host, join, pet.
final class FightPilot {
    private let game = FightGame.shared
    private let what: String
    private let folder: URL
    private let began = CACurrentMediaTime()
    private var held: [Buttons] = [[], []]
    private var problems = 0
    private var clicks = 100

    init(_ what: String, into folder: URL) {
        (self.what, self.folder) = (what, folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setvbuf(stdout, nil, _IONBF, 0)
    }

    // MARK: Telling what happens

    private func say(_ text: String) { print(String(format: "PILOT %@ %5.1f  ", what, CACurrentMediaTime() - began) + text) }

    private func expect(_ isTrue: Bool, _ text: String) {
        if isTrue { say("ok    \(text)") } else { problems += 1; say("WRONG \(text)") }
    }

    @discardableResult
    private func wait(_ text: String, upTo limit: Double = 8, until isDone: () -> Bool) async -> Bool {
        let start = CACurrentMediaTime()
        while !isDone() {
            guard CACurrentMediaTime() - start < limit else { problems += 1; say("WRONG never: \(text), step is \(game.step)"); return false }
            try? await Task.sleep(for: .milliseconds(8))
        }
        say(String(format: "ok    %@ after %.2f s", text, CACurrentMediaTime() - start))
        return true
    }

    private func rest(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Pictures of the game's own windows, as they really are on the screen.
    private func shoot(_ name: String) async {
        for (part, window) in [("stage", game.overlay?.window), ("menus", game.panel)] where window?.isVisible == true {
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            tool.arguments = ["-x", "-o", "-l\(window!.windowNumber)", folder.appendingPathComponent("\(what)-\(name)-\(part).png").path]
            try? tool.run()
            while tool.isRunning { try? await Task.sleep(for: .milliseconds(15)) }
        }
    }

    // MARK: Hands

    /// Everything in the menus that can be pressed, with what is written on it.
    private func buttons(in place: Any, depth: Int = 0) -> [(text: String, thing: AnyObject)] {
        guard depth < 40 else { return [] }
        let thing = place as AnyObject, role = thing.accessibilityRole?() as NSAccessibility.Role?
        let text = [thing.accessibilityLabel?() as String?, thing.accessibilityTitle?() as String?].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let own = [.button, .checkBox, .radioButton].contains(role) ? [(text, thing)] : []
        return own + ((thing.accessibilityChildren?() as [Any]?) ?? []).flatMap { buttons(in: $0, depth: depth + 1) }
    }

    /// Presses a button by what is written on it.
    @discardableResult
    private func press(_ label: String) async -> Bool {
        guard let menus = game.panel?.contentView else { expect(false, "there are menus for \(label)"); return false }
        for _ in 0..<60 {
            let all = buttons(in: menus).filter { $0.thing.isAccessibilityEnabled?() ?? true }
            if let button = all.first(where: { $0.text == label }) ?? all.first(where: { $0.text.hasPrefix(label) }) {
                let did = button.thing.accessibilityPerformPress?() ?? false
                expect(did, "pressed \(label)")
                return did
            }
            await rest(0.03)
        }
        expect(false, "a button that says \(label); there are \(buttons(in: menus).map(\.text).joined(separator: " | "))")
        return false
    }

    private func key(_ code: UInt16, _ isDown: Bool) {
        guard let event = NSEvent.keyEvent(
            with: isDown ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    private func tap(_ code: UInt16) async {
        key(code, true)
        await rest(0.05)
        key(code, false)
        await rest(0.03)
    }

    /// Holds down exactly these buttons on one of the two sets of keys.
    private func hold(_ buttons: Buttons, set: Int = 0) {
        let map = FightKeyStore.maps[set]
        for one in map.all where buttons.contains(one.1) != held[set].contains(one.1) { key(map[keyPath: one.0], buttons.contains(one.1)) }
        held[set] = buttons
    }

    /// Draws with the mouse. The points are centimetres on the stage.
    private func draw(_ points: [CGPoint]) async {
        guard let panel = game.panel else { return }
        let scale = CGFloat(FightGame.scale(for: panel.frame.size))
        func send(_ kind: NSEvent.EventType, _ point: CGPoint) {
            let place = CGPoint(x: panel.frame.width / 2 + point.x * scale, y: FightScene.floor + point.y * scale)
            guard let event = NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: clicks, clickCount: 1, pressure: kind == .leftMouseUp ? 0 : 1) else { return }
            panel.sendEvent(event)
        }
        clicks += 1
        send(.leftMouseDown, points[0])
        for point in points.dropFirst() { send(.leftMouseDragged, point); await rest(0.012) }
        send(.leftMouseUp, points.last!)
    }

    /// Asks the system which window a click would go to at a point of the stage, without clicking.
    private func isHit(_ window: NSWindow?, at point: CGPoint) async -> Bool {
        guard let window, let panel = game.panel else { return false }
        let scale = CGFloat(FightGame.scale(for: window.frame.size)), place = CGPoint(x: window.frame.midX + point.x * scale, y: window.frame.minY + FightScene.floor + point.y * scale)
        panel.ignoresMouseEvents = false
        defer { panel.ignoresMouseEvents = true }
        // The system hears about it a moment later.
        await rest(0.06)
        return NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    /// A stick with a heavy end.
    private func club(at x: CGFloat) -> [CGPoint] {
        (0...20).map { CGPoint(x: x + CGFloat($0) * 0.4, y: 45 + CGFloat($0) * 4) } + (0...30).map { let a = CGFloat($0) / 30 * 2 * .pi; return CGPoint(x: x + 8 + sin(a) * 13, y: 138 - cos(a) * 11) }
    }

    /// Fights with the keys until something happens.
    private func fight(_ brains: [Brain], upTo limit: Double, until isDone: () -> Bool) async {
        var brains = brains
        let start = CACurrentMediaTime()
        while !isDone(), CACurrentMediaTime() - start < limit {
            if game.step == .fighting, let match = game.session?.state {
                for i in brains.indices { hold(brains[i].buttons(for: brains.count == 1 ? game.side : i, in: match), set: i) }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        for i in brains.indices { hold([], set: i) }
    }

    // MARK: What there is to play

    func run(a: String?, b: String?, code: String, boss: Boss?) async {
        KickSounds.isSilent = true
        FightWindow.seemsKey = true
        game.isQuiet = true
        if what == "pet" { await withPet(); return end() }
        // Without this nobody is told what is in the menus.
        for name in ["AXEnhancedUserInterface", "AXManualAccessibility"] { NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: name)) }
        game.open()
        guard await wait("lobby", upTo: 15, until: { game.step == .lobby && !game.isStaging }) else { return end() }
        for (side, id) in [a, b].enumerated() {
            guard let id else { continue }
            // "kachujin+custom" wears what has been put together in the wardrobe.
            let part = id.split(separator: "+").map(String.init)
            guard let figure = Figure.all.first(where: { $0.id == part[0] }) else { continue }
            var corner = game.setup.corners[side]
            corner.figure = figure.id
            corner.wear(part.count > 1 ? part[1] : figure.outfits[0].id)
            game.setup.corners[side] = corner
            say("\(figure.name) in \(corner.chosenOutfit.name), of \(corner.wardrobe.map(\.name).joined(separator: ", "))")
        }
        await rest(0.15)
        await wait("fighters", until: { !game.isStaging })
        game.setup.seconds = 45
        game.setup.wins = 1
        switch what {
        case "solo": await solo()
        case "together": await together()
        case "arcade": await arcade()
        case "boss": await face(boss ?? .inbox)
        case "training": await training()
        case "ghost": await ghost()
        case "watch": await watch()
        case "host", "join": await online(code)
        default: say("does not know \(what)")
        }
        end()
    }

    private func end() {
        if game.step != .closed { game.close() }
        say(problems == 0 ? "ALL GOOD" : "\(problems) THINGS WRONG")
        if let folder = FightStore.isTrial ? FightStore.ghosts : nil { try? FileManager.default.removeItem(at: folder) }
    }

    /// The pet makes room, and comes back to where it was.
    private func withPet() async {
        let pet = PetController.shared
        expect(PetActions.isVisible, "the pet is there, on desktop \(pet.activeDesktopIndex)")
        let place = pet.characterNode.position
        for round in 1...2 {
            game.open()
            await wait("the pet makes room, \(round)", upTo: 9) { !PetActions.isVisible }
            await wait("lobby", upTo: 15) { game.step == .lobby && !game.isStaging }
            await rest(1.5)
            game.close()
            await wait("the pet is back, \(round)", upTo: 6) { PetActions.isVisible }
            await rest(1.5)
            let now = pet.characterNode.position
            say(String(format: "it stood at %.0f, %.0f and stands at %.0f, %.0f", place.x, place.y, now.x, now.y))
        }
        // Closed again before everything is there.
        for pause in [0.0, 0.05, 0.2, 0.6] {
            game.open()
            await rest(pause)
            game.close()
            await rest(0.1)
        }
        await rest(2)
        expect(PetActions.isVisible, "opening and closing at once leaves the pet there")
        expect(game.step == .closed, "and the game closed")
        game.open()
        await wait("lobby after all that", upTo: 15) { game.step == .lobby && !game.isStaging }
    }

    /// From pressing Fight until the round begins.
    private func getReady(hasReveal: Bool, draws: Int = 1, picture: Bool = false) async {
        if hasReveal {
            await wait("reveal") { game.step == .reveal }
            await rest(0.7)
            if picture { await shoot("2-reveal") }
            let theirs = game.corners[1].apps[1]
            await press("\(theirs.name) · \(theirs.power.name)")
        }
        for who in 0..<draws {
            guard await wait("drawing by \(who + 1)", upTo: 12, until: { game.step == .drawing(who) }) else { return }
            await rest(0.5)
            if who == 0 { expect(await isHit(game.panel, at: CGPoint(x: -150, y: 60)), "a click next to the fighter goes to the drawing and not to what is behind it") }
            await draw(club(at: who == 0 ? -150 : 120))
            await rest(0.15)
            if picture, who == 0 { await shoot("3-drawing") }
            await press("Done")
        }
        await wait("fighting") { game.step == .fighting }
    }

    private func solo() async {
        await press("Computer")
        game.setup.skill = .normal
        await rest(0.9)
        await shoot("1-lobby")
        await press("Fight")
        await getReady(hasReveal: true, picture: true)
        if let match = game.session?.state {
            let slots = match.fighters.map { $0.loadout.slots.count }
            expect(slots == [4, 4], "each side has lost one app: \(slots)")
            expect(match.fighters[0].tool != nil || match.arena.things.contains { if case .drawing = $0.kind { true } else { false } }, "the drawing is there")
        }
        await wait("the bell") { if case .fighting = game.session?.state.phase { true } else { false } }
        let takes = (await isHit(game.overlay?.window, at: CGPoint(x: 0, y: 60)), await isHit(game.panel, at: CGPoint(x: 0, y: 60)))
        expect(!takes.0 && !takes.1, "clicks go through to the desktop while they fight")
        // Every key on its own first.
        let x = game.session?.state.fighters[0].root.z ?? 0
        hold(.right)
        await rest(0.5)
        hold([])
        let moved = (game.session?.state.fighters[0].root.z ?? 0) - x
        expect(abs(moved) > 12, String(format: "walking moves %.0f cm", moved))
        let meter = FrameMeter()
        game.session?.measure = meter
        await fight([Brain(.hard, seed: 21)], upTo: 5) { false }
        await shoot("4-fight")
        await tap(53)
        await wait("pause") { game.step == .paused }
        let still = game.session?.state.ticks
        await rest(0.4)
        expect(still == game.session?.state.ticks, "everything stands still")
        await shoot("5-pause")
        await press("Go On")
        await wait("back in the fight") { game.step == .fighting }
        await rest(0.1)
        expect(still != game.session?.state.ticks, "it goes on")
        await fight([Brain(.hard, seed: 22)], upTo: 60) { if case .over = game.step { true } else { false } }
        say(meter.report())
        guard await wait("result", until: { if case .over = game.step { true } else { false } }) else { return }
        expect(game.memory != nil, "the end can be seen again")
        let mine = GhostStore.shared.mine.habits
        expect(mine.fights == 1, "the ghost has learned from \(mine.fights) fight")
        await rest(1.2)
        await shoot("6-result")
        await press("Again")
        await wait("reveal again") { game.step == .reveal }
        await tap(53)
        await wait("lobby again") { game.step == .lobby && !game.isStaging }
        await rest(0.3)
        await press("Close")
        await wait("closed") { game.step == .closed }
    }

    private func together() async {
        await press("Two Players")
        game.setup.wins = 2
        game.setup.seconds = 45
        await press("Fight")
        await wait("reveal") { game.step == .reveal }
        await rest(0.7)
        await press("\(game.corners[1].apps[2].name) · \(game.corners[1].apps[2].power.name)")
        await rest(0.1)
        await press("\(game.corners[0].apps[0].name) · \(game.corners[0].apps[0].power.name)")
        for round in 1...3 {
            await getReady(hasReveal: false, draws: 2)
            expect(game.session?.state.round == round, "round \(round)")
            // Weaker, so that the rounds are short.
            game.session?.change { for i in 0..<2 { $0.fighters[i].health = 40 } }
            await fight([Brain(.hard, seed: UInt64(round)), Brain(.hard, seed: UInt64(round + 7))], upTo: 40) { game.step != .fighting }
            if case .over = game.step { break }
        }
        guard await wait("result", until: { if case .over = game.step { true } else { false } }) else { return }
        let wins = game.session?.state.wins ?? []
        expect(wins.max() == 2, "the match went \(wins)")
        expect(GhostStore.shared.mine.habits.fights == 0, "nobody's ghost learns from two people")
        await press("Lobby")
        await wait("lobby again") { game.step == .lobby && !game.isStaging }
    }

    private func arcade() async {
        await press("Arcade")
        await press("Draw a weapon")
        expect(!game.setup.hasDrawing, "no drawing")
        await press("Fight")
        var seen: [String] = []
        for stage in 0..<6 {
            guard await wait("stage \(stage + 1)", upTo: 12, until: { game.step == .fighting && game.run?.stage == stage }) else { return }
            seen.append(game.run?.isAtBoss == true ? game.run!.boss.name : game.corners[1].figure)
            await wait("the bell") { if case .fighting = game.session?.state.phase { true } else { false } }
            if game.run?.isAtBoss == true { await shoot("boss") }
            // Decided at once: this is about the way through, not about the fights.
            game.session?.change { $0.bossLives = 0; $0.end(1, by: 0, at: simd_float3(0, 120, 30)) }
            await rest(0.5)
            if stage == 0 { await shoot("knockout") }
            guard await wait("result", until: { if case .over = game.step { true } else { false } }) else { return }
            guard game.step == .over(0) else { expect(false, "won stage \(stage + 1)"); return }
            if stage == 5 { await rest(0.8); await shoot("cleared") }
            await press(stage == 5 ? "Lobby" : stage == 4 ? "Face the Boss" : "Next One")
        }
        expect(Set(seen).count == 6, "met \(seen.joined(separator: ", "))")
        expect(game.records.arcade[game.setup.skill.rawValue] == 6, "remembered as the furthest")
        await wait("lobby again") { game.step == .lobby && !game.isStaging }
    }

    /// One whole fight against a boss.
    private func face(_ boss: Boss) async {
        await press("Arcade")
        await press("Draw a weapon")
        game.meetBoss(boss)
        game.start()
        game.start()
        await wait("fighting", upTo: 12) { game.step == .fighting }
        await wait("the bell") { if case .fighting = game.session?.state.phase { true } else { false } }
        let meter = FrameMeter()
        game.session?.measure = meter
        var n = 0
        let start = CACurrentMediaTime()
        await fight([Brain(.expert, seed: 3)], upTo: 75) {
            if CACurrentMediaTime() - start > Double(n + 1) * 7, n < 4 { n += 1; Task { await shoot("\(boss.rawValue)-\(n)") } }
            if case .over = game.step { return true } else { return false }
        }
        if case .over = game.step {} else { await wait("result", upTo: 20) { if case .over = game.step { true } else { false } } }
        if let match = game.session?.state { say("\(boss.name): \(game.step), health \(match.fighters.map { Int($0.health) }), wins \(match.wins), \(Int(match.timeLeft)) s left") }
        say(meter.report())
        expect({ if case .over = game.step { true } else { false } }(), "it ends")
    }

    private func training() async {
        await press("Training")
        await rest(0.4)
        await shoot("lobby")
        await press("Train")
        await wait("fighting", upTo: 12) { game.step == .fighting }
        await wait("the bell") { if case .fighting = game.session?.state.phase { true } else { false } }
        expect(game.session?.display.seconds == nil, "no clock")
        await fight([Brain(.hard, seed: 5)], upTo: 9) { false }
        let health = game.session?.state.fighters.map { Int($0.health) } ?? []
        say("health after 9 s against somebody who stands there: \(health)")
        await shoot("fight")
        for dummy in ["Guards", "Ducks", "Fights"] {
            await tap(53)
            await wait("pause") { game.step == .paused }
            await press(dummy)
            await press("Go On")
            await wait("back") { game.step == .fighting }
            await fight([Brain(.hard, seed: 6)], upTo: 3) { false }
            expect(game.setup.dummy.name == dummy, "the other one \(dummy.lowercased())")
        }
        expect(game.step == .fighting, "no end")
        await tap(53)
        await wait("pause") { game.step == .paused }
        await press("End This Fight")
        await wait("lobby again") { game.step == .lobby && !game.isStaging }
    }

    private func watch() async {
        await press("Watch")
        game.setup.skill = .hard
        await press("Fight")
        await wait("fighting", upTo: 15) { game.step == .fighting }
        let meter = FrameMeter(), start = CACurrentMediaTime()
        game.session?.measure = meter
        var phase = ""
        await wait("result", upTo: 60) {
            if let match = game.session?.state {
                let now = "\(match.phase) " + match.arena.things.map { "\($0.kind)".prefix(7) }.joined(separator: ",") + " " + match.arena.zones.map { "\($0.kind)" }.joined(separator: ",")
                if now != phase { phase = now; print(String(format: "AT %.1f ", CACurrentMediaTime() - start) + now.prefix(150)) }
            }
            if case .over = game.step { return true } else { return false }
        }
        say(meter.report())
    }

    private func ghost() async {
        await press("Ghost")
        expect(game.ghost == nil, "no ghost yet")
        // Learns from a few quick fights first.
        var habits = Habits()
        if let library = await MotionLibrary.load(), let one = FighterKit(.jackie, library: library), let two = FighterKit(Figure.all[3], library: library) {
            for n in 0..<6 {
                var match = Match([one, two], rules: Match.Rules(wins: 1, width: 620)), watcher = HabitWatcher(habits, side: 0), brains = [Brain(.hard, seed: UInt64(n)), Brain(.normal, seed: UInt64(n + 40))]
                while match.ticks < 60 * 45 {
                    let buttons = [brains[0].buttons(for: 0, in: match), brains[1].buttons(for: 1, in: match)]
                    match.tick(buttons)
                    watcher.watch(match)
                    if case .over = match.phase { break }
                }
                watcher.finish()
                habits = watcher.habits
            }
        }
        GhostStore.shared.learn(habits, as: game.setup.corners[0])
        expect(habits.isReady, "learned from \(habits.fights) fights")
        await rest(0.3)
        game.setup.hasBans = false
        game.setup.hasDrawing = false
        await rest(0.5)
        await shoot("lobby")
        await press("Fight")
        await wait("fighting", upTo: 12) { game.step == .fighting }
        await fight([Brain(.normal, seed: 8)], upTo: 60) { if case .over = game.step { true } else { false } }
        await wait("result") { if case .over = game.step { true } else { false } }
        expect(GhostStore.shared.mine.habits.fights == habits.fights + 1, "it goes on learning")
    }

    private func online(_ code: String) async {
        await press("Friend")
        game.setup.wins = 2
        // The host's time counts.
        game.setup.seconds = what == "host" ? 12 : 99
        await rest(what == "host" ? 0 : 1)
        what == "host" ? game.openRoom(code) : game.joinRoom(code)
        await rest(0.4)
        await shoot("1-room")
        for match in 1...2 {
            guard await wait("reveal", upTo: 25, until: { game.step == .reveal }) else { say("line \(game.line), \(game.problem ?? "no problem")"); return }
            await rest(what == "host" ? 0.8 : 1.6)
            let side = game.side, theirs = game.corners[1 - side].apps[match]
            if match == 1 { await shoot("2-reveal") }
            await press("\(theirs.name) · \(theirs.power.name)")
            // A draw makes it one round longer.
            for round in 1...6 {
                guard await wait("drawing, round \(round)", upTo: 15, until: { game.step == .drawing(side) }) else { return }
                await rest(what == "host" ? 0.4 : 1.1)
                if round != 2 { await draw(club(at: side == 0 ? -150 : 120)); await rest(0.1); await press("Done") } else { await press("No Weapon") }
                await wait("both are ready", upTo: 15) { game.step == .fighting }
                await fight([Brain(.hard, seed: UInt64(round * 10 + side))], upTo: 60) { game.step != .fighting }
                if let state = game.session?.state { say("after round \(round): wins \(state.wins), health \(state.fighters.map(\.health))") }
                if match == 1, round == 1 { await shoot("3-between") }
                if case .over = game.step { break }
            }
            guard await wait("result", until: { if case .over = game.step { true } else { false } }) else { say("\(game.problem ?? "no problem")"); return }
            let state = game.session?.state, checks = game.session?.checks.sorted { $0.key < $1.key }.suffix(2).map { "\($0.key):\(String($0.value, radix: 16))" }.joined(separator: " ") ?? ""
            say("RESULT \(match): \(game.step), wins \(state?.wins ?? []), checks \(checks)")
            expect(game.problem == nil, "in step until the end")
            if match == 1 {
                await rest(what == "host" ? 0.5 : 1.3)
                await press("Again")
            }
        }
        await rest(what == "host" ? 1 : 3)
        if what == "host" { await press("Lobby") }
        await wait("lobby again", upTo: 10) { game.step == .lobby }
        if what == "join" { expect(game.problem != nil, "says why: \(game.problem ?? "")") }
    }
}

/// Counts pictures and notes how far apart they are.
nonisolated final class FrameMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Double] = []
    private var works: [Double] = []
    private var marks: [(time: Double, what: String)] = []
    func note(_ time: Double, work: Double) { lock.withLock { times.append(time); works.append(work) } }
    /// Something new is about to be seen, which may be why the next picture is late.
    func mark(_ what: String) { lock.withLock { marks.append((times.last ?? 0, what)) } }
    func report() -> String {
        let (times, works, marks) = lock.withLock { (self.times, self.works, self.marks) }
        guard times.count > 30 else { return "too few pictures" }
        // A pause is not a late picture.
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 < 0.3 }.sorted(), sorted = works.sorted(), usual = gaps[gaps.count / 2]
        let late = zip(times.dropFirst(), times).filter { $0 - $1 > usual * 1.6 }.map { next, last in
            let before = marks.filter { $0.time > last - 0.25 && $0.time <= next }.map(\.what).joined(separator: " and ")
            return String(format: "%.0f ms at %.1f s", (next - last) * 1000, last - times[0]) + (before.isEmpty ? "" : " after \(before)")
        }.prefix(8).joined(separator: ", ")
        return String(format: "%d pictures, usually %.1f ms apart, %.1f in the worst hundredth, %.1f at worst, %d late; our part %.2f ms, %.2f in the worst hundredth, %.2f at worst", times.count, usual * 1000,
                      gaps[gaps.count * 99 / 100] * 1000, gaps.last! * 1000, gaps.filter { $0 > usual * 1.6 }.count, sorted[sorted.count / 2] * 1000, sorted[sorted.count * 99 / 100] * 1000, sorted.last! * 1000) + "; late: " + late
    }
}
#endif
