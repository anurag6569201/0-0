import Accelerate
@preconcurrency import AVFoundation
import Foundation

// MARK: - Voice Server Models & Transport

public struct VoiceServerHealth: Codable, Equatable, Sendable {
    public let status: String
    public let grounderModel: String?
    public let grounderLoaded: Bool
    public let plannerModel: String?
    public let plannerLoaded: Bool
    public let sttReady: Bool
    public let ttsReady: Bool
    public let rssMB: Double?

    enum CodingKeys: String, CodingKey {
        case status
        case grounderModel = "grounder_model"
        case grounderLoaded = "grounder_loaded"
        case plannerModel = "planner_model"
        case plannerLoaded = "planner_loaded"
        case sttReady = "stt_ready"
        case ttsReady = "tts_ready"
        case rssMB = "rss_mb"
    }

    public init(
        status: String,
        grounderModel: String? = nil,
        grounderLoaded: Bool = false,
        plannerModel: String? = nil,
        plannerLoaded: Bool = false,
        sttReady: Bool = false,
        ttsReady: Bool = false,
        rssMB: Double? = nil
    ) {
        self.status = status
        self.grounderModel = grounderModel
        self.grounderLoaded = grounderLoaded
        self.plannerModel = plannerModel
        self.plannerLoaded = plannerLoaded
        self.sttReady = sttReady
        self.ttsReady = ttsReady
        self.rssMB = rssMB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        self.grounderModel = try c.decodeIfPresent(String.self, forKey: .grounderModel)
        self.grounderLoaded = try c.decodeIfPresent(Bool.self, forKey: .grounderLoaded) ?? false
        self.plannerModel = try c.decodeIfPresent(String.self, forKey: .plannerModel)
        self.plannerLoaded = try c.decodeIfPresent(Bool.self, forKey: .plannerLoaded) ?? false
        self.sttReady = try c.decodeIfPresent(Bool.self, forKey: .sttReady) ?? false
        self.ttsReady = try c.decodeIfPresent(Bool.self, forKey: .ttsReady) ?? false
        self.rssMB = try c.decodeIfPresent(Double.self, forKey: .rssMB)
    }
}

public struct VoiceTranscriptionResult: Codable, Equatable, Sendable {
    public let text: String
    public let latencyMs: Double

    enum CodingKeys: String, CodingKey {
        case text
        case latencyMs = "latency_ms"
    }

    public init(text: String, latencyMs: Double = 0) {
        self.text = text
        self.latencyMs = latencyMs
    }
}

public struct VoiceSynthesisResult: Equatable, Sendable {
    public let wavData: Data
    public let sampleRate: Double
    public let latencyMs: Double
    public let voice: String

    public init(wavData: Data, sampleRate: Double = 24_000, latencyMs: Double = 0, voice: String = "default") {
        self.wavData = wavData
        self.sampleRate = sampleRate
        self.latencyMs = latencyMs
        self.voice = voice
    }
}

public enum VoiceBridgeError: Error, LocalizedError, Sendable {
    case invalidEndpoint
    case httpStatus(Int, String)
    case emptyAudioPayload
    case invalidWAVFormat(String)
    case audioEngineUnavailable(String)
    case notRecording

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid local voice server endpoint URL."
        case .httpStatus(let code, let detail):
            return "Local voice server returned HTTP \(code): \(detail)"
        case .emptyAudioPayload:
            return "Voice server returned empty audio payload."
        case .invalidWAVFormat(let reason):
            return "Invalid WAV audio data: \(reason)"
        case .audioEngineUnavailable(let reason):
            return "AVAudioEngine unavailable: \(reason)"
        case .notRecording:
            return "Microphone recording is not active."
        }
    }
}

/// Pluggable HTTP transport so `VoiceBridge` can be tested offline without a live server.
public protocol VoiceHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionVoiceTransport: VoiceHTTPTransport, Sendable {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw VoiceBridgeError.httpStatus(-1, "Non-HTTP response")
        }
        return (data, http)
    }
}

// MARK: - Pure WAV Encoding/Decoding & vDSP Lip-Sync RMS Utilities

