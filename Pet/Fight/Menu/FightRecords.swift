import Foundation

/// Who has beaten whom. It stays on this Mac.
struct FightRecords: Codable, Equatable {
    struct Tally: Codable, Equatable {
        var won = 0
        var lost = 0
        var played: Int { won + lost }
    }

    /// For each pair of characters, in alphabetical order, how often the first one won.
    private var pairs: [String: Tally] = [:]
    /// How the person at this Mac has done with each character.
    private(set) var mine: [String: Tally] = [:]
    private(set) var streak = 0
    private(set) var longestStreak = 0
    /// Whoever won last. They stay champion until somebody beats them.
    private(set) var champion: String?
    /// The furthest anyone has come in the arcade, by skill.
    var arcade: [Int: Int] = [:]

    /// `person` is the side that somebody at this Mac played, if only one was.
    mutating func note(winner: String, loser: String, didPersonWin: Bool?, asCharacter person: String?) {
        let isFirst = winner < loser, key = [winner, loser].sorted().joined(separator: "-")
        var tally = pairs[key] ?? Tally()
        if isFirst { tally.won += 1 } else { tally.lost += 1 }
        pairs[key] = tally
        if champion == nil || champion == loser { champion = winner }
        guard let didPersonWin, let person else { return }
        var own = mine[person] ?? Tally()
        if didPersonWin { own.won += 1; streak += 1 } else { own.lost += 1; streak = 0 }
        longestStreak = max(longestStreak, streak)
        mine[person] = own
    }

    /// How often the first one has won and lost against the second one.
    func between(_ one: String, _ other: String) -> Tally {
        let tally = pairs[[one, other].sorted().joined(separator: "-")] ?? Tally()
        return one < other ? tally : Tally(won: tally.lost, lost: tally.won)
    }

    private static let key = "dockFightRecords"
    static func load() -> FightRecords { FightStore.read(FightRecords.self, key) ?? FightRecords() }
    func keep() { FightStore.keep(self, Self.key) }
}
