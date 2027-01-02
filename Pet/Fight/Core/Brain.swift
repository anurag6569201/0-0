import simd

/// Plays for the computer.
///
/// It sees what a player sees, a moment late, and presses the same buttons. It cannot read the other side's keys, and it gets
/// no extra strength. Better opponents only look sooner, guard more often and choose better.
nonisolated struct Brain: Sendable {
    enum Skill: Int, CaseIterable, Codable, Identifiable, Sendable {
        case easy, normal, hard, expert
        var id: Int { rawValue }
        var name: String { ["Easy", "Normal", "Hard", "Expert"][rawValue] }

        /// Sixtieths of a second until it notices something.
        fileprivate var delay: Int { [26, 18, 13, 9][rawValue] }
        /// How often it defends itself, and how often it does so in the right way.
        fileprivate var defence: Float { [0.3, 0.56, 0.74, 0.9][rawValue] }
        fileprivate var judgement: Float { [0.45, 0.68, 0.82, 0.97][rawValue] }
        /// How often it uses an opening.
        fileprivate var punishing: Float { [0.25, 0.55, 0.76, 1][rawValue] }
        /// How long it looks for an opening between two ideas.
        fileprivate var pause: ClosedRange<Int> { [40...95, 24...62, 13...40, 8...30][rawValue] }
        /// How often it swings although the other one is already on the way.
        fileprivate var haste: Float { [0.3, 0.14, 0.06, 0.03][rawValue] }
        /// How often it goes on with a string of blows.
        fileprivate var chaining: Float { [0.25, 0.5, 0.7, 0.82][rawValue] }
    }

    /// What can be seen of the other fighter.
    private struct Glimpse: Sendable {
        var blow: Blow.ID?
        /// Which blow in the fight this is, so that each one is only thought about once.
        var number = 0
        var time: Float = 0
        var hasTouched = false
        var isDown = false
        var isReeling = false
        var isGuarding = false
        var isDucked = false
        var distance: Float = 0
    }

    let skill: Skill
    private var dice: Dice
    private var seen: [Glimpse] = []
    private var plan: [(Buttons, Int)] = []
    private var wait = 20
    private var judged = -1
    private var blows = 0
    private var last: Blow.ID?
    private var lastTime: Float = 0
    /// How close it likes to be right now.
    private var ideal: Float = 175
    /// What it has thrown lately, newest last. Nobody likes to be predictable.
    private var thrown: [Blow.ID] = []
    private var wasAttacking = false
    private var wasHurt = false
    private var wasGuarding = false
    private var hasLanded = false
    private var moodLeft = 0
    private var dodged = -1
    /// Goes forward a lot, or lets the other one come.
    private var nerve: Float

    init(_ skill: Skill, seed: UInt64) {
        self.skill = skill
        dice = Dice(seed: seed)
        nerve = 0.5
        nerve = dice.number(0.35, 0.75)
    }

    mutating func buttons(for i: Int, in match: Match) -> Buttons {
        let me = match.fighters[i], other = match.fighters[1 - i], ahead: Buttons = me.facing > 0 ? .right : .left, back: Buttons = me.facing > 0 ? .left : .right
        look(at: other, distance: match.distance)
        guard match.phase == .fighting else { plan = []; return [] }
        if match.isChoosing(i) {
            // Looks at them for a moment, as anybody would.
            plan = []
            return dice.happens(0.04 + 0.012 * Float(skill.rawValue)) ? .pick(dice.count(1, max(me.waits.filter { $0 <= 0 }.count, 1))) : []
        }
        if me.isDown || me.isReeling {
            // Gets up sooner or later.
            plan = []
            wasHurt = true
            return me.isDown && dice.happens(0.03) ? .up : me.isReeling && skill.rawValue > 0 ? back : []
        }
        let now = seen[max(seen.count - 1 - skill.delay, 0)]
        if let defence = defend(me, now, ahead, back) { return defence }
        if let attack = me.attack {
            (wasAttacking, hasLanded) = (true, attack.hasTouched && !now.isGuarding)
            // What is left of the key press that began it would begin it again.
            plan = []
            return goOn(attack, me, now, other.isDown)
        }
        // Somebody on the floor is given room to get up. Time for a tool, though.
        if other.isDown, me.isReady, me.status.trapped <= 0 {
            (wasAttacking, wait) = (false, max(wait, dice.count(12, 30)))
            if plan.contains(where: { !$0.0.isDisjoint(with: [.punch, .kick]) }) { plan = [] }
            if !plan.isEmpty { return nextOfPlan() }
            if let tools = useTools(me, other, now, in: match, i) { plan = tools; return nextOfPlan() }
            return match.distance < 170 ? back : match.distance > 240 ? ahead : []
        }
        // Out of a meeting as fast as the fingers go.
        if me.status.trapped > 0 { return dice.happens(0.06 + 0.05 * Float(skill.rawValue)) ? .punch : [] }
        if !plan.isEmpty { return nextOfPlan() }
        guard me.isReady else { return [] }
        if wasHurt {
            // Gets some room before anything else.
            (wasHurt, wasAttacking, wasGuarding) = (false, false, false)
            wait = dice.count(14, 30) + skill.pause.lowerBound / 2
            if !other.isDown, dice.happens(0.6) {
                plan = dice.happens(0.3) ? [(back, 3), ([], 2), (back, 6), ([], 3)] : dice.happens(0.16) ? [([.up, back], 9), ([], 30)] : dice.happens(0.3) ? [(aside(), 3), ([], 15)] : [(back, dice.count(10, 24))]
                return nextOfPlan()
            }
        }
        if wasGuarding {
            // After a blow on the arms it is their turn, if they want it.
            wasGuarding = false
            wait = dice.happens(0.3 + 0.35 * skill.judgement) ? dice.count(1, 6) : dice.count(14, 34)
        }
        if wasAttacking {
            // In, and out again. Only somebody who has the better of it stays close.
            wasAttacking = false
            wait = dice.count(skill.pause.lowerBound, skill.pause.upperBound)
            if !now.isDown, dice.happens(hasLanded ? 0.42 - 0.3 * nerve : 0.78 - 0.3 * nerve) {
                ideal = dice.number(165, 215)
                moodLeft = dice.count(45, 100)
                plan = dice.happens(0.34) ? [(back, 3), ([], 2), (back, 6), ([], 3)] : [(back, dice.count(12, 26))]
                return nextOfPlan()
            }
        }
        if let punish = punish(me, other, now, ahead, back) { plan = punish; return nextOfPlan() }
        if let tools = useTools(me, other, now, in: match, i) { plan = tools; return nextOfPlan() }
        return wander(me, other, now, ahead, back)
    }

    private mutating func nextOfPlan() -> Buttons {
        guard let first = plan.first else { return [] }
        if first.1 <= 1 { plan.removeFirst() } else { plan[0].1 -= 1 }
        return first.0
    }

    // MARK: Looking

    private mutating func look(at other: Fighter, distance: Float) {
        var glimpse = Glimpse(distance: distance)
        if let attack = other.attack {
            if attack.blow.id != last || other.time < lastTime { blows += 1 }
            (last, lastTime) = (attack.blow.id, other.time)
            (glimpse.blow, glimpse.time, glimpse.hasTouched) = (attack.blow.id, other.time, attack.hasTouched)
        } else { last = nil }
        glimpse.number = blows
        glimpse.isDown = other.isDown
        glimpse.isReeling = other.isReeling
        if case .guarding = other.state { glimpse.isGuarding = true }
        glimpse.isDucked = other.isDucked
        seen.append(glimpse)
        if seen.count > 32 { seen.removeFirst() }
    }

    // MARK: Defending

    private mutating func defend(_ me: Fighter, _ now: Glimpse, _ ahead: Buttons, _ back: Buttons) -> Buttons? {
        if case .guarding = me.state {
            wasGuarding = true
            // Keeps the arms up while more may follow.
            return guardButtons(for: seen.last?.blow.flatMap { Blow.all[$0]?.level } ?? .mid, back)
        }
        guard me.isReady, let id = now.blow, let blow = Blow.all[id], !now.hasTouched, now.number != judged else { return nil }
        // It has been going on for a moment already by the time it is noticed.
        let gone = now.time * 60 + Float(skill.delay), left = blow.startup - gone
        guard left > -blow.active, now.distance < 215 else { return nil }
        judged = now.number
        guard dice.happens(skill.defence) else { return nil }
        let isRight = dice.happens(skill.judgement)
        // Jumps over a sweep when there is time for that, and nobody reaches them there.
        if isRight, blow.level == .low, left > 10, dice.happens(0.4) { plan = [(dice.happens(0.35) ? .up : [.up, back], 9), ([], 12)]; return nextOfPlan() }
        // Ducks or slips under a high one, steps past a straight one, or takes it on the arms.
        if isRight, blow.level == .high, left > 9, left < 20, dice.happens(0.45) { plan = [([.down, dice.happens(0.4 + 0.3 * nerve) ? ahead : back], 3), ([], 22)]; return nextOfPlan() }
        if isRight, blow.level == .high, left > 3, dice.happens(0.3) { plan = [(.down, Int(left + blow.active) + 5)]; return nextOfPlan() }
        if isRight, !blow.isRound, blow.level != .low, left > 9, dice.happens(0.26) { plan = [(aside(), 3), ([], 13)]; return nextOfPlan() }
        let level: Level = isRight ? blow.level : blow.level == .low ? .mid : dice.happens(0.3) ? .low : blow.level
        plan = [(guardButtons(for: level, back), max(Int(left + blow.active), 2) + 6)]
        return nextOfPlan()
    }

    /// To one side or the other.
    private mutating func aside() -> Buttons { dice.happens(0.5) ? .up : .down }

    private func guardButtons(for level: Level, _ back: Buttons) -> Buttons { level == .low ? [back, .down] : back }

    // MARK: Apps and powers

    private mutating func useTools(_ me: Fighter, _ other: Fighter, _ now: Glimpse, in match: Match, _ i: Int) -> [(Buttons, Int)]? {
        let distance = seen.last?.distance ?? 200, here = me.onScreen(me.root).x
        // Gets away from where something is about to come down, and over what holds the feet.
        if let drop = match.arena.drops.first(where: { $0.by != i && !$0.hasLanded }), abs(drop.x - here) < 60, drop.time * 60 > Float(skill.delay), number(of: drop.id) != dodged {
            dodged = number(of: drop.id)
            if dice.happens(skill.defence) { return dice.happens(0.5) && distance > 130 ? [(ahead(me), 3), ([], 2), (ahead(me), 7)] : [(back(me), 3), ([], 2), (back(me), 7)] }
        }
        if me.status.isStuck, dice.happens(0.04) { return [(aside(), 3), ([], 17)] }
        guard me.status.muted <= 0 else { return nil }
        if me.energy >= 100, dice.happens(0.035 * (0.5 + skill.judgement)) {
            if me.canForceQuit { return [(.power, 3), ([], 4)] }
            switch me.loadout.power {
            case .undo:
                let before = me.history.first?.health ?? me.health
                if before - me.health > 16 { return [(.power, 3), ([], 4)] }
            case .windowDrop: if other.canBeHit, !now.isDown { return [(.power, 3), ([], 4)] }
            case .beachBall: if !now.isGuarding, other.canBeHit, distance < 240 { return [(.power, 3), ([], 20)] }
            case .darkMode: return [(.power, 3), ([], 4)]
            }
        }
        if let power = me.heldPower, me.tool != nil {
            guard dice.happens(0.022 * (0.6 + skill.judgement)) else { return nil }
            let isCalm = now.blow == nil && !now.isDown
            let suits: Bool = switch power {
            case .meeting, .pin, .inbox, .sticky, .notifications, .mute, .tabs: !now.isDown
            case .bass: distance < 220 && isCalm
            case .flash: distance < 400 && !now.isGuarding && isCalm
            case .build, .backup: distance > 190 || now.isDown
            case .sudo: distance < 210
            case .trash: distance > 170 && distance < 360
            case .vault: now.blow != nil
            case .heavy: distance > 140
            }
            if suits, dice.happens(0.72) { return [(.app, 20), ([], 3)] }
            if distance > 190, dice.happens(0.5) { return [(.app, 4), ([], 4)] }
            return nil
        }
        if me.tool != nil { return distance > 210 && dice.happens(0.012) ? [(.app, 4), ([], 4)] : nil }
        // The stomp takes a while, so it needs some room, or while the other one is on the floor.
        if me.nearby != nil || me.nextSlot != nil, distance > 175 || now.isDown, dice.happens(0.016 + 0.01 * Float(skill.rawValue)) { return [(.app, 3), ([], 4)] }
        return nil
    }

    private func number(of id: Int) -> Int { id }
    private func ahead(_ me: Fighter) -> Buttons { me.facing > 0 ? .right : .left }
    private func back(_ me: Fighter) -> Buttons { me.facing > 0 ? .left : .right }

    // MARK: Attacking

    /// Presses on with a string, mostly when the blow has landed.
    private mutating func goOn(_ attack: Fighter.Attack, _ me: Fighter, _ now: Glimpse, _ isDown: Bool) -> Buttons {
        guard attack.next == nil, me.time > me.startup(attack.blow) * 0.55, let ways = me.style.strings[attack.blow.id], !ways.isEmpty else { return [] }
        // Nobody goes on after hitting nothing.
        guard attack.hasTouched, !isDown else { return [] }
        // One decision for each blow, spread over the time there is for it.
        guard dice.happens(now.isGuarding ? skill.chaining * 0.04 : skill.chaining * 0.2) else { return [] }
        // In a fixed order, or the same dice would make another fight every time the app starts.
        let way = dice.pick([(Command.Button.punch, 1.2), (.kick, 1)].filter { ways[$0.0] != nil }) ?? .punch
        if let next = ways[way] { remember(next) }
        return way == .punch ? .punch : .kick
    }

    private mutating func press(_ command: Command, _ ahead: Buttons, _ back: Buttons) -> [(Buttons, Int)] {
        let button: Buttons = command.button == .punch ? .punch : .kick
        switch command.heading {
        case .still: return [(button, 3), ([], 2)]
        case .forward: return [([ahead, button], 3), ([], 2)]
        case .back: return [([back, button], 3), ([], 2)]
        case .down: return [([.down, button], 3), ([], 2)]
        case .dash: return [(ahead, 3), ([], 2), (ahead, 6), ([ahead, button], 3), ([], 2)]
        case .aside: return [(aside(), 3), ([], 11), (button, 3), ([], 2)]
        }
    }

    /// Everything it could do from here, with how far each one reaches.
    private func options(_ me: Fighter, _ distance: Float) -> [(command: Command, blow: Blow, room: Float)] {
        me.style.moves.compactMap { command, id in
            guard var blow = Blow.all[id] else { return nil }
            // A punch with something in the hand is a blow with that.
            if let tool = me.tool, !blow.limb.isLeg { blow = Blow.smash(with: tool.shape) }
            guard let reach = me.kit.reach(of: blow, with: me.tool?.shape) else { return nil }
            let extra: Float = command.heading == .dash ? me.style.dash * 0.16 : 0
            let far = reach.spot.z + reach.travel + blow.lunge * me.kit.rig.size + 14 + extra
            return (command, blow, far - distance)
        }.sorted { $0.blow.id.rawValue + "\($0.command.heading)" < $1.blow.id.rawValue + "\($1.command.heading)" }
    }

    /// Uses the moment when the other one has missed and cannot do anything yet.
    private mutating func punish(_ me: Fighter, _ other: Fighter, _ now: Glimpse, _ ahead: Buttons, _ back: Buttons) -> [(Buttons, Int)]? {
        guard let id = now.blow, let blow = Blow.all[id], now.number != -judged - 2 else { return nil }
        let left = blow.total - now.time * 60 - Float(skill.delay)
        guard now.time * 60 > blow.startup, left > 9, other.canBeHit else { return nil }
        judged = -now.number - 2
        guard dice.happens(skill.punishing) else { return nil }
        let fits = options(me, seen.last?.distance ?? now.distance).filter { $0.room > 0 && $0.blow.startup / me.style.quickness < left + 2 && $0.command.heading != .aside }
        // The hardest one that is quick enough.
        guard let best = dice.pick(fits.map { ($0, pow($0.blow.damage, 1.6) * freshness($0.blow.id) * ($0.blow.limb.isLeg ? 1 : 1 + 2 * me.style.nearness)) }), freshness(best.blow.id) > 0.01 else { return nil }
        remember(best.blow.id)
        return press(best.command, ahead, back)
    }

    private mutating func remember(_ blow: Blow.ID) {
        thrown.append(blow)
        if thrown.count > 5 { thrown.removeFirst() }
    }

    /// Less for what has been thrown just before, and hardly anything for a third time.
    private func freshness(_ blow: Blow.ID) -> Float {
        if thrown.suffix(2) == [blow, blow] { return 0.005 }
        return thrown.last == blow ? 0.2 : thrown.contains(blow) ? 0.65 : 1
    }

    /// Keeps a distance, comes in when there is an opening, and gets out again.
    private mutating func wander(_ me: Fighter, _ other: Fighter, _ now: Glimpse, _ ahead: Buttons, _ back: Buttons) -> Buttons {
        let distance = seen.last?.distance ?? 200
        moodLeft -= 1
        if moodLeft <= 0 {
            moodLeft = dice.count(50, 140)
            // On top of the other one, just in reach, or just out of it.
            let near = me.style.nearness
            ideal = dice.pick([(106, 0.1 + nerve * 0.5 + near * 1.6), (155, 1), (205, max(1.1 - nerve - near * 0.7, 0.1))]) ?? 160
            if me.health < other.health - 30 { ideal = min(ideal, 158) }
        }
        wait -= 1
        if wait <= 0 {
            // Whoever swings into a blow that is already coming gets hit.
            if now.blow != nil, !now.hasTouched, now.distance < 230, !dice.happens(skill.haste) { wait = 6; return dice.happens(0.5) ? back : [] }
            wait = dice.count(skill.pause.lowerBound, skill.pause.upperBound)
            let all = options(me, distance).filter { $0.room > 0 && $0.room < 130 }
            // Or nothing of all that, and a step closer, when all it could do from here is the same again.
            let choice = dice.pick([(nil, distance > 125 ? 0.9 : 0.15)] + all.map { option -> ((Command, Blow)?, Float) in
                let blow = option.blow
                var weight: Float = 1 + blow.damage * 0.05
                // Everything looks and works best at the end of its reach.
                weight *= option.room < 34 ? 1.5 : option.room < 62 ? 1 : 0.4
                // Slow ones only with some room, quick ones close in.
                if blow.startup > 21 { weight *= distance > 120 ? 0.9 : 0.25 }
                if blow.startup < 15 { weight *= distance < 135 ? 1.9 : 0.8 }
                if option.command.heading == .dash { weight *= distance > 165 ? 2 : distance > 125 ? me.style.nearness : 0.1 }
                // Hands up close, legs further out. Some hardly ever use anything but their hands.
                if !blow.limb.isLeg, me.tool == nil { weight *= 1.2 + 1.6 * me.style.nearness } else if distance < 118, blow.id != .knee { weight *= 0.5 }
                if option.command.heading == .aside { weight *= 0.35 }
                // Hits low when the other one stands with the arms up, and straight when they duck.
                if now.isGuarding, blow.level == .low { weight *= 1 + 1.6 * skill.judgement }
                if now.isDucked { weight *= blow.level == .high ? 1 - skill.judgement : 1.4 }
                // Not the same again, and never three times.
                weight *= freshness(blow.id)
                return ((option.command, blow), weight)
            })
            if let choice, let choice {
                remember(choice.1.id)
                plan = press(choice.0, ahead, back)
                return nextOfPlan()
            }
            // Too far away for anything: comes closer, quickly or step by step.
            if distance > 245, dice.happens(0.4 + 0.5 * nerve) {
                // All the way in at a run, often with a kick at the end of it.
                let far = Int((distance - 165) / me.style.dash * 60) + 6
                plan = [(ahead, 3), ([], 2), (ahead, max(far, 14))] + (dice.happens(0.55) ? [([ahead, dice.happens(0.7) ? .kick : .punch], 3), ([], 2)] : [([], 8)])
                wait = dice.count(8, 20)
                return nextOfPlan()
            }
            if distance > 150, distance < 240, dice.happens(0.16 + 0.16 * nerve) {
                // In over whatever comes along the floor.
                plan = [([ahead, .up], 9)] + (dice.happens(0.6) ? [([], 2), (.kick, 3), ([], 20)] : [([], 24)])
                return nextOfPlan()
            }
            if distance > 200 {
                plan = dice.happens(0.4 * nerve + 0.1) ? [(ahead, 3), ([], 2), (ahead, 6), ([], 4)] : [(ahead, dice.count(14, 30))]
                wait = dice.count(4, 16)
                return nextOfPlan()
            }
            if distance > 125, dice.happens(0.7) {
                plan = [(ahead, dice.count(9, 18))]
                wait = dice.count(2, 10)
                return nextOfPlan()
            }
            if distance < 100, dice.happens(0.35) { plan = [(back, 3), ([], 2), (back, 6), ([], 3)]; return nextOfPlan() }
            if distance < 190, dice.happens(0.24) {
                let side = aside()
                // Or all the way round to that side.
                plan = dice.happens(0.35) ? [(side, 3), ([], 6), (side, dice.count(24, 50)), ([], 4)] : [(side, 3), ([], 17)]
                return nextOfPlan()
            }
        }
        if distance > ideal + 16 { return ahead }
        if distance < ideal - 24 { return back }
        return []
    }
}