public enum VoiceAudioUtilities {
    /// Encodes normalized `[-1, 1]` mono Float32 PCM samples into a 16-bit PCM WAV container (for `/v1/stt`).
    public static func encodeMono16BitWAV(samples: [Float], sampleRate: Int = 16_000) -> Data {
        let clampedRate = max(8_000, sampleRate)
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let blockAlign = numChannels * (bitsPerSample / 8)
        let byteRate = UInt32(clampedRate) * UInt32(blockAlign)
        let dataSize = UInt32(samples.count * Int(blockAlign))
        let riffSize = UInt32(36) + dataSize

        var data = Data(capacity: 44 + Int(dataSize))
        data.append(contentsOf: "RIFF".utf8)
        appendLE(&data, riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(&data, UInt32(16))             // PCM fmt chunk size
        appendLE(&data, UInt16(1))              // AudioFormat = 1 (PCM)
        appendLE(&data, numChannels)
        appendLE(&data, UInt32(clampedRate))
        appendLE(&data, byteRate)
        appendLE(&data, blockAlign)
        appendLE(&data, bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(&data, dataSize)

        for sample in samples {
            let clamped = max(-1.0 as Float, min(1.0 as Float, sample.isFinite ? sample : 0))
            let intVal = Int16((clamped * Float(Int16.max)).rounded())
            appendLE(&data, intVal)
        }
        return data
    }

    /// Decodes a standard PCM_16 or IEEE Float32 WAV payload into mono Float32 samples in `[-1, 1]`.
    public static func decodeWAVToMonoFloat(_ wavData: Data) throws -> (samples: [Float], sampleRate: Double, channels: Int) {
        guard wavData.count >= 44 else {
            throw VoiceBridgeError.invalidWAVFormat("Header shorter than 44 bytes")
        }
        let bytes = [UInt8](wavData)
        guard String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
              String(bytes: bytes[8..<12], encoding: .ascii) == "WAVE" else {
            throw VoiceBridgeError.invalidWAVFormat("Missing RIFF/WAVE magic")
        }

        var audioFormat: UInt16 = 0
        var numChannels: UInt16 = 0
        var sampleRate: UInt32 = 0
        var bitsPerSample: UInt16 = 0
        var pcmOffset: Int?
        var pcmSize: Int = 0

        var cursor = 12
        while cursor + 8 <= bytes.count {
            let chunkID = String(bytes: bytes[cursor..<(cursor + 4)], encoding: .ascii) ?? ""
            let chunkSize = Int(readUInt32LE(bytes, offset: cursor + 4))
            let bodyStart = cursor + 8
            guard chunkSize >= 0, bodyStart + chunkSize <= bytes.count else { break }

            if chunkID == "fmt " && chunkSize >= 16 {
                audioFormat = readUInt16LE(bytes, offset: bodyStart)
                numChannels = readUInt16LE(bytes, offset: bodyStart + 2)
                sampleRate = readUInt32LE(bytes, offset: bodyStart + 4)
                bitsPerSample = readUInt16LE(bytes, offset: bodyStart + 14)
            } else if chunkID == "data" {
                pcmOffset = bodyStart
                pcmSize = chunkSize
                break
            }
            cursor = bodyStart + chunkSize + (chunkSize % 2)
        }

        guard let start = pcmOffset, numChannels >= 1, sampleRate > 0 else {
            throw VoiceBridgeError.invalidWAVFormat("Missing fmt or data chunk")
        }

        let channels = Int(numChannels)
        var mono: [Float] = []

        if audioFormat == 1 && bitsPerSample == 16 {
            let totalSamples = pcmSize / 2
            let frameCount = totalSamples / channels
            mono.reserveCapacity(frameCount)
            let invScale: Float = 1.0 / 32768.0
            for f in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    let off = start + (f * channels + ch) * 2
                    let raw = Int16(bitPattern: readUInt16LE(bytes, offset: off))
                    sum += Float(raw) * invScale
                }
                mono.append(sum / Float(channels))
            }
        } else if audioFormat == 3 && bitsPerSample == 32 {
            let totalSamples = pcmSize / 4
            let frameCount = totalSamples / channels
            mono.reserveCapacity(frameCount)
            for f in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    let off = start + (f * channels + ch) * 4
                    let bits = readUInt32LE(bytes, offset: off)
                    sum += Float(bitPattern: bits)
                }
                mono.append(sum / Float(channels))
            }
        } else {
            throw VoiceBridgeError.invalidWAVFormat("Unsupported format=\(audioFormat), bits=\(bitsPerSample)")
        }

        return (mono, Double(sampleRate), channels)
    }

    /// Computes RMS amplitude in `[0, 1]` over a slice of Float32 PCM samples using Accelerate `vDSP_rmsqv`.
    public static func computeRMS(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var rms: Float = 0
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(buf.count))
        }
        guard rms.isFinite else { return 0 }
        return min(1.0, max(0.0, rms))
    }

    /// Computes RMS amplitude directly from an `AVAudioPCMBuffer`.
    public static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0, let channelData = buffer.floatChannelData else { return 0 }
        let channels = max(1, Int(buffer.format.channelCount))
        var maxRMS: Float = 0
        for ch in 0..<channels {
            var chRMS: Float = 0
            vDSP_rmsqv(channelData[ch], 1, &chRMS, vDSP_Length(frameCount))
            if chRMS.isFinite {
                maxRMS = max(maxRMS, chRMS)
            }
        }
        return min(1.0, max(0.0, maxRMS))
    }

    /// Extracts a fixed-cadence RMS amplitude envelope from WAV audio bytes for Phase 3 lip-sync.
    public static func extractLipSyncEnvelope(wavData: Data, frameDurationMs: Int = 20) throws -> [Float] {
        let decoded = try decodeWAVToMonoFloat(wavData)
        guard !decoded.samples.isEmpty else { return [] }
        let safeMs = max(5, frameDurationMs)
        let chunkLen = max(1, Int((decoded.sampleRate * Double(safeMs) / 1000.0).rounded()))
        var envelope: [Float] = []
        envelope.reserveCapacity((decoded.samples.count + chunkLen - 1) / chunkLen)
        var i = 0
        while i < decoded.samples.count {
            let end = min(decoded.samples.count, i + chunkLen)
            envelope.append(computeRMS(decoded.samples[i..<end]))
            i = end
        }
        return envelope
    }

    /// Builds a mono Float32 `AVAudioPCMBuffer` from raw samples.
    public static func makePCMBuffer(samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let dst = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                dst.update(from: base, count: samples.count)
            }
        }
        return buffer
    }

    /// Linearly resamples mono audio to `targetSampleRate` (e.g., 48 kHz mic -> 16 kHz Parakeet STT).
    public static func resampleMono(_ samples: [Float], from sourceRate: Double, to targetRate: Double) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 1.0 { return samples }
        let ratio = targetRate / sourceRate
        let newCount = max(1, Int((Double(samples.count) * ratio).rounded()))
        var out = [Float](repeating: 0, count: newCount)
        let lastSrc = samples.count - 1
        let scale = Double(max(1, lastSrc)) / Double(max(1, newCount - 1))
        for i in 0..<newCount {
            let srcPos = Double(i) * scale
            let lo = min(lastSrc, Int(srcPos))
            let hi = min(lastSrc, lo + 1)
            let frac = Float(srcPos - Double(lo))
            out[i] = samples[lo] * (1.0 - frac) + samples[hi] * frac
        }
        return out
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readUInt16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - VoiceBridge (Parakeet STT + Chatterbox TTS + Real-Time Phase 3 Lip-Sync Feed)

