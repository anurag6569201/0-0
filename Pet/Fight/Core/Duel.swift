/// Keeps a fight on two Macs in step.
///
/// Only buttons travel. Both sides play the same match, and it does the same thing everywhere. The other side's buttons come a
/// moment late, so until they are here it goes by what was held last. When that turns out to be wrong, it goes back to the last
/// moment that is certain and plays from there again, which takes less than a millisecond.
nonisolated struct Duel: Sendable {
    /// Every button counts this many steps later, on both sides. That hides most of the way there.
    static let delay = 2
    /// How far it may run ahead of what is certain.
    private static let most = 9

    /// What is shown.
    private(set) var now: Match
    /// Both sides' buttons are known up to here.
    private var sure: Match
    private(set) var tick = 0
    private(set) var sureTick = 0
    private var mine: [Int: Buttons] = [:]
    private var theirs: [Int: Buttons] = [:]
    private var lastOfTheirs: Buttons = []
    private var latestOfTheirs = -1
    private var sinceSkipped = 0
    /// How far each side is ahead of what it has heard from the other. The one that is further ahead waits.
    private var leadOfTheirs: Float = 0
    private var leadOfMine: Float = 0
    /// 0 on the left, 1 on the right.
    let side: Int
    /// Numbers that have to be the same on both Macs, by step.
    private(set) var checks: [Int: UInt64] = [:]
    /// Nothing has come for a while.
    private(set) var isHeldUp = false

    init(_ match: Match, side: Int) {
        (now, sure, self.side) = (match, match, side)
        // The first few steps have no buttons yet.
        for tick in 0..<Self.delay { mine[tick] = []; theirs[tick] = [] }
    }

    /// The round has to be called, once both are ready.
    var isWaiting: Bool { sure.phase == .waiting }

    mutating func begin(_ drawings: [Drawing?]) {
        guard isWaiting else { return }
        sure.begin(drawings)
        now = sure
        tick = sureTick
    }

    /// Changes both, before anything has begun.
    mutating func prepare(_ change: (inout Match) -> Void) { change(&sure); now = sure }

    mutating func hear(_ tick: Int, _ buttons: Buttons, lead: Int) {
        // Nothing from the past, and nothing absurd.
        guard tick >= sureTick, tick < sureTick + 600, theirs[tick] == nil else { return }
        theirs[tick] = buttons
        latestOfTheirs = max(latestOfTheirs, tick)
        leadOfTheirs += (Float(lead) - leadOfTheirs) * 0.1
    }

    /// One sixtieth of a second. Returns what has to be sent, and what has certainly happened.
    mutating func step(_ buttons: Buttons) -> (send: (tick: Int, buttons: Buttons, lead: Int)?, events: [FightEvent]) {
        var events: [FightEvent] = []
        confirm(&events)
        guard !isWaiting else { now = sure; tick = sureTick; isHeldUp = false; return (nil, events) }
        // Too far ahead of what is certain: waits. Further ahead than the other Mac: waits now and then, until both are level.
        isHeldUp = tick - sureTick >= Self.most
        sinceSkipped += 1
        let lead = min(max(tick - (latestOfTheirs - Self.delay), 0), 60)
        leadOfMine += (Float(lead) - leadOfMine) * 0.1
        if isHeldUp || (leadOfMine - leadOfTheirs) / 2 > 0.8 && sinceSkipped > 10 { sinceSkipped = 0; predict(); return (nil, events) }
        let target = tick + Self.delay
        var send: (Int, Buttons, Int)?
        if mine[target] == nil { mine[target] = buttons; send = (target, buttons, lead) }
        tick += 1
        predict()
        return (send, events)
    }

    private mutating func confirm(_ events: inout [FightEvent]) {
        while sureTick < tick, !isWaiting, let own = mine[sureTick], let other = theirs[sureTick] {
            sure.tick(side == 0 ? [own, other] : [other, own])
            events += sure.events
            lastOfTheirs = other
            mine[sureTick] = nil
            theirs[sureTick] = nil
            sureTick += 1
            if sureTick % 60 == 0 { checks[sureTick] = check(sure) }
        }
    }

    private mutating func predict() {
        now = sure
        guard !isWaiting else { return }
        for step in sureTick..<max(tick, sureTick) {
            let own = mine[step] ?? [], other = theirs[step] ?? lastOfTheirs
            now.tick(side == 0 ? [own, other] : [other, own])
            if now.phase == .waiting { break }
        }
    }

    mutating func forgetChecks(before tick: Int) { checks = checks.filter { $0.key >= tick } }

    private func check(_ match: Match) -> UInt64 {
        var sum: UInt64 = 1469598103934665603
        for one in match.fighters { for value in [one.health, one.energy, one.root.x, one.root.z, one.yaw] { sum = (sum ^ UInt64(value.bitPattern)) &* 1099511628211 } }
        return sum
    }
}

nonisolated extension Match {
    /// What a few short fights come to, always with the same buttons. Two Macs that do not agree on this cannot fight each other:
    /// the version, the recordings or the way they calculate is not the same.
    static func probe(_ kits: [FighterKit]) -> UInt64 {
        var sum: UInt64 = 1469598103934665603
        for pair in stride(from: 0, to: kits.count - 1, by: 2) {
            var match = Match([kits[pair], kits[pair + 1]], rules: Rules(width: 600)), brains = [Brain(.hard, seed: 5), Brain(.hard, seed: 9)]
            for _ in 0..<420 {
                let buttons = [brains[0].buttons(for: 0, in: match), brains[1].buttons(for: 1, in: match)]
                match.tick(buttons)
            }
            for one in match.fighters {
                let hand = one.body.place(.rightHand)
                for value in [one.health, one.energy, one.root.x, one.root.z, one.yaw, hand.x, hand.y, hand.z] { sum = (sum ^ UInt64(value.bitPattern)) &* 1099511628211 }
            }
        }
        return sum
    }
}
