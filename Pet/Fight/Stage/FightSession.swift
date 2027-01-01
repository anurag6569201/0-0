import AppKit
import SceneKit
import simd

/// Runs one fight: takes the buttons, moves the match along at sixty steps a second, draws it and makes its noises.
///
/// SceneKit calls it on its own thread for every picture. The main thread only ever changes what is behind `lock`.
final class FightSession: NSObject, SCNSceneRendererDelegate {
    /// Who presses the buttons.
    enum Player {
        /// A set of keys, or both when nobody else uses them.
        case person(keys: Int)
        case computer(Brain)
        case ghost(GhostBrain)
        /// Stands there, and holds down these buttons.
        case dummy(Buttons)
    }

    struct Setup {
        var kits: [FighterKit]
        var outfits: [Outfit]
        /// Bodies that have been made already, which takes a moment.
        var figures: [FighterFigure]?
        var loadouts = [Fighter.Loadout(), Fighter.Loadout()]
        /// Pictures of open windows, for the ones that come down.
        var windows: [CGImage] = []
        var players: [Player]
        var rules: Match.Rules
        var size: CGSize
        var scale: Float
        /// How wide the arena is, in centimetres, when that is not up to the screen.
        var width: Float?
    }

    let display = FightDisplay()
    let stage: FightScene
    private let lock = NSLock()
    private let room = RoomyThread()
    private var match: Match
    private var rememberLeft: Int?
    /// With somebody on another Mac.
    private var duel: Duel?
    private var link: FightLink?
    private var game = 0
    /// What one's own Mac has worked out, to compare with the other one.
    var onCheck: ((Int, UInt64) -> Void)?
    private var checked = 0
    /// The next round has to be called. What is shown runs ahead of what is certain, so this goes by what is certain.
    private var isBetweenRounds = true

    /// Plays against whoever is at the other end of the line. `side` is one's own.
    func play(over link: FightLink, side: Int, game: Int) { lock.withLock { (self.link, self.game) = (link, game); duel = Duel(match, side: side) } }
    /// Calls the first round, on both Macs.
    func beginDuel() { lock.withLock { duel?.begin() } }
    var checks: [Int: UInt64] { lock.withLock { duel?.checks ?? [:] } }
    private var watcher: HabitWatcher?
    /// Learns from whoever plays on the left.
    func learn(from habits: Habits) { lock.withLock { watcher = HabitWatcher(habits, side: 0) } }
    /// What has been learned until now.
    var learned: Habits? { lock.withLock { watcher?.finish(); return watcher?.habits } }
    private var players: [Player]
    private let input: FightInput
    private let isAlone: Bool
    private var before: [FighterPicture]
    private var now: [FighterPicture]
    private var arenaBefore: Arena
    private var night: CGFloat = 0
    private var focus: CGFloat = 0
    private var isFocused = false
    private var gazes = [HeadTurn(), HeadTurn()]
    /// The same for when somebody chooses an app.
    var onFocus: ((Double) -> Void)?
    /// Called when the light changes, with how dark it is from 0 to 1.
    var onNight: ((Double) -> Void)?
    private var lastTime: TimeInterval = 0
    private var owed: Double = 0
    private var sinceDisplay = 0.0
    private var paused = false
    private var memory = FightMemory()
    /// What has been heard in this step.
    private var cues: [FightSounds.Cue] = []
    private var bursts: [Spray.Burst] = []
    /// The last seconds, for looking at the end again.
    private(set) var ending: FightMemory?
    /// The end of the fight, or as much of it as there is when pictures came late.
    var lastMoments: FightMemory? { ending ?? (rememberLeft == nil ? nil : memory) }
    private static let remembers = 60 * 3
    var onOver: ((Int) -> Void)?
    /// Somebody is thrown against an edge. Says whether the real desktops can move. A moment later the edge breaks.
    var onStrain: ((Float) -> Bool)?
    var onBreak: ((Float) -> Void)?