/// Connects Mushroom to `~/.macpet/local_voice_server.py` (Parakeet TDT 0.6B v2 STT + Chatterbox Turbo 4-bit TTS)
/// and feeds real-time audio RMS amplitude & `AVAudioPCMBuffer` callbacks directly to Phase 3's `FaceExpressionController`.
public final class VoiceBridge: @unchecked Sendable {
    public enum PlaybackMode: Sendable, Equatable {
        /// Plays WAV audio through macOS `AVAudioEngine` with a live tap feeding Phase 3 lip-sync.
        case liveAudioEngine
        /// Emits lip-sync RMS / buffer callbacks from decoded WAV without opening hardware audio output.
        case envelopeOnly(paceRealtime: Bool)
    }

    public struct Config: Sendable, Equatable {
        public var baseURL: URL
        public var voice: String
        public var speed: Double
        public var temperature: Double
        public var timeoutSeconds: TimeInterval
        public var lipSyncFrameDurationMs: Int
        public var playbackMode: PlaybackMode

        public init(
            baseURL: URL? = nil,
            voice: String = "",
            speed: Double = 1.0,
            temperature: Double = 0.75,
            timeoutSeconds: TimeInterval = 30.0,
            lipSyncFrameDurationMs: Int = 20,
            playbackMode: PlaybackMode = .liveAudioEngine
        ) {
            if let baseURL {
                self.baseURL = baseURL
            } else {
                let port = ProcessInfo.processInfo.environment["MACPET_MLX_PORT"] ?? "18432"
                self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
            }
            self.voice = voice
            self.speed = min(2.0, max(0.5, speed))
            self.temperature = temperature
            self.timeoutSeconds = timeoutSeconds
            self.lipSyncFrameDurationMs = max(10, lipSyncFrameDurationMs)
            self.playbackMode = playbackMode
        }
    }

