import AppKit
import Observation
import simd
import SwiftUI

/// Runs Dock Fight, from the lobby to the result. There is only ever one.
@Observable
final class FightGame {
    static let shared = FightGame()

    enum Step: Equatable {
        case closed, loading, lobby
        /// Both line-ups face to face, and everyone takes one away from the other.
        case reveal
        /// This side draws.
        case drawing(Int)
        /// The friend at the other end is not ready yet.
        case waiting
        case fighting, paused
        /// Somebody has won the match.
        case over(Int)
    }

    /// The way through the arcade.
    struct Run: Equatable {
        var opponents: [String]
        var boss: Boss
        var stage = 0
        var isAtBoss: Bool { stage >= opponents.count }
        var count: Int { opponents.count + 1 }
    }

    fileprivate(set) var step = Step.closed
    var setup: FightSetup { didSet { if setup != oldValue, step == .lobby { changed(from: oldValue) } } }
    private(set) var records = FightRecords.load()
    private(set) var run: Run?
    /// Apps that have been taken away, by side.
    private(set) var bans: [Int?] = [nil, nil]
    /// What can be chosen from.
    fileprivate(set) var apps: [AppSlot] = []
    /// Why something did not work.
    var problem: String?
    private(set) var isStaging = false
    /// The last seconds of the last fight, for looking at them again.
    private(set) var memory: FightMemory?