    init?(_ setup: Setup, input: FightInput) {
        let figures = setup.figures ?? zip(setup.kits, setup.outfits).compactMap { FighterFigure($0.figure, outfit: $1) }
        guard figures.count == 2 else { return nil }
        var rules = setup.rules
        rules.width = setup.width ?? Float(setup.size.width) / setup.scale
        match = Match(setup.kits, loadouts: setup.loadouts, rules: rules)
        players = setup.players
        self.input = input
        isAlone = setup.players.filter { if case .person = $0 { true } else { false } }.count < 2
        stage = FightScene(figures, loadouts: setup.loadouts, size: setup.size, scale: setup.scale)
        stage.arena.windows = setup.windows
        arenaBefore = match.arena
        before = match.fighters.map { [shift = match.shift] in FighterPicture($0, shift: shift) }
        now = before
        super.init()
        for (index, kit) in setup.kits.enumerated() {
            display.sides[index].name = kit.figure.name
            display.sides[index].style = kit.style.title
            display.sides[index].apps = setup.loadouts[index].slots.map { FightDisplay.App(slot: $0) }
            display.sides[index].power = setup.loadouts[index].power
        }
        memory.figures = setup.kits.map(\.figure)
        memory.outfits = setup.outfits
        memory.loadouts = setup.loadouts
        display.winsNeeded = rules.wins
        display.seconds = rules.seconds.map { Int($0) }
        display.isTraining = rules.isTraining
        FightSounds.shared.prepare()
    }

