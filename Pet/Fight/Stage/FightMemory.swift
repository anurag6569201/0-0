import simd

/// The last seconds of a fight, kept so that the end can be seen again.
nonisolated struct FightMemory: Sendable {
    struct Frame: Sendable {
        let fighters: [FighterPicture]
        let arena: Arena
        /// How fast time passed in the fight. It is held up for a moment when a heavy blow lands.
        var pace: Float = 1
        /// What could be heard for the first time.
        var sounds: [FightSounds.Cue] = []
        /// Blows that shook something loose.
        var bursts: [Spray.Burst] = []
    }

    /// One for every sixtieth of a second.
    var frames: [Frame] = []
    /// When the deciding blow landed.
    var knockout = 0
    var winner = 0
    var figures: [Figure] = []
    var outfits: [Outfit] = []
    var loadouts: [Fighter.Loadout] = []
}
