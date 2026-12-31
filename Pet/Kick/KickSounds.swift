import AVFoundation

/// Plays the sounds of a kick. Everything happens on its own queue: starting the audio hardware can take half a
/// second, and that must never hold up the animation.
nonisolated final class KickSounds: @unchecked Sendable {
    static let shared = KickSounds()

    /// The user's choice in the menu.
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: "playsSounds") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "playsSounds") }
    }

    #if DEBUG
    /// Goes through everything without making a noise, for tests.
    nonisolated(unsafe) static var isSilent = false
    #endif

    private enum Sound { case kick, crash, hook, whoosh, landing }

    private let queue = DispatchQueue(label: "pet.kick-sounds", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private let room = AVAudioUnitReverb()
    private var voices: [AVAudioPlayerNode] = []
    private var nextVoice = 0
    private var ready: [Sound: [AVAudioPCMBuffer]] = [:]
    private var stopTime = DispatchTime.now()
    private let format = AVAudioFormat(standardFormatWithSampleRate: SoundMaker.rate, channels: 1)

    /// Call when a kick begins, a second or so before the first sound is needed.
    func prepare() {
        guard Self.isOn else { return }
        queue.async { [self] in
            for sound in [Sound.kick, .crash, .crash, .crash, .hook, .whoosh, .landing] {
                make(sound, if: (ready[sound]?.count ?? 0) < (sound == .crash ? 3 : 1))
            }
            start()
        }
    }

    func kick() { play(.kick, volume: 1) }
    func whoosh() { play(.whoosh, volume: 1) }
    func hook() { play(.hook, volume: 1) }
    /// Here `force` runs from 0 to about 1.
    func landing(force: CGFloat) { play(.landing, volume: Float(min(max(force, 0.2), 1))) }
    func crash(force: CGFloat) { play(.crash, volume: Float(min(max(force, 0.15), 1))) }

    private func play(_ sound: Sound, volume: Float) {
        guard Self.isOn else { return }
        queue.async { [self] in
            make(sound, if: ready[sound]?.isEmpty != false)
            guard start(), let buffer = ready[sound]?.popLast() else { return }
            let voice = voices[nextVoice]
            nextVoice = (nextVoice + 1) % voices.count
            // Playing a voice that is not connected, or while nothing runs, ends the app. Both can happen when
            // headphones are plugged in or pulled out.
            guard engine.isRunning, !engine.outputConnectionPoints(for: voice, outputBus: 0).isEmpty else { return }
            voice.stop()
            voice.volume = volume
            voice.scheduleBuffer(buffer)
            voice.play()
            // Every sound is only played once, so have the next one ready.
            make(sound, if: true)
        }
    }

    private func make(_ sound: Sound, if isNeeded: Bool) {
        guard isNeeded, let format else { return }
        let samples = switch sound {
        case .kick: SoundMaker.kick(force: 1)
        case .crash: SoundMaker.crash(force: 1)
        case .hook: SoundMaker.hook()
        case .whoosh: SoundMaker.whoosh()
        case .landing: SoundMaker.landing()
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { buffer.floatChannelData?[0].update(from: base, count: samples.count) }
        }
        ready[sound, default: []].append(buffer)
    }

    @discardableResult
    private func start() -> Bool {
        if voices.isEmpty {
            // The room only has one input, so the voices are mixed first.
            engine.attach(mixer)
            engine.attach(room)
            room.loadFactoryPreset(.smallRoom)
            room.wetDryMix = 14
            engine.connect(mixer, to: room, format: format)
            engine.connect(room, to: engine.mainMixerNode, format: nil)
            NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.queue.async { self?.engine.stop() }
            }
            for _ in 0..<5 {
                let voice = AVAudioPlayerNode()
                engine.attach(voice)
                engine.connect(voice, to: mixer, format: format)
                voices.append(voice)
            }
        }
        // Let the hardware rest again once things have been quiet for a while.
        stopTime = .now() + 9
        queue.asyncAfter(deadline: stopTime) { [self] in if .now() >= stopTime { engine.stop() } }
        #if DEBUG
        engine.mainMixerNode.outputVolume = Self.isSilent ? 0 : 1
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