    /// Takes over the bodies. Until then they can still be seen somewhere else.
    func enter() {
        stage.enter()
        stage.show(now)
    }

    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue; lastTime = 0 } }
    }

    /// The match as it stands.
    var state: Match { lock.withLock { match } }
    /// Changes something between two steps.
    func change(_ body: (inout Match) -> Void) { lock.withLock { body(&match) } }
    func setPlayer(_ index: Int, _ player: Player) { lock.withLock { players[index] = player } }

    // MARK: Every picture

    #if DEBUG
    var measure: FrameMeter?
    /// Everything that could be heard, for a film of the whole fight.
    var heard: [ClipSound.Heard]?
    #endif

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        #if DEBUG
        let began = CACurrentMediaTime()
        defer { measure?.note(time, work: CACurrentMediaTime() - began) }
        #endif
        let passed = lastTime == 0 ? 0 : min(time - lastTime, 0.1)
        lastTime = time
        guard !paused else { return }
        let step = Double(Match.step)
        // On a display that keeps pace with the fight, every picture is one step and nothing has to be smoothed.
        if abs(passed - step) < 0.0025 { owed = step } else { owed += passed }
        while owed >= step - 1e-6 {
            owed -= step
            advance()
        }
        let share = Float(owed / step)
        let flow = CGFloat(passed) * CGFloat(match.pace)
        let part = share < 0.01 ? 1 : share
        showFocus(CGFloat(passed))
        stage.arena.seconds += passed
        var pictures = share < 0.01 ? now : zip(before, now).map { $0.mixed(with: $1, share) }
        for i in pictures.indices {
            let ring = match.arena.rings.last { $0.by == i && ($0.isChoosing || $0.taken != nil && $0.flying ?? 0 < Ring.reach) }
            gazes[i].apply(to: &pictures[i], rig: match.fighters[i].kit.rig, anatomy: match.fighters[i].kit.library.anatomy, spot: ring.flatMap { $0.place($0.taken ?? $0.cursor)?.place }, deltaTime: Float(passed))
        }
        let shown = stage.show(pictures, holding: SolidStage.held(match.arena, before: arenaBefore, share: part), deltaTime: Float(flow))
        stage.arena.show(match.arena, before: arenaBefore, share: part, fighters: match.fighters, shown: shown, deltaTime: flow)
        stage.edge.show(match.arena, shift: lastArenaShift(part), seconds: Float(passed), flow: Float(flow))
        stage.effects.update(deltaTime: flow)
        stage.tremble(passed)
        stage.spray.update(deltaTime: Float(flow))
        showNight(CGFloat(passed))
        sinceDisplay += passed
        if sinceDisplay > 1.0 / 32 { publish() }
    }

    private func advanceDuel(_ link: FightLink) {
        guard duel != nil else { return }
        let heard = link.takeButtons(of: game), own = input.buttons(for: 0, isAlone: true)
        before = now
        arenaBefore = match.arena
        let (result, check) = room.run {
            for one in heard { duel!.hear(one.tick, one.buttons, lead: one.lead) }
            let result = duel!.step(own)
            if duel!.isWaiting {
                // Nothing counts until the round is called, so they only sway here.
                if !isBetweenRounds { match = duel!.now }
                match.tick([[], []])
            } else { match = duel!.now }
            isBetweenRounds = duel!.isWaiting
            now = match.fighters.map { [shift = match.shift] in FighterPicture($0, shift: shift) }
            return (result, duel!.checks.max { $0.key < $1.key })
        }
        if let send = result.send { link.send(send.tick, send.buttons, lead: send.lead, game: game) }
        for event in result.events { react(to: event) }
        remember(result.events)
        if let (tick, sum) = check, tick > checked {
            checked = tick
            DispatchQueue.main.async { [weak self] in self?.onCheck?(tick, sum) }
        }
    }

    private func advance() {
        if let link { advanceDuel(link); return }
        before = now
        arenaBefore = match.arena
        room.run {
            let buttons = [press(0), press(1)]
            match.tick(buttons)
            watcher?.watch(match)
            now = match.fighters.map { [shift = match.shift] in FighterPicture($0, shift: shift) }
        }
        for event in match.events { react(to: event) }
        remember(match.events)
    }

    /// The buttons one side holds down in this step.
    private func press(_ i: Int) -> Buttons {
        switch players[i] {
        case .person(let keys): return input.buttons(for: keys, isAlone: isAlone)
        case .dummy(let held): return held
        case .ghost(var brain):
            defer { players[i] = .ghost(brain) }
            return brain.buttons(for: i, in: match)
        case .computer(var brain):
            defer { players[i] = .computer(brain) }
            return brain.buttons(for: i, in: match)
        }
    }

    /// Keeps three seconds, and after the deciding blow as long as it takes to fall.
    private func remember(_ events: [FightEvent]) {
        defer { cues.removeAll(keepingCapacity: true); bursts.removeAll(keepingCapacity: true) }
        let frame = FightMemory.Frame(fighters: now, arena: match.arena, pace: match.pace, sounds: cues, bursts: bursts)
        let isDecided = events.contains { event in
            // By a knockout, or because the time was up.
            switch event.kind {
            case .knockout, .call(.timeUp): true
            default: false
            }
        }
        if isDecided, match.wins.contains(where: { $0 >= match.rules.wins }) {
            memory.knockout = memory.frames.count
            memory.winner = match.wins[0] >= match.rules.wins ? 0 : 1
            rememberLeft = 60 * 7 / 2
        }
        if let left = rememberLeft {
            guard left > 0 else { return }
            rememberLeft = left - 1
            memory.frames.append(frame)
            if left == 1 { ending = memory }
            return
        }
        memory.frames.append(frame)
        if memory.frames.count > Self.remembers { memory.frames.removeFirst(memory.frames.count - Self.remembers) }
    }

    private func showNight(_ passed: CGFloat) {
        let wish: CGFloat = match.arena.night.map { $0.left > 0.4 ? 1 : 0 } ?? 0
        guard abs(wish - night) > 0.002 else { return }
        night += (wish - night) * (1 - exp(-passed / 0.14))
        if abs(wish - night) < 0.004 { night = wish }
        stage.lighting.darken(night)
        let dark = Double(night)
        DispatchQueue.main.async { [weak self] in self?.onNight?(dark) }
    }

    /// How far the old desktop is out of the picture, part of the way from one step to the next.
    private func lastArenaShift(_ share: Float) -> Float {
        func shift(_ arena: Arena) -> Float { arena.breach.map { $0.way * $0.pan * match.rules.width } ?? 0 }
        let last = shift(arenaBefore), now = shift(match.arena)
        // In the step in which everything is measured from the new desktop, nothing moves.
        return abs(last) > abs(now) ? now : last + (now - last) * share
    }

    /// Takes the light off the desktop while somebody chooses, so that the apps stand out.
    private func showFocus(_ passed: CGFloat) {
        let wish: CGFloat = match.arena.rings.contains(where: \.isChoosing) || match.arena.breach?.isTense == true ? 1 : 0
        if wish > 0, !isFocused { play(.boom, volume: 0.4) }
        if wish == 0, isFocused, match.arena.breach == nil { play(.hardSwing, volume: 0.7) }
        isFocused = wish > 0
        guard wish != focus else { return }
        focus += (wish - focus) * (1 - exp(-passed / 0.09))
        if abs(wish - focus) < 0.01 { focus = wish }
        stage.arena.focus = Float(focus)
        FightSounds.shared.muffle(Float(focus))
        let much = Double(focus)
        DispatchQueue.main.async { [weak self] in self?.onFocus?(much) }
    }

    /// What the matter is with a fighter, in words.
    nonisolated private static func conditions(_ fighter: Fighter) -> [String] {
        let status = fighter.status
        var all: [String] = []
        if status.frozen > 0 { all.append("Not responding") }
        if status.trapped > 0 { all.append("In a meeting") }
        if status.building > 0 { all.append("Building \(Int((1 - status.building / 2.2) * 100))%") }
        if status.built > 0 { all.append("Build finished") }
        if status.sudo > 0 { all.append("sudo") }
        if status.healing > 0 { all.append("Restoring") }
        if status.muted > 0 { all.append("Muted \(Int(status.muted.rounded(.up)))") }
        if status.loaded > 0 { all.append("Out of memory") }
        if status.isStuck { all.append("Stuck") }
        return all
    }

    /// Hands the numbers over to the main thread.
    private func publish() {
        let elapsed = sinceDisplay
        sinceDisplay = 0
        let health = match.fighters.map { Double($0.health) / 100 }, energy = match.fighters.map { Double($0.energy) / 100 }, wins = match.wins
        let combo = match.combo, damage = match.comboDamage.map { Int($0.rounded()) }, seconds = match.rules.seconds == nil ? nil : Int(match.timeLeft.rounded(.up))
        let conditions = match.fighters.map(Self.conditions), holding = match.fighters.map { $0.tool != nil }, quits = match.fighters.map(\.canForceQuit)
        let ready = match.fighters.map { one in zip(one.waits, one.loadout.slots).map { 1 - Double($0 / $1.power.wait) } }
        DispatchQueue.main.async { [display] in
            display.update(health: health, energy: energy, wins: wins, combo: combo, comboDamage: damage, seconds: seconds, elapsed: elapsed)
            for i in 0..<2 {
                if display.sides[i].conditions != conditions[i] { display.sides[i].conditions = conditions[i] }
                if display.sides[i].isHolding != holding[i] { display.sides[i].isHolding = holding[i] }
                if display.sides[i].canForceQuit != quits[i] { display.sides[i].canForceQuit = quits[i] }
                for (n, share) in ready[i].enumerated() where display.sides[i].apps.indices.contains(n) && abs(display.sides[i].apps[n].ready - share) > 0.004 { display.sides[i].apps[n].ready = share }
            }
        }
    }

    // MARK: What can be heard and seen

    /// Plays it now, and remembers it for the clip.
    private func play(_ sound: FightSounds.Sound, volume: Float, at place: Float = 0) {
        let cue = FightSounds.Cue(sound: sound, volume: volume, place: place)
        FightSounds.shared.play(cue)
        cues.append(cue)
        #if DEBUG
        heard?.append(ClipSound.Heard(cue: cue, time: lastTime))
        #endif
    }

    private func react(to event: FightEvent) {
        #if DEBUG
        switch event.kind {
        case .whoosh, .step, .knock: break
        default: measure?.mark("\(event.kind)".replacingOccurrences(of: "Pet.", with: "").prefix(40).description)
        }
        #endif
        let side = event.place.x / max(match.rules.width / 2, 1), spot = stage.point(event.place)
        switch event.kind {
        case .whoosh(let force): play(force > 1.2 ? .hardSwing : .swing, volume: 0.9, at: side)
        case .hit(let zone, let force, let isLeg, let isCounter):
            let burst = Spray.Burst(place: event.place, way: event.way, force: force, isHead: zone == .head, tiredness: 1 - match.fighters[1 - event.who].health / 100)
            stage.spray.burst(burst)
            bursts.append(burst)
            play(isLeg ? (force > 1.4 ? .hardKick : .kick) : force < 0.7 ? .lightPunch : force > 1.3 ? .hardPunch : .punch, volume: 1, at: side)
            if isCounter { note("Counter", event.who) }
        case .blocked(let force, _): play(force > 1.2 ? .hardGuarded : .guarded, volume: 1, at: side)
        case .step(let force): play(.step, volume: 0.35 + 0.65 * force, at: side)
        case .bodyFall(let speed):
            guard speed > 150 else { return }
            play(.bodyFall, volume: min(speed / 420, 1), at: side)
            stage.effects.dust(at: CGPoint(x: spot.x, y: 0), strength: CGFloat(min(speed / 520, 0.9)))
        case .wall(let speed):
            play(.hardGuarded, volume: min(speed / 260, 1), at: side)
            note("Cornered", 1 - event.who)
        case .knockout: play(.boom, volume: 0.8, at: side)
        case .takes: play(.wood, volume: 0.5, at: side)
        case .edgeCracks:
            play(.glass, volume: 0.5, at: side)
            play(.hardGuarded, volume: 0.6, at: side)
            stage.edge.crumble(side < 0 ? -1 : 1, 7)
        case .edgeHit:
            play(.hardKick, volume: 1, at: side)
            play(.bodyFall, volume: 1, at: side)
            play(.glass, volume: 0.6, at: side)
            stage.quake()
            stage.edge.crumble(side < 0 ? -1 : 1, 16)
            let way: Float = side < 0 ? -1 : 1
            stage.edge.isReal = false
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stage.edge.isMadeUp, self.onStrain?(way) == true else { return }
                self.lock.withLock { self.stage.edge.isReal = true }
            }
        case .edgeBreaks:
            for _ in 0..<3 { play(.glass, volume: 1, at: side) }
            play(.boom, volume: 1, at: side)
            play(.whoosh, volume: 1, at: 0)
            stage.quake()
            stage.edge.burst(side < 0 ? -1 : 1)
            let way: Float = side < 0 ? -1 : 1
            if stage.edge.isReal { DispatchQueue.main.async { [weak self] in self?.onBreak?(way) } }
        case .stomp:
            // The heel, the weight behind it, and the floor underneath.
            play(.step, volume: 1, at: side)
            play(.bodyFall, volume: 1, at: side)
            play(.boom, volume: 1, at: side)
            stage.quake()
        case .throwsThing: play(.hardSwing, volume: 0.9, at: side)
        case .knock(let speed): play(.wood, volume: min(speed / 420, 1), at: side)
        case .cracks: play(.glass, volume: 0.22, at: side)
        case .breaks(let thing):
            play(.glass, volume: 0.55, at: side)
            stage.arena.shatter(thing)
        case .appPower(let power):
            note(power.name, event.who)
            if power == .bass {
                play(.boom, volume: 1, at: side)
                for n in -3...3 { stage.effects.dust(at: CGPoint(x: spot.x + CGFloat(n) * 70, y: 0), strength: 0.5) }
            }
            if power == .flash { DispatchQueue.main.async { [display] in display.flashes += 1 } }
        case .macPower(let power): note(power.name, event.who)
        case .forceQuit:
            let name = match.fighters[1 - event.who].kit.figure.name
            DispatchQueue.main.async { [display] in display.showForceQuit(of: name) }
        case .lands(let kind, _):
            play(kind == .meeting ? .wood : .boom, volume: kind == .meeting ? 0.9 : 0.8, at: side)
            if kind == .window {
                play(.glass, volume: 1, at: side)
                stage.arena.windowLands(near: event.place.x)
            } else { stage.effects.dust(at: CGPoint(x: spot.x, y: 0), strength: 0.8) }
        case .flaps(let force):
            play(.page, volume: 0.35 + force * 0.6, at: side)
            stage.effects.dust(at: CGPoint(x: spot.x, y: 0), strength: CGFloat(force) * 0.35)
        case .call(let call): say(call)
        }
    }

    private func note(_ text: String, _ who: Int) { DispatchQueue.main.async { [display] in display.note(text, for: who) } }

    private func say(_ call: FightEvent.Call) {
        let names = match.fighters.map(\.kit.figure.name)
        let (text, time): (String, Double)
        switch call {
        case .round(let number):
            let isLast = match.rules.wins > 1 && match.wins.allSatisfy { $0 == match.rules.wins - 1 }
            (text, time) = (isLast ? "Final Round" : "Round \(number)", 1.1)
            if let voice = isLast ? .finalRound : FightSounds.Sound.round(number) { play(voice, volume: 0.8) }
        case .fight:
            (text, time) = ("Fight", 0.7)
            play(.fight, volume: 0.85)
            play(.bell, volume: 0.45)
        case .knockout: (text, time) = ("K.O.", 1.7)
        case .timeUp:
            (text, time) = ("Time", 1.7)
            play(.bell, volume: 0.6)
            play(.time, volume: 0.8)
        case .draw:
            (text, time) = ("Draw", 1.7)
            play(.draw, volume: 0.8)
        case .wins(let who): (text, time) = ("\(names[who]) wins", 1.8)
        case .takesMatch(let who):
            (text, time) = ("\(names[who]) wins", 2.6)
            play(.winner, volume: 0.8)
            DispatchQueue.main.async { [weak self] in self?.onOver?(who) }
        }
        DispatchQueue.main.async { [display] in display.say(text, for: time) }
    }
}
