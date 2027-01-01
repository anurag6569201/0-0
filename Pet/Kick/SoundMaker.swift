import Foundation

/// Makes the sounds of a kick from scratch, so no two are quite the same.
///
/// Breaking glass is a sharp crack and a rush of splinters, with pieces that ring briefly at a few unrelated high
/// pitches. The settings were tuned until the sound classifier of macOS heard "glass breaking". With fewer
/// splinters or longer rings it hears wind chimes.
nonisolated struct SoundMaker {
    static let rate = 44_100.0
    private(set) var samples: [Float]

    init(seconds: Double) {
        samples = Array(repeating: 0, count: Int(seconds * Self.rate))
    }

    /// A foot against a large pane, which breaks. `force` is about 1 for a kick.
    static func kick(force: Double) -> [Float] {
        var sound = SoundMaker(seconds: 1.8)
        sound.thump(at: 0, from: 165, to: 62, decay: 0.075, level: 0.42)
        sound.crack(at: 0.003, level: 0.46, bursts: 7)
        sound.rush(at: 0.004, decay: 0.24, level: 0.46)
        sound.shower(at: 0.01, pieces: 72, spread: 0.27, lowest: 2400, level: 0.34)
        return sound.finished(peak: 0.6 * min(force, 1.3))
    }

    /// A whole window coming down on the floor.
    static func crash(force: Double) -> [Float] {
        var sound = SoundMaker(seconds: 2.4)
        sound.thump(at: 0, from: 110, to: 44, decay: 0.13, level: 0.6)
        sound.crack(at: 0.002, level: 0.6, bursts: 11)
        sound.rush(at: 0.004, decay: 0.3, level: 0.5)
        sound.shower(at: 0.01, pieces: 130, spread: 0.34, lowest: 2000, level: 0.36)
        return sound.finished(peak: 0.68 * min(max(force, 0.3), 1.2))
    }

    /// Steel biting into glass.
    static func hook() -> [Float] {
        var sound = SoundMaker(seconds: 1.3)
        for (pitch, level) in [(830.0, 0.3), (1390, 0.25), (2270, 0.2), (3610, 0.12)] {
            sound.ring(at: 0, pitch: pitch * .random(in: 0.97...1.03), decay: 60 / pitch, level: level)
        }
        sound.crack(at: 0.002, level: 0.4, bursts: 4)
        sound.rush(at: 0.004, decay: 0.15, level: 0.34)
        sound.shower(at: 0.015, pieces: 40, spread: 0.2, lowest: 2600, level: 0.3)
        return sound.finished(peak: 0.4)
    }

    /// Two feet landing, one just after the other.
    static func landing() -> [Float] {
        var sound = SoundMaker(seconds: 0.5)
        sound.thump(at: 0, from: 135, to: 56, decay: 0.05, level: 0.8)
        sound.thump(at: .random(in: 0.025...0.045), from: 150, to: 62, decay: 0.045, level: 0.5)
        return sound.finished(peak: 0.5)
    }

    /// Something fast moving through the air.
    static func whoosh() -> [Float] {
        var sound = SoundMaker(seconds: 0.36)
        sound.air(level: 1)
        return sound.finished(peak: 0.12)
    }

    // MARK: - Fighting

    /// A fist or a foot against a body: a short slap on top of a deep knock. Harder ones are lower and longer.
    static func strike(force: Double, isLeg: Bool) -> [Float] {
        var sound = SoundMaker(seconds: 0.6)
        let deep = isLeg ? 92.0 : 118.0
        sound.thump(at: 0, from: deep * .random(in: 1.5...1.9), to: deep * .random(in: 0.42...0.5), decay: 0.042 + 0.038 * force, level: 0.55 + 0.25 * force)
        sound.cloth(at: 0, decay: 0.011 + 0.006 * force, brightness: isLeg ? 0.3 : 0.42, level: 0.75)
        sound.cloth(at: 0.012, decay: 0.045, brightness: 0.1, level: 0.5 * force)
        return sound.finished(peak: min(0.3 + 0.22 * force, 0.66))
    }

    /// The same on a pair of raised arms: drier, with no depth to it.
    static func guarded(force: Double) -> [Float] {
        var sound = SoundMaker(seconds: 0.32)
        sound.thump(at: 0, from: 260, to: 132, decay: 0.022, level: 0.5)
        sound.cloth(at: 0, decay: 0.014, brightness: 0.24, level: 0.9)
        sound.cloth(at: .random(in: 0.01...0.02), decay: 0.02, brightness: 0.14, level: 0.5)
        return sound.finished(peak: min(0.2 + 0.13 * force, 0.42))
    }

    /// A whole body coming down flat.
    static func bodyFall(force: Double) -> [Float] {
        var sound = SoundMaker(seconds: 0.95)
        sound.thump(at: 0, from: 96, to: 36, decay: 0.12, level: 0.9)
        sound.cloth(at: 0, decay: 0.05, brightness: 0.12, level: 0.7)
        sound.thump(at: .random(in: 0.06...0.11), from: 120, to: 52, decay: 0.06, level: 0.45)
        sound.cloth(at: .random(in: 0.1...0.16), decay: 0.09, brightness: 0.07, level: 0.35)
        return sound.finished(peak: min(0.26 + 0.3 * force, 0.62))
    }

    /// The ball of a foot on the floor, with a little scrape.
    static func footstep() -> [Float] {
        var sound = SoundMaker(seconds: 0.18)
        sound.thump(at: 0, from: 170, to: 82, decay: 0.017, level: 0.5)
        sound.cloth(at: 0.004, decay: .random(in: 0.018...0.04), brightness: .random(in: 0.2...0.34), level: 0.4)
        return sound.finished(peak: 0.1)
    }

    /// An arm or a leg through the air. A bigger one is slower and lower.
    static func swing(force: Double) -> [Float] {
        var sound = SoundMaker(seconds: 0.2 + 0.09 * force)
        sound.air(level: 1, from: 620 - 170 * force, rise: 1250 - 380 * force)
        return sound.finished(peak: 0.06 + 0.045 * force)
    }

    /// Something hard and light, such as an app tile, hitting or landing.
    static func knock() -> [Float] {
        var sound = SoundMaker(seconds: 0.5)
        sound.thump(at: 0, from: 310, to: 190, decay: 0.03, level: 0.5)
        for (pitch, level) in [(523.0, 0.3), (1170, 0.22), (1960, 0.14)] { sound.ring(at: 0, pitch: pitch * .random(in: 0.95...1.05), decay: 34 / pitch, level: level) }
        sound.cloth(at: 0, decay: 0.01, brightness: 0.5, level: 0.5)
        return sound.finished(peak: 0.34)
    }

    /// A very deep blow that is felt more than heard.
    static func boom() -> [Float] {
        var sound = SoundMaker(seconds: 1.7)
        sound.thump(at: 0, from: 92, to: 31, decay: 0.3, level: 1)
        sound.cloth(at: 0, decay: 0.16, brightness: 0.05, level: 0.8)
        return sound.finished(peak: 0.68)
    }

    /// A brass bell struck once. The parts of a bell are not in tune with each other.
    static func bell() -> [Float] {
        var sound = SoundMaker(seconds: 2.6)
        for (ratio, level, decay) in [(0.5, 0.35, 1.1), (1, 1, 0.8), (1.19, 0.42, 0.62), (1.5, 0.34, 0.5), (2, 0.5, 0.42), (2.66, 0.28, 0.3), (3.35, 0.2, 0.2), (4.1, 0.14, 0.14)] {
            sound.ring(at: 0, pitch: 842 * ratio * .random(in: 0.998...1.002), decay: decay, level: level)
        }
        sound.crack(at: 0, level: 0.18, bursts: 1)
        return sound.finished(peak: 0.34)
    }

    // MARK: - Ingredients

    private mutating func add(at start: Double, seconds: Double, _ value: (Double) -> Double) {
        let first = max(Int(start * Self.rate), 0), last = min(first + Int(seconds * Self.rate), samples.count)
        guard first < last else { return }
        for index in first..<last { samples[index] += Float(value(Double(index - first) / Self.rate)) }
    }

    private mutating func thump(at start: Double, from high: Double, to low: Double, decay: Double, level: Double) {
        var phase = 0.0
        add(at: start, seconds: decay * 7) { t in
            phase += 2 * .pi * (low + (high - low) * exp(-t / 0.028)) / Self.rate
            return sin(phase) * exp(-t / decay) * min(t / 0.0015, 1) * level
        }
        // The slap of a flat sole.
        var smooth = 0.0
        add(at: start, seconds: 0.07) { t in
            smooth += (.random(in: -1...1) - smooth) * 0.16
            return smooth * exp(-t / 0.011) * level * 1.5
        }
    }

    /// Short bursts of noise that crowd together at the start.
    private mutating func crack(at start: Double, level: Double, bursts: Int) {
        for burst in 0..<bursts {
            let time = start + (burst == 0 ? 0 : 0.055 * pow(.random(in: 0...1), 2.2)), decay = Double.random(in: 0.002...0.009)
            let loud = level * (burst == 0 ? 1 : .random(in: 0.25...0.8))
            var before = 0.0, high = 0.0
            add(at: time, seconds: decay * 7) { t in
                let noise = Double.random(in: -1...1)
                high = 0.82 * (high + noise - before)
                before = noise
                return high * exp(-t / decay) * loud * 0.8
            }
        }
    }

    /// Splinters too small and too many to hear one by one.
    private mutating func rush(at start: Double, decay: Double, level: Double) {
        var before = 0.0, high = 0.0
        add(at: start, seconds: decay * 6) { t in
            let noise = Double.random(in: -1...1)
            high = 0.75 * (high + noise - before)
            before = noise
            return high * exp(-t / decay) * level * .random(in: 0.6...1)
        }
    }

    /// Larger pieces ringing, most of them early.
    private mutating func shower(at start: Double, pieces: Int, spread: Double, lowest: Double, level: Double) {
        for _ in 0..<pieces {
            let time = -log(.random(in: 0.02...1)) * spread
            let loud = level * pow(.random(in: 0.12...1), 3.1) * exp(-time / (spread * 2.4))
            for part in 0..<5 {
                let pitch = lowest * pow(14_500 / lowest, .random(in: 0...1))
                ring(at: start + time, pitch: pitch, decay: 50 * .random(in: 0.4...1.6) / pitch, level: loud / (1 + Double(part) * 0.35))
            }
            // One edge scraping along another.
            var before = 0.0, high = 0.0
            add(at: start + time, seconds: 0.038) { t in
                let noise = Double.random(in: -1...1)
                high = 0.7 * (high + noise - before)
                before = noise
                return high * exp(-t / 0.0064) * loud * 0.31
            }
        }
    }

    private mutating func ring(at start: Double, pitch: Double, decay: Double, level: Double) {
        guard pitch < 17_000 else { return }
        let phase = Double.random(in: 0...(2 * .pi)), step = 2 * .pi * pitch
        add(at: start, seconds: decay * 6.5) { t in sin(phase + step * t) * exp(-t / decay) * min(t / 0.0004, 1) * level }
    }

    /// A burst of noise without the sharp edge: cloth, skin, or a sole. More `brightness` lets more of the top through.
    private mutating func cloth(at start: Double, decay: Double, brightness: Double, level: Double) {
        var smooth = 0.0, smoother = 0.0
        add(at: start, seconds: decay * 7) { t in
            smooth += (.random(in: -1...1) - smooth) * brightness
            smoother += (smooth - smoother) * min(brightness * 2, 0.9)
            return smoother * exp(-t / decay) * min(t / 0.0006, 1) * level / sqrt(brightness)
        }
    }

    private mutating func air(level: Double, from base: Double = 380, rise: Double = 900) {
        var low = 0.0, band = 0.0
        let length = Double(samples.count) / Self.rate
        add(at: 0, seconds: length) { t in
            let shape = pow(sin(.pi * min(t / length, 1)), 2.4), pitch = base + rise * shape
            let step = 2 * sin(.pi * pitch / Self.rate), noise = Double.random(in: -1...1)
            band += step * (noise - low - 0.7 * band)
            low += step * band
            return band * shape * level
        }
    }

    /// Rounds off the loudest peaks and sets the level.
    private func finished(peak: Double) -> [Float] {
        let drive: Float = 1.5
        let loudest = max(samples.map(abs).max() ?? 1, 0.001)
        let soft = samples.map { tanh($0 / loudest * drive) / tanh(drive) }
        let end = soft.count - 1, fade = min(2200, soft.count)
        return soft.enumerated().map { index, value in value * Float(peak) * min(Float(end - index) / Float(fade), 1) }
    }
}