    public let config: Config
    private let transport: any VoiceHTTPTransport
    private let lock = NSLock()

    /// Wire directly to Phase 3: `faceController.updateAudioAmplitude(rms:)`
    public var onAudioAmplitude: (@Sendable (Float) -> Void)? {
        get { lock.withLock { _onAudioAmplitude } }
        set { lock.withLock { _onAudioAmplitude = newValue } }
    }

    /// Wire directly to Phase 3: `faceController.updateAudioBuffer(_:)`
    public var onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? {
        get { lock.withLock { _onAudioBuffer } }
        set { lock.withLock { _onAudioBuffer = newValue } }
    }

    private var _onAudioAmplitude: (@Sendable (Float) -> Void)?
    private var _onAudioBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?

    // Active playback state
    private var playbackEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isCancelled = false

    // Active microphone recording state
    private var recordEngine: AVAudioEngine?
    private var recordedSamples: [Float] = []
    private var recordSampleRate: Double = 16_000
    private var isRecording = false

    public init(
        config: Config = Config(),
        transport: any VoiceHTTPTransport = URLSessionVoiceTransport()
    ) {
        self.config = config
        self.transport = transport
    }

    deinit {
        stopSpeaking()
        cancelRecording()
    }

    // MARK: - Server Health & Lifecycle

    public func checkHealth() async throws -> VoiceServerHealth {
        let url = config.baseURL.appendingPathComponent("health")
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = min(config.timeoutSeconds, 5.0)
        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(VoiceServerHealth.self, from: data)
    }

    public func warmup() async throws {
        let url = config.baseURL.appendingPathComponent("v1/voice/warmup")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = max(config.timeoutSeconds, 45.0)
        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
    }

    public func unloadVoiceModels() async throws {
        let url = config.baseURL.appendingPathComponent("v1/voice/unload")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = min(config.timeoutSeconds, 10.0)
        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
    }

    // MARK: - Speech-to-Text (Parakeet TDT 0.6B v2 via POST /v1/stt)

    public func transcribe(wavData: Data) async throws -> VoiceTranscriptionResult {
        guard !wavData.isEmpty else {
            return VoiceTranscriptionResult(text: "", latencyMs: 0)
        }
        let url = config.baseURL.appendingPathComponent("v1/stt")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = config.timeoutSeconds
        req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        req.httpBody = wavData

        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(VoiceTranscriptionResult.self, from: data)
    }