    @ObservationIgnored private(set) var overlay: FightOverlay?
    @ObservationIgnored private(set) var panel: FightWindow?
    @ObservationIgnored private(set) var session: FightSession?
    @ObservationIgnored private(set) var controls: FightControls?
    @ObservationIgnored private var library: MotionLibrary?
    @ObservationIgnored private var kits: [String: FighterKit] = [:]
    @ObservationIgnored private var figures: [String: FighterFigure] = [:]
    @ObservationIgnored private var staging: Task<Void, Never>?
    /// A fight on its way. Until it is there, nothing else may get on to the stage and nothing else can be started.
    @ObservationIgnored private var beginning: (id: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var begun = 0
    /// Who stood on the right before the arcade put others there.
    @ObservationIgnored private var usualOpponent: FightSetup.Corner?
    @ObservationIgnored private var drawings: [Drawing?] = [nil, nil]
    @ObservationIgnored private var hidPet = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var dice = Dice(seed: UInt64(Date().timeIntervalSince1970))
    @ObservationIgnored private(set) var screen = NSScreen.main ?? NSScreen.screens[0]

    /// Leaves the keyboard and the mouse to whatever else is going on.
    @ObservationIgnored var isQuiet = false

    private init() { setup = FightSetup.last() }

    // MARK: Opening and closing

    /// Whether the files the fight needs are there.
    static var isInstalled: Bool { Figure.jackie.isInstalled }

    func open() {
        guard step == .closed else {
            NSApp.activate(ignoringOtherApps: true)
            (panel?.isVisible == true ? panel : overlay?.window)?.makeKeyAndOrderFront(nil)
            return
        }
        screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        apps = AppIcons.inDock()
        setup = FightSetup.last()
        let overlay = FightOverlay(on: screen), panel = FightWindow(covering: screen, above: 2), controls = FightControls(maps: FightKeyStore.maps)
        overlay.dim(to: 0.42)
        let menus = NSHostingView(rootView: FightMenus(game: self, top: screen.frame.maxY - screen.visibleFrame.maxY, bottom: screen.visibleFrame.minY - screen.frame.minY))
        menus.frame = CGRect(origin: .zero, size: screen.frame.size)
        panel.contentView = menus
        controls.onPause = { [weak self] in self?.escape() }
        controls.start()
        (self.overlay, self.panel, self.controls) = (overlay, panel, controls)
        step = .loading
        overlay.appear()
        // Said out loud, or clicks where nothing is drawn would go to whatever is behind.
        panel.ignoresMouseEvents = isQuiet
        if isQuiet { panel.orderFrontRegardless() } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.pause() } },
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.close() } },
        ]
        makeRoom()
        opening = Task {
            await load()
            guard !Task.isCancelled, step == .loading else { return }
            guard library != nil, !kits.isEmpty else {
                close()
                Self.explainMissingFiles()
                return
            }
            await stage()
            guard !Task.isCancelled, step == .loading else { return }
            step = .lobby
        }
    }

    /// Sends the pet away. While it is kicking or still dropping in it takes no orders, so this tries again until it is gone.
    private func makeRoom() {
        guard step != .closed, PetActions.isVisible else { return }
        if !PetController.shared.isKicking { PetActions.summonPet() }
        if !PetActions.isVisible { hidPet = true; return }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            makeRoom()
        }
    }

    private func load() async {
        guard library == nil else { return }
        let (library, kits) = await Task.detached(priority: .userInitiated) { () -> (MotionLibrary?, [String: FighterKit]) in
            guard let library = await MotionLibrary.load() else { return (nil, [:]) }
            return (library, await withTaskGroup(of: (String, FighterKit?).self) { group in
                for figure in Figure.all where figure.isInstalled { group.addTask { (figure.id, FighterKit(figure, library: library)) } }
                var all: [String: FighterKit] = [:]
                for await (id, kit) in group { all[id] = kit }
                return all
            })
        }.value
        (self.library, self.kits) = (library, kits)
        // Measures the bodies while somebody is still choosing one.
        Task.detached(priority: .utility) { for kit in kits.values { _ = Flesh.of(kit.figure, kit.rig) } }
    }

    func close() {
        guard step != .closed else { return }
        hangUp()
        cancelStart()
        opening?.cancel()
        staging?.cancel()
        if step == .lobby { setup.keep() }
        step = .closed
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        controls?.stop()
        session?.isPaused = true
        overlay?.close()
        panel?.orderOut(nil)
        panel?.close()
        (overlay, panel, session, controls, run) = (nil, nil, nil, nil, nil)
        if let usualOpponent { setup.corners[1] = usualOpponent; setup.keep() }
        usualOpponent = nil
        figures = [:]
        if hidPet {
            hidPet = false
            if !PetActions.isVisible { PetActions.summonPet() }
        }
    }

    /// Escape does what makes sense right now.
    func escape() {
        switch step {
        case .fighting: pause()
        case .paused: resume()
        case .lobby, .loading: close()
        case .reveal: backToLobby()
        case .drawing(let who): finishDrawing(Drawing(), by: who)
        case .waiting: hangUp(); backToLobby()
        case .over: backToLobby()
        case .closed: break
        }
    }

    private static func explainMissingFiles() {
        let alert = NSAlert()
        alert.messageText = "The fighters aren’t here"
        alert.informativeText = "Dock Fight needs the character and animation files in Pet/Assets.scnassets. They come from Mixamo and are not part of the repository. The README says which ones are needed."
        NSApp.activate()
        alert.runModal()
    }

    // MARK: The stage

    private func changed(from old: FightSetup) {
        guard beginning == nil else { return }
        setup.keep()
        let isSame = zip(setup.corners, old.corners).allSatisfy { $0.figure == $1.figure && $0.outfit == $1.outfit && $0.own == $1.own }
        guard !isSame else { return }
        staging?.cancel()
        staging = Task {
            // Waits for a moment, in case somebody is only looking through the list.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            await stage()
        }
    }

    /// Puts both of them on the Dock, waiting.
    private func stage() async {
        isStaging = true
        defer { isStaging = false }
        let corners = corners
        guard let bodies = await bodies(corners), !Task.isCancelled, beginning == nil, mayStage,
              let session = make(corners, bodies, players: [.dummy([]), .dummy([])], rules: Match.Rules(seconds: nil), loadouts: corners.map(\.loadout)) else { return }
        session.change { $0.wait() }
        await overlay?.prepare(session)
        guard !Task.isCancelled, beginning == nil, mayStage else { return }
        present(session)
    }

    /// Whether the two on stage only wait for what comes.
    private var mayStage: Bool { [.lobby, .loading, .reveal].contains(step) }

    private func bodies(_ corners: [FightSetup.Corner]) async -> [FighterFigure]? {
        var result: [FighterFigure] = []
        for (side, corner) in corners.enumerated() {
            let key = Self.key(side, corner)
            if let known = figures[key] { result.append(known); continue }
            let figure = corner.chosenFigure, outfit = corner.chosenOutfit
            guard let body = await Task.detached(priority: .userInitiated, operation: { FighterFigure(figure, outfit: outfit) }).value else { return nil }
            // Only the ones that were seen last are kept.
            if figures.count > 8 { figures = figures.filter { entry in corners.enumerated().contains { Self.key($0, $1) == entry.key } } }
            figures[key] = body
            result.append(body)
        }
        return result
    }

    private static func key(_ side: Int, _ corner: FightSetup.Corner) -> String { "\(side) \(corner.figure) \(corner.outfit) \(corner.own.map { "\($0)" } ?? "")" }

    private func make(_ corners: [FightSetup.Corner], _ bodies: [FighterFigure], players: [FightSession.Player], rules: Match.Rules, loadouts: [Fighter.Loadout]) -> FightSession? {
        let kits = corners.compactMap { self.kits[$0.figure] }
        guard kits.count == 2, let controls else { return nil }
        let size = screen.frame.size
        return FightSession(FightSession.Setup(
            kits: kits, outfits: corners.map(\.chosenOutfit), figures: bodies, loadouts: loadouts, windows: windows, players: players, rules: rules, size: size, scale: Self.scale(for: size),
            width: friend.map { min($0.rules.width, ownWidth) }
        ), input: controls.input)
    }

    /// Pictures of open windows, for the ones that come down. They are gone as soon as the fight is over.
    @ObservationIgnored private var windows: [CGImage] = []

    /// Points per centimetre: big enough to see every move, small enough for two to have room.
    static func scale(for size: CGSize) -> Float { Float(min(max(size.height / 400, 1.9), 2.9)) }

    private func present(_ session: FightSession) {
        self.session?.isPaused = true
        self.session = session
        overlay?.show(session)
    }

    // MARK: From the lobby into the fight

    /// Who sits on the right, in words.
    var opponentTitle: String {
        switch setup.mode {
        case .together: "Player 2"
        case .training: "Sparring"
        case .ghost: "Ghost"
        case .online: "Your friend"
        default: "Computer"
        }
    }

    private func launch(_ work: @escaping () async -> Void) {
        cancelStart()
        staging?.cancel()
        begun += 1
        beginning = (begun, Task { [id = begun] in
            await work()
            if beginning?.id == id { beginning = nil }
        })
    }

    private func cancelStart() {
        beginning?.task.cancel()
        beginning = nil
    }

    func start() {
        guard step == .lobby || isOver, !isStaging, beginning == nil else { return }
        setup.keep()
        bans = [nil, nil]
        switch setup.mode {
        case .arcade:
            if run == nil {
                let others = Figure.all.filter { $0.isInstalled && $0.id != setup.corners[0].figure }.map(\.id).shuffled()
                run = Run(opponents: others, boss: Boss.available(weekday: Calendar.current.component(.weekday, from: Date())).filter { $0 != .monday }.randomElement() ?? .update)
                if Calendar.current.component(.weekday, from: Date()) == 2 { run?.boss = .monday }
            }
            if usualOpponent == nil { usualOpponent = setup.corners[1] }
            launch { await self.nextInArcade() }
        case .training: launch { await self.begin() }
        case .online: if line == .closed { openRoom() }
        default:
            if setup.hasApps, setup.hasBans { step = .reveal } else { launch { await self.begin() } }
        }
    }

    /// Whose ghost to fight.
    var ghostID: UUID? { didSet { if let ghost { take(ghost) } } }
    var ghost: Ghost? {
        let store = GhostStore.shared
        return store.others.first { $0.id == ghostID } ?? (store.mine.habits.isReady ? store.mine : nil)
    }

    /// The ghost brings its own character and apps.
    func take(_ ghost: Ghost) {
        let figure = Figure.all.first { $0.id == ghost.figure && $0.isInstalled } ?? .ninja
        setup.corners[1] = FightSetup.Corner(figure: figure.id, outfit: (figure.outfits.first { $0.id == ghost.outfit } ?? figure.outfits[0]).id, apps: ghost.apps.count == 5 ? ghost.apps : setup.corners[1].apps, power: ghost.power)
    }

    // MARK: With a friend

    private(set) var line = FightLink.State.closed
    private(set) var code = ""
    private(set) var friend: FightLink.Hello?
    private(set) var friendBan: (Int?)?
    private var isHost = true
    @ObservationIgnored private var link: FightLink?
    @ObservationIgnored private var friendDrawings: [Int: Drawing?] = [:]
    @ObservationIgnored private var friendChecks: [Int: UInt64] = [:]
    @ObservationIgnored private var wantsAgain = (me: false, friend: false)
    /// Counts the matches against this friend, the same on both Macs.
    @ObservationIgnored private var game = 0
    private var isOnline: Bool { setup.mode == .online }

    /// Which side is one's own. Whoever opened the room is on the left.
    var side: Int { isOnline && !isHost ? 1 : 0 }
    /// The two that fight, from left to right.
    var corners: [FightSetup.Corner] {
        guard isOnline, let friend else { return setup.corners }
        return isHost ? [setup.corners[0], friend.corner] : [friend.corner, setup.corners[0]]
    }
    /// What was agreed on. The one who opened the room decides.
    private var terms: (rules: Match.Rules, hasApps: Bool, hasBans: Bool) {
        if isOnline, !isHost, let friend { return (friend.rules, friend.hasApps, friend.hasBans) }
        var rules = setup.rules
        rules.hasDrawing = setup.hasDrawing && setup.mode != .training
        return (rules, setup.hasApps, setup.hasBans)
    }
    private var ownWidth: Float { Float(screen.frame.width) / Self.scale(for: screen.frame.size) }

    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] ?? "") (\(info["CFBundleVersion"] ?? ""))"
    }

    func openRoom(_ code: String = FightLink.newCode()) {
        hangUp()
        (isHost, self.code) = (true, code)
        connect { [code] in $0.host(code) }
    }

    func joinRoom(_ code: String) {
        let code = code.uppercased().filter { $0.isLetter || $0.isNumber }
        guard code.count == 5 else { problem = "A room code has five characters."; return }
        hangUp()
        (isHost, self.code) = (false, code)
        connect { $0.join(code) }
    }

    /// What this Mac makes of a few short fights.
    @ObservationIgnored private var probe: Task<UInt64, Never>?

    private func connect(_ start: (FightLink) -> Void) {
        let link = FightLink()
        problem = nil
        if probe == nil {
            let kits = Figure.all.compactMap { self.kits[$0.id] }
            probe = Task { await RoomyThread.result { Match.probe(kits) } }
        }
        link.onState = { [weak self, weak link] state in if let self, self.link === link { self.heard(state) } }
        link.onWord = { [weak self, weak link] word in if let self, self.link === link { self.heard(word) } }
        self.link = link
        start(link)
    }

    func hangUp() {
        link?.close()
        link = nil
        (line, friend, friendBan) = (.closed, nil, nil)
        friendDrawings = [:]
        friendChecks = [:]
        wantsAgain = (false, false)
        game = 0
    }

    private func heard(_ state: FightLink.State) {
        line = state
        switch state {
        case .connected:
            setup.keep()
            let terms = terms, link = link
            var rules = terms.rules
            rules.width = ownWidth
            Task {
                guard let probe = await probe?.value, link === self.link else { return }
                link?.say(.hello(FightLink.Hello(version: Self.version, probe: probe, corner: setup.corners[0], rules: rules, hasApps: terms.hasApps, hasBans: terms.hasBans)))
            }
        case .failed(let reason): lostFriend(reason)
        default: break
        }
    }

    private func lostFriend(_ reason: String) {
        let wasInside = step != .lobby && step != .closed
        hangUp()
        problem = reason
        if wasInside { backToLobby() }
    }

    private func heard(_ word: FightLink.Word) {
        switch word {
        case .hello(let hello):
            guard friend == nil, step == .lobby else { return }
            guard hello.version == Self.version else { lostFriend("Both of you need the same version of Pet."); return }
            Task {
                guard let probe = await probe?.value, friend == nil, step == .lobby else { return }
                guard hello.probe == probe else { lostFriend("Your Macs would not see the same fight. Both need the same version of Pet with the same animation files."); return }
                meet(hello)
            }
        case .ban(let index):
            guard friendBan == nil else { return }
            friendBan = .some(index)
            if step == .reveal || step == .waiting { finishOnlineReveal() }
        case .drawing(let round, let drawing):
            guard drawing?.isFair != false else { lostFriend("Your friend’s drawing could not be read."); return }
            friendDrawings[round] = .some(drawing)
            callTogether()
        case .check(let number, let tick, let sum):
            guard number == game else { return }
            friendChecks[tick] = sum
            compare()
        case .again:
            wantsAgain.friend = true
            againTogether()
        case .bye: lostFriend("Your friend has left.")
        }
    }

    private func meet(_ hello: FightLink.Hello) {
        var hello = hello
        // Takes nothing for granted that comes over the line.
        guard kits[hello.corner.figure] != nil, hello.corner.apps.count <= 5, (1...3).contains(hello.rules.wins), (300...4000).contains(hello.rules.width) else { lostFriend("Your friend’s choice could not be read."); return }
        hello.rules.boss = nil
        hello.rules.isTraining = false
        friend = hello
        staging?.cancel()
        staging = Task { await stage() }
        startOnline()
    }

    private func startOnline() {
        game += 1
        bans = [nil, nil]
        friendBan = nil
        ownBan = nil
        friendDrawings = [:]
        friendChecks = [:]
        wantsAgain = (false, false)
        if terms.hasApps, terms.hasBans { show(.reveal) } else { launch { await self.begin() } }
    }

    @ObservationIgnored private var ownBan: (Int?)?

    /// Takes one app away from the friend, and waits for what the friend takes.
    func banOnline(_ index: Int?) {
        guard ownBan == nil else { return }
        ownBan = .some(index)
        link?.say(.ban(index))
        finishOnlineReveal()
    }

    private func finishOnlineReveal() {
        guard let ownBan, let friendBan else { return }
        bans[1 - side] = ownBan
        bans[side] = friendBan
        launch {
            try? await Task.sleep(for: .seconds(1.1))
            guard self.friend != nil else { return }
            await self.begin()
        }
    }

    /// Calls the round as soon as both drawings are there.
    private func callTogether() {
        guard isOnline, let session, step == .waiting, drawings[side] != nil || ownDrawingIsDone else { return }
        let round = session.state.round
        // Without drawings this only says that the other side is there.
        guard friendDrawings.keys.contains(round) else { return }
        if let drawn = friendDrawings[round] { drawings[1 - side] = drawn }
        session.beginDuel(drawings)
        show(.fighting)
    }
    @ObservationIgnored private var ownDrawingIsDone = false

    /// Both Macs work out the same fight. If they ever do not, it is better to say so.
    private func compare() {
        guard let own = session?.checks else { return }
        for (tick, sum) in friendChecks { if let mine = own[tick], mine != sum { lostFriend("The two Macs fell out of step. That can happen with different versions of macOS."); return } }
        if friendChecks.count > 40 { friendChecks = friendChecks.filter { $0.key > (friendChecks.keys.max() ?? 0) - 1200 } }
    }

    private func againTogether() {
        guard wantsAgain.me, wantsAgain.friend else { return }
        startOnline()
    }

    private var isOver: Bool { if case .over = step { true } else { false } }

    private func nextInArcade() async {
        guard let run else { return }
        let id = run.isAtBoss ? run.boss.figure : run.opponents[run.stage], figure = Figure.all.first { $0.id == id } ?? .ninja
        let level = min(setup.skill.rawValue + run.stage / 2, Brain.Skill.expert.rawValue)
        setup.corners[1] = FightSetup.Corner(
            figure: id, outfit: (figure.outfits.randomElement() ?? figure.outfits[0]).id, apps: AppIcons.suggestion(from: apps, shuffled: true), power: MacPower.allCases.randomElement() ?? .undo
        )
        await begin(skill: Brain.Skill(rawValue: level) ?? .expert, boss: run.isAtBoss ? run.boss : nil)
    }

    /// Takes one app away from each side and goes on.
    func finishReveal(_ bans: [Int?]) {
        guard step == .reveal, beginning == nil else { return }
        self.bans = bans
        launch { await self.begin() }
    }

    /// What the computer takes away: the app that would hurt it the most.
    func computerBan(from corner: Int) -> Int? {
        let worth: [AppPower] = [.meeting, .pin, .build, .flash, .notifications, .heavy, .inbox, .backup, .vault]
        let slots = setup.corners[corner].apps
        return worth.lazy.compactMap { power in slots.firstIndex { $0.power == power } }.first ?? (slots.isEmpty ? nil : 0)
    }

    private func players(skill: Brain.Skill) -> [FightSession.Player] {
        func computer(_ skill: Brain.Skill) -> FightSession.Player { .computer(Brain(skill, seed: dice.next())) }
        switch setup.mode {
        case .together: return [.person(keys: 0), .person(keys: 1)]
        case .watch: return [computer(skill), computer(skill)]
        case .training: return [.person(keys: 0), sparring]
        case .ghost: return [.person(keys: 0), ghost.map { .ghost(GhostBrain($0.habits, seed: dice.next())) } ?? computer(skill)]
        default: return [.person(keys: 0), computer(skill)]
        }
    }

    private var sparring: FightSession.Player {
        switch setup.dummy {
        case .stand: .dummy([])
        case .guards: .dummy([.right])
        case .ducks: .dummy([.right, .down])
        case .fights: .computer(Brain(setup.skill, seed: 7))
        }
    }

    /// Something else to train against, in the middle of it.
    func changeDummy(_ dummy: FightSetup.Dummy) {
        setup.dummy = dummy
        session?.setPlayer(1, sparring)
    }

    private func begin(skill: Brain.Skill? = nil, boss: Boss? = nil) async {
        let terms = terms, corners = corners
        var rules = terms.rules
        rules.boss = boss
        if boss != nil { rules.wins = 1; rules.seconds = boss == .update ? 40 : boss == .meeting ? 90 : 75 }
        var loadouts = corners.enumerated().map { side, corner -> Fighter.Loadout in
            var loadout = corner.loadout
            if !terms.hasApps { loadout.slots = [] }
            if let gone = bans[side], loadout.slots.indices.contains(gone) { loadout.slots.remove(at: gone) }
            return loadout
        }
        if boss == .meeting { loadouts[1].slots = [] }
        windows = await ArenaWindows.pictures(on: screen)
        guard let bodies = await bodies(corners), !Task.isCancelled, step != .closed, let session = make(corners, bodies, players: players(skill: skill ?? setup.skill), rules: rules, loadouts: loadouts) else { return }
        if let boss { session.display.sides[1].name = boss.name; session.display.sides[1].style = "Boss" }
        session.onWaiting = { [weak self, weak session] in if let session { self?.prepareRound(of: session) } }
        session.onOver = { [weak self, weak session] winner in if let session { self?.finish(session, winner: winner) } }
        // Whoever plays alone teaches their own ghost.
        if [.computer, .arcade, .ghost].contains(setup.mode) { session.learn(from: GhostStore.shared.mine.habits) }
        session.change { $0.wait() }
        if isOnline, let link {
            session.onCheck = { [weak self, weak session, weak link, game] tick, sum in
                link?.say(.check(game: game, tick: tick, sum))
                if session === self?.session { self?.compare() }
            }
            session.play(over: link, side: side, game: game)
        }
        await overlay?.prepare(session)
        guard !Task.isCancelled, step != .closed else { return }
        present(session)
        prepareRound(of: session)
    }

    /// Before every round: whoever is a person draws, then the round is called.
    private func prepareRound(of session: FightSession) {
        guard session === self.session else { return }
        drawings = [nil, nil]
        ownDrawingIsDone = false
        guard session.state.rules.hasDrawing else {
            if isOnline { ownDrawingIsDone = true; link?.say(.drawing(round: session.state.round, nil)); show(.waiting); callTogether() } else { call() }
            return
        }
        switch setup.mode {
        case .online:
            overlay?.showDisplay(false)
            show(.drawing(side))
        case .watch: drawings = [Drawing.sketch(&dice), Drawing.sketch(&dice)]; call()
        default:
            if !setup.mode.hasTwoPeople { drawings[1] = Drawing.sketch(&dice) }
            overlay?.showDisplay(false)
            show(.drawing(0))
        }
    }

    func finishDrawing(_ drawing: Drawing, by who: Int) {
        guard step == .drawing(who) else { return }
        drawings[who] = drawing.isUsable ? drawing : nil
        if isOnline {
            ownDrawingIsDone = true
            link?.say(.drawing(round: session?.state.round ?? 1, drawings[who]))
            show(.waiting)
            callTogether()
            return
        }
        if who == 0, setup.mode.hasTwoPeople { show(.drawing(1)) } else { call() }
    }

    /// Everything is ready: the menus go, and the round begins.
    private func call() {
        show(.fighting)
        session?.change { [drawings] in $0.begin(drawings) }
    }

    private func show(_ next: Step) {
        step = next
        let isFight = next == .fighting
        controls?.isOn = isFight
        overlay?.showDisplay(isFight || next == .paused)
        overlay?.dim(to: isFight ? 0.2 : 0.42)
        if isFight { panel?.orderOut(nil) }
        let front = isFight ? overlay?.window : panel
        if isQuiet { front?.orderFrontRegardless() } else { front?.makeKeyAndOrderFront(nil) }
    }

    // MARK: Pause, end, and again

    func pause() {
        guard step == .fighting else { return }
        // With a friend at the other end nothing can stand still.
        if !isOnline { session?.isPaused = true }
        show(.paused)
    }

    func resume() {
        guard step == .paused else { return }
        show(.fighting)
        session?.isPaused = false
    }

    private func finish(_ session: FightSession, winner: Int) {
        guard session === self.session else { return }
        if let learned = session.learned { GhostStore.shared.learn(learned, as: setup.corners[0]) }
        let names = corners.map(\.figure)
        let person: Bool? = switch setup.mode {
        case .computer, .arcade, .ghost, .online: winner == side
        default: nil
        }
        if setup.mode != .training { records.note(winner: names[winner], loser: names[1 - winner], didPersonWin: person, asCharacter: person == nil ? nil : names[side]) }
        if var run, winner == 0 {
            run.stage += 1
            records.arcade[setup.skill.rawValue] = max(records.arcade[setup.skill.rawValue] ?? 0, run.stage)
            self.run = run
        }
        records.keep()
        Task {
            // Leaves the moment alone first.
            try? await Task.sleep(for: .seconds(2.4))
            guard session === self.session, step == .fighting || isOnline && step == .paused else { return }
            memory = session.lastMoments
            show(.over(winner))
            overlay?.showDisplay(false)
        }
    }

    /// The same two again, or the next one in the arcade.
    func again() {
        if let run, run.stage >= run.count { self.run = nil }
        if isOnline {
            guard friend != nil else { backToLobby(); return }
            wantsAgain.me = true
            link?.say(.again)
            show(.waiting)
            againTogether()
            return
        }
        start()
    }

    func backToLobby() {
        run = nil
        cancelStart()
        if let usualOpponent { setup.corners[1] = usualOpponent }
        usualOpponent = nil
        if link != nil { hangUp() }
        session?.isPaused = true
        show(.lobby)
        overlay?.showDisplay(false)
        Task { await stage() }
    }
}

#if DEBUG
extension FightGame {
    /// Acts as if this were going on, for a picture.
    func pretend(_ step: Step, _ memory: FightMemory? = nil) {
        if apps.isEmpty { apps = AppIcons.inDock() }
        if let memory { self.memory = memory }
        self.step = step
    }

    /// Picks the boss for a test.
    func meetBoss(_ boss: Boss) { run = Run(opponents: [], boss: boss) }
}
#endif
