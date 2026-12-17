@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import simd
import XCTest
@testable import MacCharacterCore

// MARK: - Test Doubles (Offline, Deterministic, Zero Live DB/Network Mutation)

private final class MockVoiceTransport: VoiceHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) throws -> (Data, Int, [String: String])
    private var _recordedRequests: [URLRequest] = []

    var recordedRequests: [URLRequest] {
        lock.withLock { _recordedRequests }
    }

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int, [String: String])) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _recordedRequests.append(request) }
        let (data, status, headers) = try handler(request)
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://127.0.0.1:18432")!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (data, response)
    }
}

private final class MockVisionPlanner: VisionPlanProviding, @unchecked Sendable {
    private let lock = NSLock()
    private let fallbackFastPlanner = HoloVisionPlanner()
    private let planToReturn: CharacterMotorPlan
    private var _capturedInstructions: [String] = []
    private var _visionCallCount = 0

    var capturedInstructions: [String] { lock.withLock { _capturedInstructions } }
    var visionCallCount: Int { lock.withLock { _visionCallCount } }

    init(planToReturn: CharacterMotorPlan) {
        self.planToReturn = planToReturn
    }

    func tryFastDirectPlan(for userText: String) -> CharacterMotorPlan? {
        fallbackFastPlanner.tryFastDirectPlan(for: userText)
    }

    func planWithVision(
        userInstruction: String,
        screenshotData: Data,
        mimeType: String,
        characterNormXY: SIMD2<Float>
    ) async throws -> CharacterMotorPlan {
        lock.withLock {
            _capturedInstructions.append(userInstruction)
            _visionCallCount += 1
        }
        return planToReturn
    }
}

private final class ThreadSafeBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T

    init(_ value: T) { self._value = value }

    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    func mutate(_ block: (inout T) -> Void) {
        lock.withLock { block(&_value) }
    }
}

// MARK: - Phase 4 Consciousness Unit Tests

