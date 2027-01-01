import AVFoundation

/// What can be heard in a clip: the sounds of the fight, at the moments the pictures show them. Where time is slow, they are
/// deeper and longer as well.
nonisolated struct ClipSound: Sendable {
    /// Left and right in turn.
    private let samples: [Float]

    static func track(of memory: FightMemory, seconds: Double) -> ClipSound {
        let clock = ReplayClock(memory)
        return mix(memory.frames.enumerated().flatMap { index, frame -> [Heard] in
            guard !frame.sounds.isEmpty, let moment = clock.moment(of: index) else { return [] }
            // Nobody calls out a winner in slow motion.
            return frame.sounds.filter { !$0.sound.isCall }.map { Heard(cue: $0, time: moment.time, speed: moment.speed) }
        }, seconds: seconds)
    }

    struct Heard: Sendable {
        let cue: FightSounds.Cue
        let time: Double
        var speed = 1.0
    }

    static func mix(_ heard: [Heard], seconds: Double) -> ClipSound {
        let rate = SoundMaker.rate, count = Int(seconds * rate)
        var left = [Float](repeating: 0, count: count), right = left
        for one in heard {
            let cue = one.cue, source = cue.sound.make(), start = Int(one.time * rate), pitch = max(one.speed, 0.25).squareRoot(), length = Int(Double(source.count - 1) / pitch)
            // As loud on both sides together, wherever it is.
            let turn = (min(max(cue.place, -1), 1) * 0.55 + 1) * .pi / 4, sides = (cos(turn) * 1.3 * cue.volume, sin(turn) * 1.3 * cue.volume)
            for n in 0..<max(min(length, count - start), 0) {
                let at = Double(n) * pitch, whole = Int(at), part = Float(at - Double(whole)), value = source[whole] * (1 - part) + source[whole + 1] * part
                left[start + n] += value * sides.0
                right[start + n] += value * sides.1
            }
        }
        // The room they fight in: a few early echoes, different on each side.
        for (delay, much) in [(0.019, Float(0.16)), (0.031, 0.11), (0.047, 0.075), (0.071, 0.05)] {
            let a = Int(delay * rate), b = Int(delay * 1.13 * rate)
            for n in stride(from: count - 1, through: b, by: -1) { left[n] += right[n - a] * much; right[n] += left[n - b] * much * 0.8 }
        }
        // Never too loud, and no click at the end.
        let fade = Int(0.25 * rate)
        let samples = (0..<count).flatMap { n -> [Float] in let out = min(Float(count - n) / Float(fade), 1); return [tanh(left[n] * 1.1) * out, tanh(right[n] * 1.1) * out] }
        return ClipSound(samples: samples)
    }

    #if DEBUG
    func write(to url: URL) throws {
        let form: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SoundMaker.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16]
        let file = try AVAudioFile(forWriting: url, settings: form), count = samples.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        for n in 0..<count { for side in 0..<2 { buffer.floatChannelData?[side][n] = samples[n * 2 + side] } }
        try file.write(from: buffer)
    }
    #endif

    /// A part of it in the form a film wants.
    func piece(from time: Double, seconds: Double) -> CMSampleBuffer? {
        let first = Int((time * SoundMaker.rate).rounded()), count = min(Int((seconds * SoundMaker.rate).rounded()), samples.count / 2 - first)
        guard count > 0 else { return nil }
        var form = AudioStreamBasicDescription(
            mSampleRate: SoundMaker.rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var description: CMAudioFormatDescription?, block: CMBlockBuffer?, result: CMSampleBuffer?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &form, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        let bytes = count * 8
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let description, let block else { return nil }
        let isCopied = samples.withUnsafeBufferPointer { CMBlockBufferReplaceDataBytes(with: $0.baseAddress! + first * 2, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        guard isCopied == noErr else { return nil }
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: description, sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: CMTimeScale(SoundMaker.rate)), packetDescriptions: nil, sampleBufferOut: &result
        )
        return result
    }
}
