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

    private mutating func air(level: Double) {
        var low = 0.0, band = 0.0
        let length = Double(samples.count) / Self.rate
        add(at: 0, seconds: length) { t in
            let shape = pow(sin(.pi * min(t / length, 1)), 2.4), pitch = 380 + 900 * shape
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
