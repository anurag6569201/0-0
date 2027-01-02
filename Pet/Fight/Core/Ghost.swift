import Foundation

/// How somebody plays, as counts: what they do at which distance, and how they deal with a blow that is coming.
///
/// It holds no recording of any fight and nothing about the Mac it was made on.
nonisolated struct Habits: Codable, Equatable, Sendable {
    /// Something somebody can decide to do.
    enum Act: String, CaseIterable, Codable, Sendable {
        case ahead, back, duck, rest, dashIn, dashBack, aside
        case asideNear, run, jump, jumpAhead, jumpBack, slipIn, slipBack
        case punch, punchAhead, punchBack, punchLow, kick, kickAhead, kickBack, kickLow
        case app, toss, cast, power
    }

    /// What is going on when somebody decides.
    enum Scene: String, CaseIterable, Codable, Sendable {
        case open, coming, guarding, reeling, down
        /// Has just missed, or been blocked, and cannot do anything yet.
        case spent
    }

    /// Up to this far apart, in centimetres. Whatever is further belongs to the last one.
    static let steps: [Float] = [75, 105, 135, 175, 240, 340]
    static func step(_ distance: Float) -> Int { steps.firstIndex { distance < $0 } ?? steps.count }

    /// Counts by scene, distance and act.
    private(set) var counts: [String: [String: Float]] = [:]
    /// How long they keep walking or ducking, in sixtieths of a second.
    private var lengths: [String: [Float]] = [:]
    /// Blows that came at them, and what they did: guarded right, guarded wrong, stepped away, nothing.
    private(set) var answers: [Float] = [0, 0, 0, 0]
    /// Sixtieths of a second until they react.
    private(set) var reaction: Float = 18
    private(set) var fights = 0

    /// Enough to go by.
    var isReady: Bool { total > 60 }
    var total: Float { counts.values.reduce(0) { $0 + $1.values.reduce(0, +) } }

    private static func key(_ scene: Scene, _ step: Int) -> String { "\(scene.rawValue)\(step)" }

    mutating func note(_ act: Act, _ scene: Scene, _ distance: Float) { counts[Self.key(scene, Self.step(distance)), default: [:]][act.rawValue, default: 0] += 1 }
    mutating func note(length: Float, of act: Act) {
        var last = lengths[act.rawValue] ?? [0, 0]
        last[0] += length
        last[1] += 1
        lengths[act.rawValue] = last
    }
    mutating func noteAnswer(_ index: Int, after delay: Float) {
        answers[index] += 1
        if index < 3 { reaction += (min(max(delay, 6), 40) - reaction) * 0.08 }
    }
    mutating func noteFight() { fights += 1 }

    /// What they would do, with how likely each thing is. Distances nearby count as well, where there is little to go by.
    func choices(_ scene: Scene, _ distance: Float) -> [(Act, Float)] {
        let here = Self.step(distance)
        var sum: [String: Float] = [:]
        for step in 0...Self.steps.count {
            let weight: Float = step == here ? 1 : abs(step - here) == 1 ? 0.18 : 0.02
            for (act, count) in counts[Self.key(scene, step)] ?? [:] { sum[act, default: 0] += count * weight }
            if scene != .open { for (act, count) in counts[Self.key(.open, step)] ?? [:] { sum[act, default: 0] += count * weight * 0.08 } }
        }
        return Act.allCases.compactMap { act in sum[act.rawValue].map { (act, $0) } }
    }

    func length(of act: Act) -> Float { lengths[act.rawValue].map { $0[0] / max($0[1], 1) } ?? 16 }
}