    /// Starts live macOS microphone capture using `AVAudioEngine`.
    public func startListening() throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw VoiceBridgeError.audioEngineUnavailable("No valid microphone input format available.")
        }

        lock.withLock {
            recordedSamples.removeAll(keepingCapacity: true)
            recordSampleRate = format.sampleRate
            isRecording = true
            recordEngine = engine
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0, let channelData = buffer.floatChannelData else { return }
            let channels = Int(buffer.format.channelCount)
            var mono = [Float](repeating: 0, count: frameCount)
            for f in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += channelData[ch][f]
                }
                mono[f] = sum / Float(max(1, channels))
            }
            self.lock.withLock {
                if self.isRecording {
                    self.recordedSamples.append(contentsOf: mono)
                }
            }
        }

        do {
            try engine.start()
        } catch {
            cancelRecording()
            throw VoiceBridgeError.audioEngineUnavailable(error.localizedDescription)
        }
    }

    /// Stops microphone recording, converts to 16 kHz mono WAV, and transcribes via `/v1/stt`.
    public func stopListeningAndTranscribe() async throws -> VoiceTranscriptionResult {
        let captured: (samples: [Float], rate: Double) = try lock.withLock {
            guard isRecording else { throw VoiceBridgeError.notRecording }
            isRecording = false
            recordEngine?.inputNode.removeTap(onBus: 0)
            recordEngine?.stop()
            recordEngine = nil
            let samples = recordedSamples
            recordedSamples.removeAll()
            return (samples, recordSampleRate)
        }
        guard !captured.samples.isEmpty else {
            return VoiceTranscriptionResult(text: "", latencyMs: 0)
        }
        let mono16k = VoiceAudioUtilities.resampleMono(captured.samples, from: captured.rate, to: 16_000)
        let wav = VoiceAudioUtilities.encodeMono16BitWAV(samples: mono16k, sampleRate: 16_000)
        return try await transcribe(wavData: wav)
    }

    public func cancelRecording() {
        lock.withLock {
            isRecording = false
            recordEngine?.inputNode.removeTap(onBus: 0)
            recordEngine?.stop()
            recordEngine = nil
            recordedSamples.removeAll()
        }
    }

    // MARK: - Text-to-Speech (Chatterbox Turbo 4-bit via POST /v1/tts) + Lip-Sync

    /// Requests synthesized WAV audio from `/v1/tts` without playing it yet.
    public func synthesize(
        text: String,
        voice: String? = nil,
        speed: Double? = nil,
        temperature: Double? = nil
    ) async throws -> VoiceSynthesisResult {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return VoiceSynthesisResult(wavData: Data(), sampleRate: 24_000, latencyMs: 0, voice: voice ?? config.voice)
        }

        let url = config.baseURL.appendingPathComponent("v1/tts")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = config.timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var payload: [String: Any] = [
            "text": clean,
            "speed": min(2.0, max(0.5, speed ?? config.speed)),
            "temperature": temperature ?? config.temperature,
        ]
        let chosenVoice = (voice ?? config.voice).trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosenVoice.isEmpty {
            payload["voice"] = chosenVoice
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        guard !data.isEmpty else {
            throw VoiceBridgeError.emptyAudioPayload
        }

        let srHeader = http.value(forHTTPHeaderField: "X-Sample-Rate").flatMap(Double.init) ?? 24_000
        let latHeader = http.value(forHTTPHeaderField: "X-Latency-Ms").flatMap(Double.init) ?? 0
        let voiceHeader = http.value(forHTTPHeaderField: "X-Voice") ?? (chosenVoice.isEmpty ? "default" : chosenVoice)
        return VoiceSynthesisResult(wavData: data, sampleRate: srHeader, latencyMs: latHeader, voice: voiceHeader)
    }

    /// Synthesizes `text` via `/v1/tts` and plays it while driving Phase 3's lip-sync amplitude/buffer callbacks.
    @discardableResult
    public func speak(
        _ text: String,
        voice: String? = nil,
        speed: Double? = nil
    ) async throws -> VoiceSynthesisResult {
        let result = try await synthesize(text: text, voice: voice, speed: speed)
        if !result.wavData.isEmpty {
            try await playWAVData(result.wavData)
        }
        return result
    }

    /// Plays WAV audio data and streams real-time RMS amplitude + `AVAudioPCMBuffer` chunks to lip-sync listeners.
    /// Always concludes with a zero RMS callback (`0.0`) so Mushroom's mouth closes cleanly.
    public func playWAVData(_ wavData: Data) async throws {
        stopSpeaking()
        lock.withLock { isCancelled = false }

        defer {
            emitAmplitude(0.0)
        }

        switch config.playbackMode {
        case .envelopeOnly(let paceRealtime):
            try await emitEnvelopeChunks(from: wavData, paceRealtime: paceRealtime)
        case .liveAudioEngine:
            do {
                try await playWithLiveAudioEngine(wavData: wavData)
            } catch {
                // Headless CI / no audio device fallback: still drive lip-sync cleanly!
                try await emitEnvelopeChunks(from: wavData, paceRealtime: false)
            }
        }
    }

    public func stopSpeaking() {
        lock.withLock {
            isCancelled = true
            playerNode?.removeTap(onBus: 0)
            playerNode?.stop()
            playbackEngine?.stop()
            playerNode = nil
            playbackEngine = nil
        }
        emitAmplitude(0.0)
    }

    // MARK: - Playback Internals

    private func emitEnvelopeChunks(from wavData: Data, paceRealtime: Bool) async throws {
        let decoded = try VoiceAudioUtilities.decodeWAVToMonoFloat(wavData)
        guard !decoded.samples.isEmpty else { return }

        let frameMs = config.lipSyncFrameDurationMs
        let chunkLen = max(1, Int((decoded.sampleRate * Double(frameMs) / 1000.0).rounded()))
        let sleepNs = UInt64(frameMs) * 1_000_000

        var cursor = 0
        while cursor < decoded.samples.count {
            if Task.isCancelled || lock.withLock({ isCancelled }) {
                break
            }
            let end = min(decoded.samples.count, cursor + chunkLen)
            let slice = decoded.samples[cursor..<end]
            let rms = VoiceAudioUtilities.computeRMS(slice)
            if let bufCallback = onAudioBuffer,
               let pcmBuf = VoiceAudioUtilities.makePCMBuffer(samples: Array(slice), sampleRate: decoded.sampleRate) {
                bufCallback(pcmBuf)
            }
            emitAmplitude(rms)
            cursor = end
            if paceRealtime && cursor < decoded.samples.count {
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    private func playWithLiveAudioEngine(wavData: Data) async throws {
        let decoded = try VoiceAudioUtilities.decodeWAVToMonoFloat(wavData)
        guard let fullBuffer = VoiceAudioUtilities.makePCMBuffer(samples: decoded.samples, sampleRate: decoded.sampleRate) else {
            throw VoiceBridgeError.invalidWAVFormat("Could not allocate AVAudioPCMBuffer")
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: fullBuffer.format)

        let tapFrames = AVAudioFrameCount(
            max(256, Int((decoded.sampleRate * Double(config.lipSyncFrameDurationMs) / 1000.0).rounded()))
        )
        player.installTap(onBus: 0, bufferSize: tapFrames, format: fullBuffer.format) { [weak self] buffer, _ in
            guard let self else { return }
            if let bufCb = self.onAudioBuffer {
                bufCb(buffer)
            }
            let rms = VoiceAudioUtilities.computeRMS(buffer: buffer)
            self.emitAmplitude(rms)
        }

        lock.withLock {
            self.playbackEngine = engine
            self.playerNode = player
        }

        try engine.start()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            player.scheduleBuffer(fullBuffer, at: nil, options: []) {
                continuation.resume()
            }
            player.play()
        }

        lock.withLock {
            player.removeTap(onBus: 0)
            player.stop()
            engine.stop()
            if self.playbackEngine === engine {
                self.playbackEngine = nil
                self.playerNode = nil
            }
        }
    }

    private func emitAmplitude(_ rms: Float) {
        let cb = lock.withLock { _onAudioAmplitude }
        cb?(min(1.0, max(0.0, rms.isFinite ? rms : 0)))
    }
}
