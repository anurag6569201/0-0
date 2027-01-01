import AVFoundation

/// The sounds of a fight: recorded ones, put together by `Tools/sounds/make.py`, and a few made from scratch. Several of each are
/// ready before the first blow, so nothing ever waits.
///
/// Everything happens on a queue of its own, like in `KickSounds`.
nonisolated final class FightSounds: @unchecked Sendable {
    static let shared = FightSounds()

    enum Sound: Hashable, CaseIterable, Sendable {
        case lightPunch, punch, hardPunch, kick, hardKick, guarded, hardGuarded, bodyFall, step, swing, hardSwing, bell, wood, page, glass, whoosh, boom
        // Somebody who calls the rounds.
        case roundOne, roundTwo, roundThree, roundFour, roundFive, finalRound, fight, time, draw, winner

        /// What the recordings are called, without their numbers.
        private var file: String? {
            switch self {
            case .lightPunch: "punch-light"
            case .punch: "punch"
            case .hardPunch: "punch-hard"
            case .kick: "kick"
            case .hardKick: "kick-hard"
            case .guarded: "block"
            case .hardGuarded: "block-hard"
            case .bodyFall: "fall"
            case .step: "step"
            case .swing: "swing"
            case .hardSwing: "swing-hard"
            case .wood: "wood"
            case .page: "page"
            case .bell, .whoosh, .boom, .glass: nil
            case .roundOne: "call-round-1"
            case .roundTwo: "call-round-2"
            case .roundThree: "call-round-3"
            case .roundFour: "call-round-4"
            case .roundFive: "call-round-5"
            case .finalRound: "call-round-final"
            case .fight: "call-fight"
            case .time: "call-time"
            case .draw: "call-draw"
            case .winner: "call-winner"
            }
        }

        /// A voice. It is not heard twice at once, and is never higher or lower than it was spoken.
        var isCall: Bool { file?.hasPrefix("call-") ?? false }

        static func round(_ number: Int) -> Sound? {
            let all: [Sound] = [.roundOne, .roundTwo, .roundThree, .roundFour, .roundFive]
            return all.indices.contains(number - 1) ? all[number - 1] : nil
        }

        /// Every recording of it.
        fileprivate var recordings: [[Float]] {
            guard let file else { return [] }
            let names = isCall ? ["fight-\(file)"] : (1...12).map { "fight-\(file)-\($0)" }
            return names.compactMap { Bundle.main.url(forResource: $0, withExtension: "flac") }.compactMap(Self.read)
        }

        private static func read(_ url: URL) -> [Float]? {
            guard let source = try? AVAudioFile(forReading: url), source.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(source.length)),
                  (try? source.read(into: buffer)) != nil, let first = buffer.floatChannelData?[0] else { return nil }
            return Array(UnsafeBufferPointer(start: first, count: Int(buffer.frameLength)))
        }

        /// The same a little higher or lower, the way no two blows sound alike.
        fileprivate static func turned(_ samples: [Float], by pitch: Float) -> [Float] {
            guard samples.count > 2, pitch > 0 else { return samples }
            return (0..<Int(Float(samples.count - 2) / pitch)).map { n in
                let at = Float(n) * pitch, whole = Int(at), part = at - Float(whole)
                return samples[whole] * (1 - part) + samples[whole + 1] * part
            }
        }

        /// What is kept ready.
        fileprivate func bank() -> [[Float]] {
            let recorded = recordings
            if isCall { return recorded }
            if recorded.isEmpty { return (0..<(self == .bell || self == .boom ? 1 : 3)).map { _ in made() } }
            return recorded.flatMap { one in [Self.turned(one, by: .random(in: 0.94...0.99)), Self.turned(one, by: .random(in: 1.01...1.06))] }
        }

        /// A new one every time, a little different from the last.
        func make() -> [Float] {
            guard let one = recordings.randomElement() else { return made() }
            return isCall ? one : Self.turned(one, by: .random(in: 0.95...1.05))
        }

        /// Made from scratch, for what nobody has recorded.
        func made() -> [Float] {
            switch self {
            case .lightPunch: SoundMaker.strike(force: 0.45, isLeg: false)
            case .punch: SoundMaker.strike(force: 0.9, isLeg: false)
            case .hardPunch: SoundMaker.strike(force: 1.4, isLeg: false)
            case .kick: SoundMaker.strike(force: 1.1, isLeg: true)
            case .hardKick: SoundMaker.strike(force: 1.7, isLeg: true)
            case .guarded: SoundMaker.guarded(force: 0.6)
            case .hardGuarded: SoundMaker.guarded(force: 1.4)
            case .bodyFall: SoundMaker.bodyFall(force: 0.9)
            case .step: SoundMaker.footstep()
            case .swing: SoundMaker.swing(force: 0.4)
            case .hardSwing: SoundMaker.swing(force: 1.2)
            case .bell: SoundMaker.bell()
            case .wood, .page: SoundMaker.knock()
            case .glass: SoundMaker.crash(force: 0.8)
            case .whoosh: SoundMaker.whoosh()
            case .boom: SoundMaker.boom()
            default: []
            }
        }
    }

    /// One sound, how loud it was, and where: from -1 on the left of the screen to 1 on the right.
    struct Cue: Sendable {
        let sound: Sound
        let volume: Float
        let place: Float
    }

    private let queue = DispatchQueue(label: "pet.fight-sounds", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private let room = AVAudioUnitReverb()
    /// Takes the high notes away while time is slow, as if one were under water.
    private let filter = AVAudioUnitEQ(numberOfBands: 1)
    /// Keeps several hard blows at once from distorting.
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_PeakLimiter, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
    ))
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    private var bank: [Sound: [AVAudioPCMBuffer]] = [:]
    private var last: [Sound: Int] = [:]
    private let format = AVAudioFormat(standardFormatWithSampleRate: SoundMaker.rate, channels: 1)

    /// Call when a fight is being set up.
    func prepare() {
        guard KickSounds.isOn else { return }
        queue.async { [self] in
            for sound in Sound.allCases where bank[sound] == nil { bank[sound] = sound.bank().compactMap(buffer) }
            start()
        }
    }

    func play(_ cue: Cue) { play(cue.sound, volume: cue.volume, at: cue.place) }

    func play(_ sound: Sound, volume: Float = 1, at place: Float = 0) {
        guard KickSounds.isOn else { return }
        queue.async { [self] in
            if bank[sound] == nil { bank[sound] = sound.bank().compactMap(buffer) }
            guard let all = bank[sound], !all.isEmpty, start() else { return }
            // Never the same one twice in a row.
            var index = Int.random(in: 0..<all.count)
            if all.count > 1, index == last[sound] { index = (index + 1) % all.count }
            last[sound] = index
            let voice = voices[nextVoice]
            nextVoice = (nextVoice + 1) % voices.count
            guard engine.isRunning, !engine.outputConnectionPoints(for: voice, outputBus: 0).isEmpty else { return }
            voice.stop()
            voice.volume = min(max(volume, 0), 1)
            voice.pan = min(max(place, -1), 1) * 0.55
            voice.scheduleBuffer(all[index])
            voice.play()
        }
    }

    /// How far away everything sounds: 0 is as usual, and 1 is deep and dull.
    func muffle(_ much: Float) {
        queue.async { [self] in
            guard !voices.isEmpty else { return }
            filter.bands[0].bypass = much < 0.01
            // By octaves, the way ears hear it.
            filter.bands[0].frequency = 18_000 * pow(420 / 18_000, min(max(much, 0), 1))
            room.wetDryMix = 11 + 26 * much
        }
    }

    /// Lets the audio hardware rest.
    func stop() { queue.async { [self] in engine.stop() } }

    private func buffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, let format, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in if let base = source.baseAddress { buffer.floatChannelData?[0].update(from: base, count: samples.count) } }
        return buffer
    }

    @discardableResult
    private func start() -> Bool {
        if voices.isEmpty {
            engine.attach(mixer)
            engine.attach(room)
            engine.attach(limiter)
            engine.attach(filter)
            filter.bands[0].filterType = .lowPass
            filter.bands[0].bypass = true
            room.loadFactoryPreset(.mediumRoom)
            room.wetDryMix = 11
            engine.connect(mixer, to: room, format: nil)
            engine.connect(room, to: filter, format: nil)
            engine.connect(filter, to: limiter, format: nil)
            engine.connect(limiter, to: engine.mainMixerNode, format: nil)
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.queue.async { self?.engine.stop() }
            }
            for _ in 0..<14 {
                let voice = AVAudioPlayerNode()
                engine.attach(voice)
                engine.connect(voice, to: mixer, format: format)
                voices.append(voice)
            }
        }
        #if DEBUG
        engine.mainMixerNode.outputVolume = KickSounds.isSilent ? 0 : 1
        #endif
        if engine.isRunning { return true }
        do {
            try engine.start()
            return true
        } catch {
            return false
        }
    }
}
