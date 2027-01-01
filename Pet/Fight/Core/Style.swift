import simd

/// What a player asks for, as buttons that are held down.
nonisolated struct Buttons: OptionSet, Codable, Hashable, Sendable {
    let rawValue: UInt16
    static let left = Buttons(rawValue: 1), right = Buttons(rawValue: 2), up = Buttons(rawValue: 4), down = Buttons(rawValue: 8)
    static let punch = Buttons(rawValue: 16), kick = Buttons(rawValue: 32), app = Buttons(rawValue: 64), power = Buttons(rawValue: 128)
    /// A number from 1 to 9, for choosing an app.
    static func pick(_ number: Int) -> Buttons { Buttons(rawValue: UInt16(min(max(number, 0), 9)) << 8) }
    var number: Int? { let number = Int(rawValue >> 8) & 15; return (1...9).contains(number) ? number : nil }
}

/// A button together with where the player was pushing, as seen from the fighter.
nonisolated struct Command: Hashable, Sendable {
    enum Button: Int, CaseIterable, Sendable { case punch, kick }
    enum Heading: Int, CaseIterable, Sendable {
        case still, forward, back, down
        /// Out of a dash, and out of a sidestep.
        case dash, aside
    }
    let heading: Heading
    let button: Button
}

/// How someone fights. Everyone is different, and nobody is stronger.
nonisolated struct Style: Sendable {
    let title: String
    let summary: String
    /// Centimetres a second.
    let walk: Float
    let retreat: Float
    let dash: Float
    /// Above 1 is faster, hits harder, and takes more.
    let quickness: Float
    let power: Float
    let toughness: Float
    /// Where they like to fight when the computer plays them: 0 is at the end of the legs, 1 is where the fists are.
    let nearness: Float
    let moves: [Command: Blow.ID]
    /// What can follow straight after a blow.
    let strings: [Blow.ID: [Command.Button: Blow.ID]]

    private init(
        _ title: String, _ summary: String, walk: Float, retreat: Float, dash: Float, quickness: Float, power: Float, toughness: Float, nearness: Float,
        punch: [Command.Heading: Blow.ID], kick: [Command.Heading: Blow.ID], strings: [Blow.ID: [Command.Button: Blow.ID]]
    ) {
        (self.title, self.summary, self.walk, self.retreat, self.dash) = (title, summary, walk, retreat, dash)
        (self.quickness, self.power, self.toughness, self.nearness, self.strings) = (quickness, power, toughness, nearness, strings)
        moves = Dictionary(uniqueKeysWithValues: punch.map { (Command(heading: $0, button: .punch), $1) } + kick.map { (Command(heading: $0, button: .kick), $1) })
    }

    /// Every blow this fighter has.
    var blows: Set<Blow.ID> { Set(moves.values).union(strings.values.flatMap(\.values)) }

    static func of(_ figure: String) -> Style { all[figure] ?? all["kachujin"]! }

    private static let all: [String: Style] = [
        "jackie": Style(
            "Capoeira", "Kicks from every angle, and never where you aimed.", walk: 138, retreat: 112, dash: 345, quickness: 1, power: 0.94, toughness: 0.93, nearness: 0.2,
            punch: [.still: .jab, .forward: .elbow, .back: .backfist, .down: .bodyBlow, .dash: .elbow, .aside: .backfist],
            kick: [.still: .highKick, .forward: .pushKick, .back: .spinningCrescent, .down: .sweep, .dash: .flyingKick, .aside: .heelWheel],
            strings: [.jab: [.punch: .cross, .kick: .snapKick], .cross: [.kick: .highKick], .elbow: [.kick: .knee], .sweep: [.kick: .heelWheel], .snapKick: [.kick: .pushKick]]
        ),
        "michelle": Style(
            "Street Dance", "Light on her feet, with long legs and low sweeps.", walk: 142, retreat: 118, dash: 350, quickness: 1.03, power: 0.92, toughness: 0.91, nearness: 0.3,
            punch: [.still: .jab, .forward: .hook, .back: .backfist, .down: .bodyBlow, .dash: .palm, .aside: .hook],
            kick: [.still: .snapKick, .forward: .sideKick, .back: .spinningBackKick, .down: .longSweep, .dash: .flyingKick, .aside: .crescent],
            strings: [.jab: [.punch: .cross, .kick: .snapKick], .cross: [.punch: .hook, .kick: .crescent], .snapKick: [.kick: .sideKick], .hook: [.kick: .snapKick]]
        ),
        "aj": Style(
            "Boxing", "Fast hands and long combinations. Keep him at a distance.", walk: 146, retreat: 120, dash: 340, quickness: 1.04, power: 1.07, toughness: 1.08, nearness: 1,
            punch: [.still: .jab, .forward: .uppercut, .back: .hook, .down: .bodyBlow, .dash: .cross, .aside: .hook],
            kick: [.still: .lowKick, .forward: .pushKick, .back: .roundhouse, .down: .lowKick, .dash: .knee, .aside: .roundhouse],
            strings: [.jab: [.punch: .cross, .kick: .lowKick], .cross: [.punch: .hook, .kick: .roundhouse], .hook: [.punch: .uppercut], .bodyBlow: [.punch: .hook], .lowKick: [.punch: .cross]]
        ),
        "ninja": Style(
            "Shadow", "Quick in, quick out. Hits hard from strange angles.", walk: 152, retreat: 130, dash: 385, quickness: 1.05, power: 0.95, toughness: 0.92, nearness: 0.4,
            punch: [.still: .jab, .forward: .palm, .back: .backfist, .down: .bodyBlow, .dash: .elbow, .aside: .backfist],
            kick: [.still: .sideKick, .forward: .stepHighKick, .back: .spinningBackKick, .down: .sweep, .dash: .flyingKick, .aside: .heelWheel],
            strings: [.jab: [.punch: .cross, .kick: .sideKick], .cross: [.kick: .highKick], .palm: [.kick: .snapKick], .sweep: [.kick: .spinningBackKick]]
        ),
        "kachujin": Style(
            "Empty Hand", "Balanced and exact. Good at every distance.", walk: 134, retreat: 112, dash: 340, quickness: 0.99, power: 1.03, toughness: 1.05, nearness: 0.5,
            punch: [.still: .jab, .forward: .elbow, .back: .palm, .down: .bodyBlow, .dash: .elbow, .aside: .backfist],
            kick: [.still: .roundhouse, .forward: .sideKick, .back: .crescent, .down: .lowKick, .dash: .flyingKick, .aside: .spinningBackKick],
            strings: [.jab: [.punch: .cross, .kick: .snapKick], .cross: [.punch: .elbow, .kick: .roundhouse], .elbow: [.kick: .knee], .lowKick: [.kick: .roundhouse]]
        ),
        "copzombie": Style(
            "Relentless", "Slow, heavy, and very hard to stop.", walk: 112, retreat: 88, dash: 285, quickness: 0.92, power: 1.28, toughness: 1.4, nearness: 0.55,
            punch: [.still: .swipe, .forward: .slam, .back: .hook, .down: .bodyBlow, .dash: .slam, .aside: .swipeBack],
            kick: [.still: .pushKick, .forward: .knee, .back: .roundhouse, .down: .lowKick, .dash: .pushKick, .aside: .roundhouse],
            strings: [.swipe: [.punch: .swipeBack, .kick: .knee], .swipeBack: [.punch: .slam, .kick: .pushKick], .knee: [.punch: .slam], .lowKick: [.punch: .swipe]]
        ),
    ]
}