/// Watches one side of a fight and writes down its habits.
nonisolated struct HabitWatcher: Sendable {
    private(set) var habits: Habits
    private let side: Int
    private var walking: (act: Habits.Act, since: Int)?
    private var seenBlow: (number: Int, tick: Int)?
    private var blows = 0
    private var lastTimes: [Float] = [-1, -1]
    private var wasReady = true
    private var tick = 0

    init(_ habits: Habits, side: Int) { (self.habits, self.side) = (habits, side) }

    static func scene(_ other: Fighter) -> Habits.Scene {
        if other.isDown { return .down }
        if other.isReeling { return .reeling }
        if other.cover > 0.4 { return .guarding }
        if let attack = other.attack { return attack.hasTouched || other.time > other.startup(attack.blow) + attack.blow.active / 60 ? .spent : .coming }
        return .open
    }

    mutating func watch(_ match: Match) {
        guard match.phase == .fighting else { return }
        tick += 1
        let me = match.fighters[side], other = match.fighters[1 - side], far = match.distance, scene = Self.scene(other)

        // A blow or something done by hand has just begun.
        if let attack = me.attack {
            if lastTimes[side] < 0 || me.time < lastTimes[side] { endWalk(); if let act = Self.act(of: attack.blow.id, me) { habits.note(act, scene, far) } }
            lastTimes[side] = me.time
        } else { lastTimes[side] = -1 }
        if case .handling(let deed, _, false) = me.state, me.time < 1.5 / 60 {
            endWalk()
            let act: Habits.Act? = switch deed {
            case .stomp, .pick: .app
            case .take: nil
            case .toss: .toss
            case .cast: .cast
            case .invoke, .forceQuit: .power
            }
            if let act { habits.note(act, scene, far) }
        }
        if me.time < 1.5 / 60 {
            if case .dashing(let way) = me.state { endWalk(); habits.note(way > 0 ? .dashIn : .dashBack, scene, far) }
            if case .stepping(let side) = me.state { endWalk(); habits.note(side > 0 ? .aside : .asideNear, scene, far) }
            if case .running = me.state { habits.note(.run, scene, far) }
            if case .jumping(let way, _) = me.state { endWalk(); habits.note(way > 0 ? .jumpAhead : way < 0 ? .jumpBack : .jump, scene, far) }
            if case .slipping(let way) = me.state { endWalk(); habits.note(way > 0 ? .slipIn : .slipBack, scene, far) }
        }
        // Walking, ducking and standing still, whenever it changes.
        if me.isReady {
            let act: Habits.Act = me.wantsDown ? .duck : me.wantsForward ? .ahead : me.wantsBack ? .back : .rest
            if walking?.act != act { endWalk(); walking = (act, tick); habits.note(act, scene, far) }
        } else { endWalk() }

        // And what they do about a blow.
        if let attack = other.attack, !attack.hasTouched, far < 200 {
            if lastTimes[1 - side] < 0 || other.time < lastTimes[1 - side] { blows += 1; seenBlow = (blows, tick) }
            lastTimes[1 - side] = other.time
            if let seen = seenBlow, other.time > other.startup(attack.blow) * 0.92 {
                let delay = Float(tick - seen.tick)
                if me.blocks(attack.blow.level) { habits.noteAnswer(0, after: delay) } else if me.cover > 0.4 { habits.noteAnswer(1, after: delay) } else if me.isOutOfLine || me.isDucked { habits.noteAnswer(2, after: delay) } else if me.isReady { habits.noteAnswer(3, after: delay) }
                seenBlow = nil
            }
        } else { lastTimes[1 - side] = -1; seenBlow = nil }
    }

    private mutating func endWalk() {
        if let walking { habits.note(length: Float(tick - walking.since), of: walking.act) }
        walking = nil
    }

    private static func act(of blow: Blow.ID, _ me: Fighter) -> Habits.Act? {
        // The same blow can come from two headings. The one it usually belongs to is good enough.
        let found = me.style.moves.filter { $0.value == blow }.map(\.key).min { ($0.heading.rawValue, $0.button.rawValue) < ($1.heading.rawValue, $1.button.rawValue) }
        guard let command = found else { return nil }
        switch (command.button, command.heading) {
        case (.punch, .still), (.punch, .dash), (.punch, .aside): return .punch
        case (.punch, .forward): return .punchAhead
        case (.punch, .back): return .punchBack
        case (.punch, .down): return .punchLow
        case (.kick, .still), (.kick, .dash), (.kick, .aside): return .kick
        case (.kick, .forward): return .kickAhead
        case (.kick, .back): return .kickBack
        case (.kick, .down): return .kickLow
        }
    }

    mutating func finish() { endWalk(); habits.noteFight() }
}

