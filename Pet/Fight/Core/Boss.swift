import simd

/// Somebody at the end of the arcade: an annoyance everyone knows, with a rule of its own.
nonisolated enum Boss: String, CaseIterable, Codable, Identifiable, Sendable {
    case inbox, tabs, meeting, update, monday
    var id: String { rawValue }

    var name: String {
        switch self {
        case .inbox: "The Inbox"
        case .tabs: "47 Tabs"
        case .meeting: "The Meeting"
        case .update: "The Update"
        case .monday: "Monday"
        }
    }

    var rule: String {
        switch self {
        case .inbox: "Recovers whenever you leave it alone, and mail keeps coming."
        case .tabs: "Comes back twice, faster every time."
        case .meeting: "Slow and endless. Stand still, and you are in it."
        case .update: "Restarting in 40 seconds. Win before it does."
        case .monday: "Unfairly strong. Only on Mondays."
        }
    }

    /// Who plays it.
    var figure: String {
        switch self {
        case .inbox: "aj"
        case .tabs: "michelle"
        case .meeting: "copzombie"
        case .update: "ninja"
        case .monday: "kachujin"
        }
    }

    /// `weekday` counts from Sunday, which is 1.
    static func available(weekday: Int) -> [Boss] { allCases.filter { $0 != .monday || weekday == 2 } }
}

/// What bosses do that nobody else may.
nonisolated extension Match {
    /// The boss is always on the right.
    private static var side: Int { 1 }

    mutating func runBoss(_ dt: Float) {
        guard let boss = rules.boss, phase == .fighting else { return }
        let b = Self.side, me = fighters[b], them = fighters[1 - b]
        sinceBossWasHurt = me.health < bossHealth - 0.01 ? 0 : sinceBossWasHurt + dt
        bossHealth = me.health
        switch boss {
        case .inbox:
            if sinceBossWasHurt > 3.2, !me.isBeaten { fighters[b].health = min(me.health + 1.9 * dt, 100) }
            bossClock += dt
            if bossClock > 9 {
                bossClock = 0
                pour(by: b)
            }
        case .meeting:
            // Anyone who stays where they are for too long ends up in it.
            bossClock = simd_length(them.velocity.flat) < 12 && them.isReady && them.status.trapped <= 0 ? bossClock + dt : max(bossClock - dt * 2, 0)
            if bossClock > 2.2 {
                bossClock = 0
                callMeeting(by: b)
            }
        case .tabs, .update, .monday: break
        }
    }

    /// How much a blow against the boss, or by it, counts.
    func bossShare(attacker i: Int) -> Float {
        guard let boss = rules.boss else { return 1 }
        switch boss {
        case .monday: return i == Self.side ? 1.16 : 0.8
        case .meeting: return i == Self.side ? 1.1 : 0.66
        case .update: return i == Self.side ? 0.72 : 1.04
        case .tabs: return i == Self.side ? 0.84 : 1.3
        case .inbox: return i == Self.side ? 0.7 : 1.16
        }
    }

    /// Whether the boss gets up once more instead of losing the round.
    mutating func bossComesBack(_ o: Int) -> Bool {
        guard rules.boss == .tabs, o == Self.side, bossLives > 0 else { return false }
        bossLives -= 1
        fighters[o].health = 62
        fighters[o].hurry *= 1.12
        return true
    }
}