final class Phase4ConsciousnessTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacCharacterPhase4Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    private func makeTempDBPath(name: String = "test_brain.sqlite") -> String {
        tempDir.appendingPathComponent(name).path
    }

    private func makeSyntheticCGImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw ScreenCaptureError.encodingFailed
        }
        ctx.setFillColor(red: 0.15, green: 0.25, blue: 0.55, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.95, green: 0.2, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: width / 2, y: height / 4, width: width / 6, height: height / 6))
        guard let img = ctx.makeImage() else {
            throw ScreenCaptureError.encodingFailed
        }
        return img
    }

    private func makeSineWAV(frequency: Double = 440.0, amplitude: Float = 0.5, durationSec: Double = 0.12, sampleRate: Int = 24_000) -> Data {
        let count = Int(Double(sampleRate) * durationSec)
        var samples = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            samples[i] = amplitude * Float(sin(2.0 * .pi * frequency * t))
        }
        return VoiceAudioUtilities.encodeMono16BitWAV(samples: samples, sampleRate: sampleRate)
    }

    // MARK: - 1. ScreenCaptureService Tests

    func testScreenCaptureScalingEncodingAndCoordinateNormalization() throws {
        XCTAssertEqual(ScreenCaptureService.scaledDimensions(width: 2560, height: 1600, maxDimension: 1280).width, 1280)
        XCTAssertEqual(ScreenCaptureService.scaledDimensions(width: 2560, height: 1600, maxDimension: 1280).height, 800)
        XCTAssertEqual(ScreenCaptureService.scaledDimensions(width: 800, height: 600, maxDimension: 1280).width, 800)

        let rawImg = try makeSyntheticCGImage(width: 2000, height: 1000)
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)

        let jpegFrame = try ScreenCaptureService.encodeCGImage(
            rawImg,
            displayBoundsPoints: bounds,
            maxDimension: 1000,
            jpegQuality: 0.75,
            usePNG: false
        )
        XCTAssertEqual(jpegFrame.mimeType, "image/jpeg")
        XCTAssertEqual(jpegFrame.pixelWidth, 1000)
        XCTAssertEqual(jpegFrame.pixelHeight, 500)
        XCTAssertEqual(jpegFrame.displayBoundsPoints, bounds)
        XCTAssertTrue(jpegFrame.dataURL.hasPrefix("data:image/jpeg;base64,"))
        // JPEG SOI magic bytes 0xFF 0xD8
        XCTAssertEqual(jpegFrame.imageData.prefix(2), Data([0xFF, 0xD8]))

        let pngFrame = try ScreenCaptureService.encodeCGImage(
            rawImg,
            displayBoundsPoints: bounds,
            maxDimension: 640,
            usePNG: true
        )
        XCTAssertEqual(pngFrame.mimeType, "image/png")
        XCTAssertEqual(pngFrame.pixelWidth, 640)
        XCTAssertEqual(pngFrame.pixelHeight, 320)
        XCTAssertEqual(pngFrame.imageData.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))

        // Coordinate round-trip & clamping
        let screenPt = CGPoint(x: 720, y: 225)
        let norm = ScreenCaptureService.normalizePoint(screenPt, in: bounds)
        XCTAssertEqual(norm.x, 500, accuracy: 0.1)
        XCTAssertEqual(norm.y, 250, accuracy: 0.1)
        let roundTripped = ScreenCaptureService.denormalizeHoloPoint(norm, in: bounds)
        XCTAssertEqual(roundTripped.x, screenPt.x, accuracy: 0.1)
        XCTAssertEqual(roundTripped.y, screenPt.y, accuracy: 0.1)

        let clamped = ScreenCaptureService.normalizePoint(CGPoint(x: -50, y: 9999), in: bounds)
        XCTAssertEqual(clamped.x, 0)
        XCTAssertEqual(clamped.y, 1000)
    }

    // MARK: - 2. MemoryBridge Tests (Isolated Temp SQLite DB Only!)

    func testMemoryBridgeHybridRecallDeduplicationEntitiesAndReadOnlySafety() throws {
        let dbPath = makeTempDBPath(name: "isolated_mushroom_brain.sqlite")
        let bridge = MemoryBridge(databasePath: dbPath)
        XCTAssertTrue(bridge.isOpen)
        XCTAssertFalse(bridge.isReadOnly)

        // Write memories matching mac-pet's schema
        XCTAssertTrue(bridge.remember(
            key: "pref:ide",
            content: "User builds Swift projects in Xcode and Antigravity on an M5 MacBook.",
            kind: "preference",
            sourceApp: "Xcode",
            entityName: "Xcode",
            importance: 5
        ))
        XCTAssertTrue(bridge.remember(
            key: "fact:coffee",
            content: "User likes pour-over black coffee in the morning.",
            kind: "fact",
            importance: 3
        ))
        // Expired memory should be excluded from default search
        XCTAssertTrue(bridge.remember(
            key: "temp:expired",
            content: "Old expired build alert from last year.",
            kind: "observation",
            importance: 2,
            validUntil: Date(timeIntervalSinceNow: -3600)
        ))

        // Semantic deduplication: near-identical preference supersedes older key
        XCTAssertTrue(bridge.remember(
            key: "pref:ide_v2",
            content: "User builds Swift projects in Xcode and Antigravity on an M5 MacBook.",
            kind: "preference",
            sourceApp: "Xcode",
            entityName: "Xcode",
            importance: 5
        ))
        let oldMem = bridge.memory(forKey: "pref:ide")
        XCTAssertEqual(oldMem?.active, false)
        XCTAssertEqual(oldMem?.supersededBy, "pref:ide_v2")

        // Hybrid recall (FTS5 + vDSP semantic cosine RRF)
        let recalled = bridge.searchMemories(query: "Xcode Swift IDE")
        XCTAssertFalse(recalled.isEmpty)
        XCTAssertEqual(recalled.first?.key, "pref:ide_v2")
        XCTAssertFalse(recalled.contains(where: { $0.key == "temp:expired" }))

        // Entities upsert + alias merging
        XCTAssertTrue(bridge.upsertEntity(
            kind: "app",
            name: "Xcode",
            aliases: ["Apple IDE"],
            summary: "Primary Swift build tool",
            importance: 5
        ))
        XCTAssertTrue(bridge.upsertEntity(
            kind: "app",
            name: "Xcode",
            aliases: ["xcodebuild"],
            importance: 5
        ))
        let resolvedEnt = bridge.resolveEntity(nameOrAlias: "xcodebuild")
        XCTAssertEqual(resolvedEnt?.name, "Xcode")
        XCTAssertEqual(resolvedEnt?.mentionCount, 2)
        XCTAssertTrue(resolvedEnt?.aliases.contains("Apple IDE") == true)

        // Journal append & read
        XCTAssertTrue(bridge.appendJournalEntry(category: "milestone", content: "Completed Phase 4 SQLite memory bridge."))
        let journal = bridge.recentJournalEntries(category: "milestone", limit: 5)
        XCTAssertEqual(journal.count, 1)
        XCTAssertTrue(journal[0].content.contains("Phase 4"))

        // Compact recall block combines memory + entity and respects maxChars
        let block = bridge.buildCompactRecallBlock(for: "check Xcode build", maxChars: 500)
        XCTAssertTrue(block.contains("pref:ide_v2"))
        XCTAssertTrue(block.contains("[entity:app] Xcode"))
        XCTAssertLessThanOrEqual(block.count, 501)

        let stats = bridge.stats()
        XCTAssertEqual(stats.activeMemories, 2) // pref:ide_v2 + fact:coffee (temp:expired is excluded)
        XCTAssertTrue(stats.ftsEnabled)
        XCTAssertEqual(stats.entities, 1)
        XCTAssertEqual(stats.journalEntries, 1)

        // Verify read-only handle can read seamlessly and rejects all writes
        let readOnlyBridge = MemoryBridge(databasePath: dbPath, createSchemaIfMissing: false, readOnly: true)
        XCTAssertTrue(readOnlyBridge.isOpen)
        XCTAssertTrue(readOnlyBridge.isReadOnly)
        XCTAssertEqual(readOnlyBridge.searchMemories(query: "coffee").first?.key, "fact:coffee")
        XCTAssertFalse(readOnlyBridge.remember(key: "should:fail", content: "Must not write"))
        XCTAssertFalse(readOnlyBridge.upsertEntity(kind: "app", name: "Blocked"))
        XCTAssertFalse(readOnlyBridge.appendJournalEntry(category: "reflection", content: "Blocked"))
        XCTAssertNil(readOnlyBridge.memory(forKey: "should:fail"))
    }

    // MARK: - 3. VoiceBridge Audio Utilities, STT & TTS Lip-Sync Tests

    func testVoiceAudioWAVRoundTripRMSEnvelopeAndResampling() throws {
        let wav = makeSineWAV(frequency: 440, amplitude: 0.5, durationSec: 0.10, sampleRate: 24_000)
        let decoded = try VoiceAudioUtilities.decodeWAVToMonoFloat(wav)
        XCTAssertEqual(decoded.sampleRate, 24_000, accuracy: 0.1)
        XCTAssertEqual(decoded.channels, 1)
        XCTAssertEqual(decoded.samples.count, 2400)

        // RMS of 0.5-amplitude sine wave is 0.5 / sqrt(2) ~= 0.35355
        let rms = VoiceAudioUtilities.computeRMS(decoded.samples[...])
        XCTAssertEqual(rms, 0.35355, accuracy: 0.015)

        let envelope = try VoiceAudioUtilities.extractLipSyncEnvelope(wavData: wav, frameDurationMs: 20)
        XCTAssertEqual(envelope.count, 5)
        for val in envelope {
            XCTAssertGreaterThan(val, 0.30)
            XCTAssertLessThan(val, 0.42)
        }

        // Silent audio produces zero RMS
        let silentWAV = VoiceAudioUtilities.encodeMono16BitWAV(samples: [Float](repeating: 0, count: 800), sampleRate: 16_000)
        let silentEnv = try VoiceAudioUtilities.extractLipSyncEnvelope(wavData: silentWAV, frameDurationMs: 25)
        XCTAssertFalse(silentEnv.isEmpty)
        XCTAssertTrue(silentEnv.allSatisfy { $0 == 0 })

        // Resampling 48 kHz -> 16 kHz reduces sample count by 3x
        let highRate = [Float](repeating: 0.25, count: 4800)
        let downsampled = VoiceAudioUtilities.resampleMono(highRate, from: 48_000, to: 16_000)
        XCTAssertEqual(downsampled.count, 1600)
        XCTAssertEqual(downsampled[800], 0.25, accuracy: 0.001)
    }

    func testVoiceBridgeHealthSTTandTTSLipSyncCallbacks() async throws {
        let ttsWAV = makeSineWAV(frequency: 520, amplitude: 0.6, durationSec: 0.10, sampleRate: 24_000)
        let transport = MockVoiceTransport { req in
            let path = req.url?.path ?? ""
            switch path {
            case "/health":
                let json = """
                {"status":"ok","grounder_model":"mlx-community/Holo-3.1-4B-4bit","grounder_loaded":true,"stt_ready":true,"tts_ready":true,"rss_mb":3250.5}
                """.data(using: .utf8)!
                return (json, 200, ["Content-Type": "application/json"])
            case "/v1/stt":
                let json = #"{"text":"point at the red error in Xcode","latency_ms":84.2}"#.data(using: .utf8)!
                return (json, 200, ["Content-Type": "application/json"])
            case "/v1/tts":
                return (ttsWAV, 200, [
                    "Content-Type": "audio/wav",
                    "X-Sample-Rate": "24000",
                    "X-Latency-Ms": "142.0",
                    "X-Voice": "mushroom",
                ])
            default:
                return (Data(), 404, [:])
            }
        }

        let voice = VoiceBridge(
            config: VoiceBridge.Config(
                baseURL: URL(string: "http://127.0.0.1:18432")!,
                voice: "mushroom",
                lipSyncFrameDurationMs: 20,
                playbackMode: .envelopeOnly(paceRealtime: false)
            ),
            transport: transport
        )

        let amplitudes = ThreadSafeBox<[Float]>([])
        let bufferCount = ThreadSafeBox<Int>(0)
        voice.onAudioAmplitude = { rms in amplitudes.mutate { $0.append(rms) } }
        voice.onAudioBuffer = { _ in bufferCount.mutate { $0 += 1 } }

        let health = try await voice.checkHealth()
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.grounderModel, "mlx-community/Holo-3.1-4B-4bit")
        XCTAssertTrue(health.sttReady)
        XCTAssertTrue(health.ttsReady)

        let sttInput = makeSineWAV(frequency: 300, amplitude: 0.2, durationSec: 0.05, sampleRate: 16_000)
        let stt = try await voice.transcribe(wavData: sttInput)
        XCTAssertEqual(stt.text, "point at the red error in Xcode")
        XCTAssertEqual(stt.latencyMs, 84.2, accuracy: 0.1)

        let synth = try await voice.speak("Found the red error right over there!")
        XCTAssertEqual(synth.sampleRate, 24_000, accuracy: 0.1)
        XCTAssertEqual(synth.voice, "mushroom")

        // Verify lip-sync received positive RMS frames + guaranteed trailing 0.0 close-mouth frame
        let recorded = amplitudes.value
        XCTAssertGreaterThanOrEqual(recorded.count, 5)
        XCTAssertTrue(recorded.dropLast().contains(where: { $0 > 0.3 }))
        XCTAssertEqual(recorded.last, 0.0)
        XCTAssertGreaterThanOrEqual(bufferCount.value, 4)
    }

    // MARK: - 4. ConsciousnessCoordinator End-to-End Orchestration Tests

    func testConsciousnessCoordinatorFullVisualMemoryGazePointFaceVoicePipeline() async throws {
        // 1. Isolated temp SQLite memory DB (never touches ~/.macpet/mushroom_brain.sqlite!)
        let dbPath = makeTempDBPath(name: "coordinator_test.sqlite")
        let memory = MemoryBridge(databasePath: dbPath)
        memory.remember(
            key: "project:mac_character",
            content: "MacCharacter Swift project lives in Xcode and uses Holo-3.1-4B.",
            kind: "fact",
            entityName: "Xcode",
            importance: 5
        )
        memory.upsertEntity(kind: "app", name: "Xcode", aliases: ["IDE"], summary: "Swift compiler & editor", importance: 5)

        // 2. Synthetic screenshot
        let rawImg = try makeSyntheticCGImage(width: 1280, height: 800)
        let screenBounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = try ScreenCaptureService.encodeCGImage(rawImg, displayBoundsPoints: screenBounds)
        let captureProvider = StaticScreenCaptureProvider(frame: frame)

        // 3. Mock Holo-3.1-4B returning a grounded visual pointing plan on the right side (x = 780)
        let holoPlan = CharacterMotorPlan(
            thought: "Spotted the red build error in Xcode, walking over and pointing at it!",
            beats: [
                MotorBeatPlan(
                    motion_prompt: "walk over and point at the red build error in Xcode",
                    style: "surprised",
                    target_norm_xy: [780, 260],
                    surface_mode: .floor,
                    duration_sec: 3.0
                )
            ]
        )
        let planner = MockVisionPlanner(planToReturn: holoPlan)

        // 4. Mock VoiceBridge (envelopeOnly headless lip-sync)
        let ttsWAV = makeSineWAV(frequency: 480, amplitude: 0.5, durationSec: 0.08, sampleRate: 24_000)
        let voiceTransport = MockVoiceTransport { req in
            if req.url?.path == "/v1/tts" {
                return (ttsWAV, 200, ["Content-Type": "audio/wav", "X-Sample-Rate": "24000"])
            }
            if req.url?.path == "/v1/stt" {
                return (#"{"text":"point at the red error in Xcode","latency_ms":55.0}"#.data(using: .utf8)!, 200, [:])
            }
            return (Data(), 404, [:])
        }
        let voice = VoiceBridge(
            config: VoiceBridge.Config(
                baseURL: URL(string: "http://127.0.0.1:18432")!,
                lipSyncFrameDurationMs: 20,
                playbackMode: .envelopeOnly(paceRealtime: false)
            ),
            transport: voiceTransport
        )

        let windowWorld = WindowWorldModel(screenBoundsPoints: screenBounds)
        let coordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(
                useFastPathForSimpleMotor: true,
                maxMemoryRecallChars: 900,
                autoSpeakReplies: true,
                persistEpisodicJournal: true,
                refreshLiveWindows: false
            ),
            memory: memory,
            screenCapture: captureProvider,
            planner: planner,
            windowWorld: windowWorld,
            voice: voice
        )

        let emittedDirective = ThreadSafeBox<ConsciousnessDirective?>(nil)
        let lipSyncRMS = ThreadSafeBox<[Float]>([])
        coordinator.onDirective = { d in emittedDirective.value = d }
        coordinator.onLipSyncAmplitude = { rms in lipSyncRMS.mutate { $0.append(rms) } }

        // Run full voice-to-consciousness pipeline!
        let micWAV = makeSineWAV(frequency: 260, amplitude: 0.3, durationSec: 0.06, sampleRate: 16_000)
        let directive = try await coordinator.processVoiceCommand(
            wavData: micWAV,
            characterNormXY: SIMD2<Float>(500, 850)
        )

        // Verify memory recall reached Holo-3.1-4B
        XCTAssertTrue(directive.usedVisionModel)
        XCTAssertEqual(planner.visionCallCount, 1)
        XCTAssertGreaterThanOrEqual(directive.recalledMemoryCount, 1)
        XCTAssertTrue(directive.recalledMemoryBlock.contains("MacCharacter"))
        XCTAssertTrue(planner.capturedInstructions.first?.contains("Relevant personal memory:") == true)

        // Verify gaze + WindowWorldModel anchoring
        XCTAssertEqual(directive.gaze.targetNormXY, SIMD2<Float>(780, 260))
        XCTAssertNotNil(directive.gaze.anchoredTarget)
        XCTAssertNotNil(directive.primaryTargetWorldMeters)
        XCTAssertFalse(directive.gaze.trackCursorWhenIdle)
        XCTAssertEqual(coordinator.resolveLivePrimaryTargetWorldMeters(), directive.primaryTargetWorldMeters)

        // Verify right-hand index pointing (since target x=780 > character x=500)
        XCTAssertEqual(directive.hands.rightPreset, .point)
        XCTAssertEqual(directive.hands.leftPreset, .relaxed)
        XCTAssertEqual(directive.hands.pointingTargetNormXY, SIMD2<Float>(780, 260))

        // Verify facial emotion + speech + lip-sync forwarding
        XCTAssertEqual(directive.face.emotion, .surprised)
        XCTAssertTrue(directive.speech.shouldSpeak)
        XCTAssertTrue(directive.speech.text.contains("red build error"))
        XCTAssertEqual(emittedDirective.value, directive)

        let rmsFrames = lipSyncRMS.value
        XCTAssertTrue(rmsFrames.contains(where: { $0 > 0.25 }))
        XCTAssertEqual(rmsFrames.last, 0.0)

        // Verify episodic reflection persisted to isolated temp DB
        XCTAssertEqual(memory.recentJournalEntries(category: "reflection").count, 1)
    }

    func testConsciousnessCoordinatorLeftHandPointingClimbAndFastMotorPath() async throws {
        let rawImg = try makeSyntheticCGImage(width: 640, height: 400)
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let frame = try ScreenCaptureService.encodeCGImage(rawImg, displayBoundsPoints: bounds)
        let captureProvider = StaticScreenCaptureProvider(frame: frame)

        // 1. Target on the LEFT of character -> left hand points!
        let leftPointPlan = CharacterMotorPlan(
            thought: "Looking left at the sidebar icon.",
            beats: [
                MotorBeatPlan(
                    motion_prompt: "point at the sidebar icon",
                    style: "curious",
                    target_norm_xy: [180, 420],
                    surface_mode: .inPlace
                )
            ]
        )
        let planner = MockVisionPlanner(planToReturn: leftPointPlan)
        let coordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(autoSpeakReplies: false, refreshLiveWindows: false),
            memory: nil,
            screenCapture: captureProvider,
            planner: planner,
            windowWorld: WindowWorldModel(screenBoundsPoints: bounds),
            voice: nil
        )

        let leftDir = try await coordinator.process(
            userPrompt: "show me that icon on the left",
            characterNormXY: SIMD2<Float>(600, 800)
        )
        XCTAssertTrue(leftDir.usedVisionModel)
        XCTAssertEqual(leftDir.hands.leftPreset, .point)
        XCTAssertEqual(leftDir.hands.rightPreset, .relaxed)
        XCTAssertEqual(leftDir.face.emotion, .curious)

        // 2. Fast non-visual direct motor path ("jump and wave") skips VLM completely
        let fastDir = try await coordinator.process(userPrompt: "jump and wave")
        XCTAssertFalse(fastDir.usedVisionModel)
        XCTAssertEqual(planner.visionCallCount, 1) // still 1, not called again!
        XCTAssertEqual(fastDir.motorPlan.beats.count, 2)
        XCTAssertEqual(fastDir.hands.rightPreset, .wave)
        XCTAssertEqual(fastDir.face.emotion, .happy)
        XCTAssertTrue(fastDir.gaze.trackCursorWhenIdle)

        // 3. Climb hand & emotion inference
        let climbBeats = [MotorBeatPlan(motion_prompt: "climb window edge", style: "focused", surface_mode: .windowEdgeClimb)]
        let climbHands = ConsciousnessCoordinator.inferHandDirective(
            userPrompt: "climb up the terminal window",
            beats: climbBeats,
            characterNormXY: SIMD2<Float>(500, 850),
            primaryTargetNormXY: SIMD2<Float>(400, 300),
            primaryTargetWorldMeters: SIMD3<Float>(-1, 5, 0)
        )
        XCTAssertEqual(climbHands.leftPreset, .grabLedge)
        XCTAssertEqual(climbHands.rightPreset, .grabLedge)
        let climbFace = ConsciousnessCoordinator.inferFaceDirective(
            userPrompt: "climb up the terminal window",
            thought: nil,
            beats: climbBeats
        )
        XCTAssertEqual(climbFace.emotion, .focused)

        // 4. Deterministic /v1/ground endpoint decoding
        let groundTransport = MockVoiceTransport { req in
            XCTAssertEqual(req.url?.path, "/v1/ground")
            let payload = #"{"found":true,"x":612,"y":184,"confidence":0.95,"refined":true,"model":"mlx-community/Holo-3.1-4B-4bit","latency_ms":310.5}"#.data(using: .utf8)!
            return (payload, 200, ["Content-Type": "application/json"])
        }
        let grounded = try await coordinator.groundUIElement(
            target: "Xcode Run button",
            frame: frame,
            refine: true,
            transport: groundTransport
        )
        XCTAssertTrue(grounded.found)
        XCTAssertEqual(grounded.normXY, SIMD2<Float>(612, 184))
        XCTAssertEqual(grounded.refined, true)
    }

    func testConsciousnessBindActuatorsDrivesGazeHandsAndFaceLipSync() async throws {
        let rawImg = try makeSyntheticCGImage(width: 800, height: 600)
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let frame = try ScreenCaptureService.encodeCGImage(rawImg, displayBoundsPoints: bounds)
        let planner = MockVisionPlanner(planToReturn: CharacterMotorPlan(
            thought: "Found the compile error right over there!",
            beats: [
                MotorBeatPlan(
                    motion_prompt: "point at the error icon in Terminal",
                    style: "surprised",
                    target_norm_xy: [820, 200],
                    surface_mode: .floor
                )
            ]
        ))

        let ttsWAV = makeSineWAV(frequency: 500, amplitude: 0.65, durationSec: 0.12, sampleRate: 24_000)
        let voiceTransport = MockVoiceTransport { req in
            if req.url?.path == "/v1/tts" {
                return (ttsWAV, 200, ["Content-Type": "audio/wav", "X-Sample-Rate": "24000"])
            }
            return (Data(), 404, [:])
        }
        let voice = VoiceBridge(
            config: VoiceBridge.Config(
                lipSyncFrameDurationMs: 20,
                playbackMode: .envelopeOnly(paceRealtime: false)
            ),
            transport: voiceTransport
        )

        let gaze = GazeController()
        let hands = HandPoseController()
        let face = FaceExpressionController()

        // Capture peak jawOpen while TTS lip-sync frames stream into FaceExpressionController
        let peakJawOpen = ThreadSafeBox<Float>(0)
        let coordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(autoSpeakReplies: true, refreshLiveWindows: false),
            memory: nil,
            screenCapture: StaticScreenCaptureProvider(frame: frame),
            planner: planner,
            windowWorld: WindowWorldModel(screenBoundsPoints: bounds),
            voice: voice
        )
        coordinator.bindActuators(runtime: nil, gaze: gaze, hands: hands, face: face)

        // Wrap amplitude callback so we step FaceExpressionController during each TTS chunk
        let originalAmp = coordinator.onLipSyncAmplitude
        coordinator.onLipSyncAmplitude = { rms in
            originalAmp?(rms)
            let snap = face.update(deltaTime: 1.0 / 60.0)
            peakJawOpen.mutate { $0 = max($0, snap[.jawOpen]) }
        }

        let directive = try await coordinator.process(
            userPrompt: "point at that error in Terminal",
            characterNormXY: SIMD2<Float>(450, 820)
        )

        // Verify Phase 2 HandPoseController received right-hand .point + left-hand .relaxed
        XCTAssertEqual(hands.currentPreset(for: .right), .point)
        XCTAssertEqual(hands.currentPreset(for: .left), .relaxed)

        // Verify Phase 2 GazeController locked onto the grounded normalized screen point (natural screenPlaneZ depth)
        if case .normalizedScreenPoint(let normPt) = gaze.target {
            XCTAssertEqual(normPt, directive.gaze.targetNormXY)
            XCTAssertEqual(normPt, SIMD2<Float>(820, 200))
        } else {
            XCTFail("Expected GazeController to lock onto .normalizedScreenPoint, got \(gaze.target)")
        }

        // Verify Phase 3 FaceExpressionController received .surprised emotion AND lip-sync jawOpen > 0.2
        let finalSnap = face.update(deltaTime: 0.25)
        XCTAssertEqual(finalSnap.activeEmotion, .surprised)
        XCTAssertGreaterThan(peakJawOpen.value, 0.20)
    }

    // MARK: - 5. Structured MuJoCo Control Protocol & Rich Holo-3.1-4B Consciousness Tests

    func testMuJoCoControlCommandProtocolMatchesPhase1Schema() throws {
        let gotoData = try MuJoCoControlCommand.goto(x: 0.85, y: -0.25, speed: "walk", arriveSkill: "sit", arriveYaw: 0.0).encodeJSONData()
        let gotoObj = try XCTUnwrap(JSONSerialization.jsonObject(with: gotoData) as? [String: Any])
        XCTAssertEqual(gotoObj["cmd"] as? String, "goto")
        XCTAssertEqual(gotoObj["x"] as? Double ?? -99, 0.85, accuracy: 0.001)
        XCTAssertEqual(gotoObj["y"] as? Double ?? -99, -0.25, accuracy: 0.001)
        XCTAssertEqual(gotoObj["speed"] as? String, "walk")
        XCTAssertEqual(gotoObj["arrive_skill"] as? String, "sit")
        XCTAssertEqual(gotoObj["arrive_yaw"] as? Double ?? -99, 0.0, accuracy: 0.001)

        let seqCmd = MuJoCoControlCommand.sequence([
            .skill(name: "jump", durationSeconds: 1.5),
            .face(yaw: 0.0),
            .skill(name: "wave", durationSeconds: 2.5)
        ])
        let seqObj = try XCTUnwrap(JSONSerialization.jsonObject(with: try seqCmd.encodeJSONData()) as? [String: Any])
        XCTAssertEqual(seqObj["cmd"] as? String, "sequence")
        let steps = try XCTUnwrap(seqObj["steps"] as? [[String: Any]])
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps[0]["name"] as? String, "jump")
        XCTAssertEqual(steps[1]["cmd"] as? String, "face")
        XCTAssertEqual(steps[2]["skill"] as? String, "wave")

        let shoveObj = try XCTUnwrap(JSONSerialization.jsonObject(with: try MuJoCoControlCommand.shove(forceNewtons: 420).encodeJSONData()) as? [String: Any])
        XCTAssertEqual(shoveObj["cmd"] as? String, "shove")
        XCTAssertEqual(shoveObj["force"] as? Double ?? 0, 420, accuracy: 0.1)

        let getupObj = try XCTUnwrap(JSONSerialization.jsonObject(with: try MuJoCoControlCommand.getup(fall: true, posture: "supine").encodeJSONData()) as? [String: Any])
        XCTAssertEqual(getupObj["cmd"] as? String, "getup")
        XCTAssertEqual(getupObj["fall"] as? Bool, true)
        XCTAssertEqual(getupObj["posture"] as? String, "supine")
    }

    func testHoloConsciousnessBrainDecodesThinkTagsAndUnitCoords() async throws {
        let rawImg = try makeSyntheticCGImage(width: 640, height: 400)
        let frame = try ScreenCaptureService.encodeCGImage(rawImg, displayBoundsPoints: CGRect(x: 0, y: 0, width: 1280, height: 800))

        let capturedBody = ThreadSafeBox<[String: Any]>([:])
        let transport = MockVoiceTransport { req in
            if let body = req.httpBody,
               let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                capturedBody.value = obj
            }
            let modelReply = """
            <think>User wants me to walk over to Chrome and sit down.</think>
            ```json
            {
              "thought": "Heading to Chrome to see the GitHub repo.",
              "reply": "You're looking at the mac-character repo in Chrome!",
              "emotion": "curious",
              "left_hand": "relaxed",
              "right_hand": "point",
              "beats": [
                {"motion_prompt": "walk to browser", "surface_mode": "floor", "mujoco_skill": "walk", "target_norm_xy": [0.76, 0.31], "duration_sec": 2.5},
                {"motion_prompt": "sit down facing user", "surface_mode": "floor", "mujoco_skill": "sit", "duration_sec": 4.0, "face_user": true}
              ]
            }
            ```
            """
            let payload: [String: Any] = [
                "choices": [[
                    "message": ["role": "assistant", "content": modelReply]
                ]]
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return (data, 200, ["Content-Type": "application/json"])
        }

        let brain = HoloConsciousnessBrain(
            config: HoloConsciousnessBrain.Config(endpointURL: URL(string: "http://127.0.0.1:18432/v1/chat/completions")!),
            transport: transport
        )
        let thoughtPlan = try await brain.thinkAndPlan(
            userPrompt: "walk over to my browser, sit down, and tell me what I'm looking at",
            recalledMemoryBlock: "[fact] user:name: Anurag",
            visibleWindowsSummary: "- Google Chrome @ [760, 310]",
            screenshot: frame,
            characterNormXY: SIMD2<Float>(500, 860)
        )

        // Verify enable_thinking=false was sent to Holo-3.1-4B
        XCTAssertEqual(capturedBody.value["enable_thinking"] as? Bool, false)
        XCTAssertEqual(thoughtPlan.emotion, "curious")
        XCTAssertEqual(thoughtPlan.rightHand, "point")
        XCTAssertEqual(thoughtPlan.reply, "You're looking at the mac-character repo in Chrome!")
        XCTAssertEqual(thoughtPlan.beats.count, 2)
        // Verify [0.76, 0.31] unit coords were auto-scaled to [760, 310]
        XCTAssertEqual(thoughtPlan.beats[0].targetNormXY?[0] ?? 0, 760, accuracy: 0.1)
        XCTAssertEqual(thoughtPlan.beats[0].targetNormXY?[1] ?? 0, 310, accuracy: 0.1)

        // Verify balanced-brace extractor handles trailing second JSON object + {"x":..,"y":..} coord dict from real Holo-3.1-4B
        let trailingRaw = """
        {"thought":"Look at Chrome","reply":"Checking Chrome now!","emotion":"curious","left_hand":"relaxed","right_hand":"point","beats":[{"motion_prompt":"point at Chrome","surface_mode":"flat","mujoco_skill":"point_right","target_norm_xy":{"x":760,"y":310},"duration_sec":1.5,"face_user":true}]}
        {"extra_trailing_object": true}
        """
        let trailingDecoded = try HoloConsciousnessBrain.decodeRawModelText(trailingRaw)
        XCTAssertEqual(trailingDecoded.reply, "Checking Chrome now!")
        XCTAssertEqual(trailingDecoded.beats.count, 1)
        XCTAssertEqual(trailingDecoded.beats[0].targetNormXY, [760, 310])
    }

    func testHumanPromptsRichThinkingOfflineFallbackMuJoCoControlAndBubbles() async throws {
        // Isolated temp DB (never touches ~/.macpet/mushroom_brain.sqlite)
        let dbPath = makeTempDBPath(name: "human_prompts_brain.sqlite")
        let memory = MemoryBridge(databasePath: dbPath)
        memory.remember(
            key: "user:bio",
            content: "Anurag builds Embodied Mushroom on an M5 MacBook and loves pour-over coffee.",
            kind: "fact",
            importance: 5
        )

        // Transport that simulates Holo-3.1-4B server offline (HTTP 503) to test smart offline NL fallback
        let offlineTransport = MockVoiceTransport { _ in (Data("offline".utf8), 503, [:]) }
        let offlineBrain = HoloConsciousnessBrain(transport: offlineTransport)

        let rawImg = try makeSyntheticCGImage(width: 640, height: 400)
        let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = try ScreenCaptureService.encodeCGImage(rawImg, displayBoundsPoints: bounds)

        let sentUDP = ThreadSafeBox<[Data]>([])
        let mjClient = MuJoCoControlClient(host: "127.0.0.1", port: 19871) { payload in
            sentUDP.mutate { $0.append(payload) }
            return true
        }
        let receivedBubbles = ThreadSafeBox<[SpeechBubbleDirective]>([])

        let gaze = GazeController()
        let hands = HandPoseController()
        let face = FaceExpressionController()

        let coordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(
                useFastPathForSimpleMotor: true,
                autoSpeakReplies: false,
                refreshLiveWindows: false,
                enableOfflineIntentFallback: true
            ),
            memory: memory,
            screenCapture: StaticScreenCaptureProvider(frame: frame),
            brain: offlineBrain,
            windowWorld: WindowWorldModel(screenBoundsPoints: bounds),
            voice: nil
        )
        coordinator.bindActuators(
            runtime: nil,
            gaze: gaze,
            hands: hands,
            face: face,
            mujocoControl: mjClient,
            onBubble: { b in receivedBubbles.mutate { $0.append(b) } }
        )

        // 1. "what do you remember about me?" -> recalls SQLite facts into reply & speech bubble!
        let memDir = try await coordinator.process(userPrompt: "what do you remember about me?")
        XCTAssertTrue(memDir.usedOfflineFallback)
        XCTAssertGreaterThanOrEqual(memDir.recalledMemoryCount, 1)
        XCTAssertTrue(memDir.speech.text.contains("Anurag"))
        XCTAssertTrue(memDir.bubble.speechText.contains("Anurag"))
        XCTAssertEqual(memDir.face.emotion, .happy)

        // 2. "stand on one leg" -> balance_one_leg skill + focused emotion + openPalm balance hands!
        let balDir = try await coordinator.process(userPrompt: "stand on one leg")
        if case .skill(let skillName, _) = balDir.mujocoCommands.first {
            XCTAssertEqual(skillName, "balance_one_leg")
        } else {
            XCTFail("Expected balance_one_leg skill, got \(balDir.mujocoCommands)")
        }
        XCTAssertEqual(balDir.face.emotion, .focused)
        XCTAssertEqual(hands.currentPreset(for: .left), .openPalm)
        XCTAssertEqual(hands.currentPreset(for: .right), .openPalm)

        // 3. "jump and wave at me" -> multi-beat jump + wave sequence + wave hand + happy emotion!
        let jwDir = try await coordinator.process(userPrompt: "jump and wave at me")
        XCTAssertGreaterThanOrEqual(jwDir.mujocoCommands.count, 2)
        XCTAssertEqual(jwDir.hands.rightPreset, .wave)
        XCTAssertEqual(jwDir.face.emotion, .happy)
        XCTAssertFalse(receivedBubbles.value.isEmpty)

        // 4. Online Holo-3.1-4B browser walk+sit -> compiles into goto(..., arriveSkill: "sit", arriveYaw: 0.0) UDP JSON!
        let onlineTransport = MockVoiceTransport { _ in
            let body = """
            {"choices":[{"message":{"role":"assistant","content":"{\\"thought\\":\\"Walking to Chrome and sitting down\\",\\"reply\\":\\"You're looking at GitHub mac-character in Chrome!\\",\\"emotion\\":\\"curious\\",\\"left_hand\\":\\"relaxed\\",\\"right_hand\\":\\"point\\",\\"beats\\":[{\\"motion_prompt\\":\\"walk over to Chrome\\",\\"surface_mode\\":\\"floor\\",\\"mujoco_skill\\":\\"walk\\",\\"target_norm_xy\\":[800,300],\\"duration_sec\\":2.5},{\\"motion_prompt\\":\\"sit down\\",\\"surface_mode\\":\\"floor\\",\\"mujoco_skill\\":\\"sit\\",\\"duration_sec\\":4.0,\\"face_user\\":true}]}"}}]}
            """.data(using: .utf8)!
            return (body, 200, ["Content-Type": "application/json"])
        }
        let onlineCoordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(autoSpeakReplies: false, refreshLiveWindows: false),
            memory: memory,
            screenCapture: StaticScreenCaptureProvider(frame: frame),
            brain: HoloConsciousnessBrain(transport: onlineTransport),
            windowWorld: WindowWorldModel(screenBoundsPoints: bounds),
            voice: nil
        )
        onlineCoordinator.bindActuators(gaze: gaze, hands: hands, face: face, mujocoControl: mjClient)

        let browserDir = try await onlineCoordinator.process(
            userPrompt: "walk over to my browser, sit down, and tell me what I'm looking at"
        )
        XCTAssertTrue(browserDir.usedVisionModel)
        XCTAssertFalse(browserDir.usedOfflineFallback)
        XCTAssertEqual(browserDir.speech.text, "You're looking at GitHub mac-character in Chrome!")
        XCTAssertEqual(browserDir.face.emotion, .curious)
        XCTAssertEqual(browserDir.hands.rightPreset, .point)
        if case .goto(let gx, _, let speed, let arriveSkill, let arriveYaw) = browserDir.mujocoCommands.first {
            XCTAssertGreaterThan(gx, 0.5)
            XCTAssertEqual(speed, "walk")
            XCTAssertEqual(arriveSkill, "sit")
            XCTAssertEqual(arriveYaw, 0.0)
        } else {
            XCTFail("Expected goto(..., arriveSkill: sit) command, got \(browserDir.mujocoCommands)")
        }
        // Verify MuJoCoControlClient actually transmitted the JSON UDP payload
        let lastUDP = try XCTUnwrap(sentUDP.value.last)
        let lastObj = try XCTUnwrap(JSONSerialization.jsonObject(with: lastUDP) as? [String: Any])
        XCTAssertEqual(lastObj["cmd"] as? String, "goto")
        XCTAssertEqual(lastObj["arrive_skill"] as? String, "sit")
    }
}