/// Plays the way somebody else does, by their habits.
nonisolated struct GhostBrain: Sendable {
    let habits: Habits
    private var dice: Dice
    private var plan: [(Buttons, Int)] = []
    private var answer: (until: Float, buttons: Buttons)?
    private var judged = false

    init(_ habits: Habits, seed: UInt64) { (self.habits, dice) = (habits, Dice(seed: seed)) }

    mutating func buttons(for i: Int, in match: Match) -> Buttons {
        let me = match.fighters[i], other = match.fighters[1 - i], ahead: Buttons = me.facing > 0 ? .right : .left, back: Buttons = me.facing > 0 ? .left : .right
        guard match.phase == .fighting else { plan = []; return [] }
        if match.isChoosing(i) { plan = []; return dice.happens(0.05) ? .pick(dice.count(1, 9)) : [] }
        if me.isDown { return dice.happens(0.03) ? .up : [] }
        if me.status.trapped > 0 { return dice.happens(0.12) ? .punch : [] }
        // A blow is coming: does what they would have done, as late as they would have.
        if let attack = other.attack, !attack.hasTouched, match.distance < 200 {
            if !judged, other.time * 60 > habits.reaction {
                judged = true
                let low: Buttons = [back, .down], right: Buttons = attack.blow.level == .low ? low : back, wrong: Buttons = attack.blow.level == .low ? back : low
                switch dice.pick(Array(zip([0, 1, 2, 3], habits.answers.map { $0 + 0.5 }))) ?? 3 {
                case 0: answer = (me.age + 0.45, right); plan = []
                case 1: answer = (me.age + 0.4, wrong); plan = []
                case 2: plan = [(.up, 3), ([], 16)]
                default: break
                }
            }
        } else { judged = false }
        if let answer { if me.age < answer.until { return answer.buttons }; self.answer = nil }
        if let attack = me.attack {
            // Goes on with a string as they do it: mostly when the first one has landed.
            return attack.hasTouched && attack.next == nil && dice.happens(0.16) ? (dice.happens(0.5) ? .punch : .kick) : []
        }
        if let first = plan.first {
            if first.1 <= 1 { plan.removeFirst() } else { plan[0].1 -= 1 }
            return first.0
        }
        guard me.isReady, let act = dice.pick(habits.choices(HabitWatcher.scene(other), match.distance)) else { return [] }
        // Nobody keeps hitting the air. What does not reach yet has to be walked up to first.
        if let heading = Self.command(of: act), let blow = me.style.moves[heading], let reach = me.kit.reaches[blow], let lunge = me.kit.blows[blow]?.lunge, match.distance > reach.spot.z + reach.travel + lunge + 24, dice.happens(0.85) {
            plan = [(ahead, dice.count(5, 12))]
            return []
        }
        // A stomp takes a while. Nobody does that in front of a fist.
        if [.app, .cast, .toss].contains(act), me.tool == nil, me.nearby == nil, match.distance < 185, !other.isDown { return [] }
        plan = moves(act, me, ahead, back)
        return []
    }

    private static func command(of act: Habits.Act) -> Command? {
        switch act {
        case .punch: Command(heading: .still, button: .punch)
        case .punchAhead: Command(heading: .forward, button: .punch)
        case .punchBack: Command(heading: .back, button: .punch)
        case .punchLow: Command(heading: .down, button: .punch)
        case .kick: Command(heading: .still, button: .kick)
        case .kickAhead: Command(heading: .forward, button: .kick)
        case .kickBack: Command(heading: .back, button: .kick)
        case .kickLow: Command(heading: .down, button: .kick)
        default: nil
        }
    }

    private mutating func moves(_ act: Habits.Act, _ me: Fighter, _ ahead: Buttons, _ back: Buttons) -> [(Buttons, Int)] {
        func while_(_ buttons: Buttons) -> [(Buttons, Int)] { [(buttons, max(Int(habits.length(of: act) * dice.number(0.6, 1.4)), 3))] }
        switch act {
        case .ahead: return while_(ahead)
        case .back: return while_(back)
        // Shorter than this it would be a step to the side.
        case .duck: return [(.down, max(while_(.down)[0].1, 10))]
        case .rest: return while_([])
        case .dashIn: return [(ahead, 3), ([], 2), (ahead, 6), ([], 3)]
        case .dashBack: return [(back, 3), ([], 2), (back, 6), ([], 3)]
        case .aside: return [(.up, 3), ([], 17)]
        case .asideNear: return [(.down, 3), ([], 17)]
        case .run: return [(ahead, 3), ([], 2), (ahead, 40), ([], 4)]
        case .jump: return [(.up, 10), ([], 28)]
        case .jumpAhead: return [([ahead, .up], 9), ([], 28)]
        case .jumpBack: return [([back, .up], 9), ([], 28)]
        case .slipIn: return [([ahead, .down], 3), ([], 22)]
        case .slipBack: return [([back, .down], 3), ([], 22)]
        case .punch: return [(.punch, 3), ([], 2)]
        case .punchAhead: return [(ahead, 2), (ahead.union(.punch), 3), ([], 2)]
        case .punchBack: return [(back, 2), (back.union(.punch), 3), ([], 2)]
        case .punchLow: return [(.down, 3), (Buttons.down.union(.punch), 3), ([], 2)]
        case .kick: return [(.kick, 3), ([], 2)]
        case .kickAhead: return [(ahead, 2), (ahead.union(.kick), 3), ([], 2)]
        case .kickBack: return [(back, 2), (back.union(.kick), 3), ([], 2)]
        case .kickLow: return [(.down, 3), (Buttons.down.union(.kick), 3), ([], 2)]
        case .app, .toss: return me.nearby == nil && me.nextSlot == nil && me.tool == nil ? [([], 6)] : [(.app, 3), ([], 6)]
        case .cast: return me.tool == nil ? [(.app, 3), ([], 6)] : [(.app, 24), ([], 6)]
        case .power: return me.energy >= 100 ? [(.power, 3), ([], 6)] : [([], 6)]
        }
    }
}

/// A fighter that plays like somebody, in a file of its own.
nonisolated struct Ghost: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// Whoever it is the ghost of, in their own words.
    var name: String
    var figure: String
    var outfit: String
    var apps: [AppSlot]
    var power: MacPower
    var habits: Habits
}
