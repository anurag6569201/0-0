/// Chance that can be repeated: the same seed always gives the same throws.
nonisolated struct Dice: RandomNumberGenerator, Codable, Hashable, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// From 0 up to 1.
    mutating func share() -> Float { Float(next() >> 40) / Float(1 << 24) }
    mutating func number(_ from: Float, _ to: Float) -> Float { from + (to - from) * share() }
    mutating func count(_ from: Int, _ to: Int) -> Int { from + Int(next() % UInt64(max(to - from + 1, 1))) }
    mutating func happens(_ chance: Float) -> Bool { share() < chance }

    /// Picks one, more often when it weighs more.
    mutating func pick<T>(_ choices: [(T, Float)]) -> T? {
        let sum = choices.reduce(Float(0)) { $0 + max($1.1, 0) }
        guard sum > 0 else { return nil }
        var at = share() * sum
        for (choice, weight) in choices where weight > 0 {
            at -= weight
            if at <= 0 { return choice }
        }
        return choices.last { $0.1 > 0 }?.0
    }
}
