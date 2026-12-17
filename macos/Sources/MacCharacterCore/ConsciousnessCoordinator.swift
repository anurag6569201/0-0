@preconcurrency import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import simd

// MARK: - Unified Embodied Directives (Aligned 1:1 with Phases 1, 2 & 3)

/// Facial emotion presets aligned 1:1 with Phase 3's `FaceExpressionController`.
public enum ConsciousnessEmotion: String, Codable, Sendable, CaseIterable, Equatable {
    case neutral
    case happy
    case curious
    case surprised
    case sleepy
    case focused
    case proud
}

/// Hand pose presets aligned 1:1 with Phase 2's `HandPoseController` (40 finger bones).
public enum ConsciousnessHandPreset: String, Codable, Sendable, CaseIterable, Equatable {
    case relaxed
    case point
    case grabLedge
    case wave
    case fist
    case peace
    case openPalm
}

/// Floating speech & thought bubble payload displayed above Mushroom in the desktop overlay.
public struct SpeechBubbleDirective: Codable, Sendable, Equatable {
    public let thoughtText: String
    public let speechText: String
    public let emotion: ConsciousnessEmotion
    public let displayDurationSeconds: Double

    public init(
        thoughtText: String = "",
        speechText: String = "",
        emotion: ConsciousnessEmotion = .neutral,
        displayDurationSeconds: Double = 6.5
    ) {
        self.thoughtText = thoughtText
        self.speechText = speechText
        self.emotion = emotion
        self.displayDurationSeconds = max(1.0, displayDurationSeconds)
    }

    public var isEmpty: Bool {
        thoughtText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && speechText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct GazeDirective: Sendable, Equatable {
    /// Target in Holo-3.1 normalized `[0, 1000]` screen coordinates (nil = track cursor when idle).
    public let targetNormXY: SIMD2<Float>?
    /// Resolved 3D world meters from `WindowWorldModel`.
    public let targetWorldMeters: SIMD3<Float>?
    /// Window-relative anchor so gaze keeps tracking at 60 Hz even if the user drags the window.
    public let anchoredTarget: AnchoredScreenTarget?
    /// Whether `GazeController` should fall back to tracking `NSEvent.mouseLocation`.
    public let trackCursorWhenIdle: Bool

    public init(
        targetNormXY: SIMD2<Float>? = nil,
        targetWorldMeters: SIMD3<Float>? = nil,
        anchoredTarget: AnchoredScreenTarget? = nil,
        trackCursorWhenIdle: Bool = true
    ) {
        self.targetNormXY = targetNormXY
        self.targetWorldMeters = targetWorldMeters
        self.anchoredTarget = anchoredTarget
        self.trackCursorWhenIdle = trackCursorWhenIdle
    }
}

public struct HandDirective: Sendable, Equatable {
    public let leftPreset: ConsciousnessHandPreset
    public let rightPreset: ConsciousnessHandPreset
    public let pointingTargetNormXY: SIMD2<Float>?
    public let pointingTargetWorldMeters: SIMD3<Float>?

    public init(
        leftPreset: ConsciousnessHandPreset = .relaxed,
        rightPreset: ConsciousnessHandPreset = .relaxed,
        pointingTargetNormXY: SIMD2<Float>? = nil,
        pointingTargetWorldMeters: SIMD3<Float>? = nil
    ) {
        self.leftPreset = leftPreset
        self.rightPreset = rightPreset
        self.pointingTargetNormXY = pointingTargetNormXY
        self.pointingTargetWorldMeters = pointingTargetWorldMeters
    }
}

public struct FaceDirective: Codable, Sendable, Equatable {
    public let emotion: ConsciousnessEmotion
    public let intensity: Float

    public init(emotion: ConsciousnessEmotion = .neutral, intensity: Float = 1.0) {
        self.emotion = emotion
        self.intensity = min(1.0, max(0.0, intensity))
    }
}

public struct SpeechDirective: Codable, Sendable, Equatable {
    public let text: String
    public let shouldSpeak: Bool

    public init(text: String, shouldSpeak: Bool) {
        self.text = text
        self.shouldSpeak = shouldSpeak
    }
}

// MARK: - Structured MuJoCo Phase 1 Control UDP Protocol (127.0.0.1:19871)

/// Structured physics control commands matching Phase 1 `run_phase1_mujoco.py --control-udp 127.0.0.1:19871`.
public indirect enum MuJoCoControlCommand: Sendable, Equatable {
    /// Steer smoothly on the 2D SMPL ground plane (`x` = SMPL X, `y` = SMPL Z forward toward camera)
    /// and optionally transition into `arriveSkill` facing `arriveYaw` (0.0 = toward user/camera).
    case goto(x: Float, y: Float, speed: String = "walk", arriveSkill: String? = nil, arriveYaw: Float? = 0.0)
    /// Turn in place to face `yaw` radians around +Y (`0.0` = facing user/camera `+Z`).
    case face(yaw: Float)
    /// Execute one of the 23 pretrained Meta Motivo skills from `z_library.npz`.
    case skill(name: String, durationSeconds: Float? = nil)
    /// Queue multiple goto / face / skill / shove / getup commands sequentially.
    case sequence([MuJoCoControlCommand])
    /// Apply a lateral torso shove impulse (default 400 N).
    case shove(forceNewtons: Float? = nil)
    /// Optionally drop to floor (`fall: true`, `posture: "supine"|"prone"`) and recover standing.
    case getup(fall: Bool? = nil, posture: String? = nil)
    /// Reset humanoid cleanly to standing origin.
    case reset

    /// Canonical Meta Motivo S-1 skill names supported by Phase 1 (`controller.py` / `z_library.npz`).
    public static let knownSkills: Set<String> = [
        "stand", "walk", "jog", "run", "sprint",
        "jump", "jump_high", "crouch", "sit",
        "wave", "raise_arms", "stretch",
        "balance_one_leg", "yoga", "hand_on_head", "point_right",
        "lie_down", "lie_up", "crawl", "spin",
        "turn_left", "turn_right", "getup"
    ]

    public func toJSONObject() -> [String: Any] {
        switch self {
        case .goto(let x, let y, let speed, let arriveSkill, let arriveYaw):
            var obj: [String: Any] = [
                "cmd": "goto",
                "x": Double(x),
                "y": Double(y),
                "speed": speed
            ]
            if let arriveSkill, !arriveSkill.isEmpty {
                obj["arrive_skill"] = arriveSkill
            }
            if let arriveYaw {
                obj["arrive_yaw"] = Double(arriveYaw)
            }
            return obj

        case .face(let yaw):
            return ["cmd": "face", "yaw": Double(yaw)]

        case .skill(let name, let durationSeconds):
            var obj: [String: Any] = [
                "cmd": "skill",
                "name": name,
                "skill": name
            ]
            if let durationSeconds, durationSeconds > 0 {
                obj["duration_s"] = Double(durationSeconds)
            }
            return obj

        case .sequence(let steps):
            return [
                "cmd": "sequence",
                "steps": steps.map { $0.toJSONObject() }
            ]

        case .shove(let forceNewtons):
            var obj: [String: Any] = ["cmd": "shove"]
            if let forceNewtons, forceNewtons > 0 {
                obj["force"] = Double(forceNewtons)
            }
            return obj

        case .getup(let fall, let posture):
            var obj: [String: Any] = ["cmd": "getup"]
            if let fall { obj["fall"] = fall }
            if let posture, !posture.isEmpty { obj["posture"] = posture }
            return obj

        case .reset:
            return ["cmd": "reset"]
        }
    }

    public func encodeJSONData() throws -> Data {
        try JSONSerialization.data(withJSONObject: toJSONObject(), options: [.sortedKeys])
    }
}

/// Fire-and-forget UDP sender delivering structured `MuJoCoControlCommand` JSON packets
/// to Phase 1 `run_phase1_mujoco.py --control-udp 127.0.0.1:19871`.
public final class MuJoCoControlClient: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    private let customSender: (@Sendable (Data) -> Bool)?

    public init(
        host: String = "127.0.0.1",
        port: UInt16 = 19871,
        customSender: (@Sendable (Data) -> Bool)? = nil
    ) {
        self.host = host
        self.port = port
        self.customSender = customSender
    }

    @discardableResult
    public func send(_ command: MuJoCoControlCommand) -> Bool {
        guard let payload = try? command.encodeJSONData() else { return false }
        if let customSender {
            return customSender(payload)
        }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        let ok = host.withCString { inet_pton(AF_INET, $0, &dst.sin_addr) }
        guard ok == 1 else { return false }

        let sent = payload.withUnsafeBytes { raw in
            withUnsafePointer(to: &dst) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        return sent == payload.count
    }
}

/// Unified multi-modal embodiment directive emitted by `ConsciousnessCoordinator` for every user turn.
public struct ConsciousnessDirective: Sendable, Equatable {
    public let id: UUID
    public let userPrompt: String
    public let thought: String?
    public let recalledMemoryBlock: String
    public let recalledMemoryCount: Int
    public let motorPlan: CharacterMotorPlan
    /// Ordered structured Phase 1 MuJoCo physics control commands (`goto`, `face`, `skill`, `shove`, `getup`).
    public let mujocoCommands: [MuJoCoControlCommand]
    /// Per-beat window-anchored targets (nil for beats with no screen target).
    public let beatAnchors: [AnchoredScreenTarget?]
    public let primaryTargetWorldMeters: SIMD3<Float>?
    public let gaze: GazeDirective
    public let hands: HandDirective
    public let face: FaceDirective
    public let speech: SpeechDirective
    /// Floating speech/thought bubble content for the macOS desktop overlay.
    public let bubble: SpeechBubbleDirective
    public let usedVisionModel: Bool
    public let usedOfflineFallback: Bool
    public let createdAt: Date

    /// Single packet ready for `MuJoCoControlClient.send(...)` (wraps multiple steps in `.sequence`).
    public var primaryMuJoCoCommand: MuJoCoControlCommand? {
        if mujocoCommands.isEmpty { return nil }
        if mujocoCommands.count == 1 { return mujocoCommands[0] }
        return .sequence(mujocoCommands)
    }

    public init(
        id: UUID = UUID(),
        userPrompt: String,
        thought: String? = nil,
        recalledMemoryBlock: String = "",
        recalledMemoryCount: Int = 0,
        motorPlan: CharacterMotorPlan,
        mujocoCommands: [MuJoCoControlCommand] = [],
        beatAnchors: [AnchoredScreenTarget?] = [],
        primaryTargetWorldMeters: SIMD3<Float>? = nil,
        gaze: GazeDirective = GazeDirective(),
        hands: HandDirective = HandDirective(),
        face: FaceDirective = FaceDirective(),
        speech: SpeechDirective = SpeechDirective(text: "", shouldSpeak: false),
        bubble: SpeechBubbleDirective? = nil,
        usedVisionModel: Bool = false,
        usedOfflineFallback: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.userPrompt = userPrompt
        self.thought = thought
        self.recalledMemoryBlock = recalledMemoryBlock
        self.recalledMemoryCount = recalledMemoryCount
        self.motorPlan = motorPlan
        self.mujocoCommands = mujocoCommands
        self.beatAnchors = beatAnchors
        self.primaryTargetWorldMeters = primaryTargetWorldMeters
        self.gaze = gaze
        self.hands = hands
        self.face = face
        self.speech = speech
        self.bubble = bubble ?? SpeechBubbleDirective(
            thoughtText: thought ?? "",
            speechText: speech.text,
            emotion: face.emotion
        )
        self.usedVisionModel = usedVisionModel
        self.usedOfflineFallback = usedOfflineFallback
        self.createdAt = createdAt
    }
}

// MARK: - Rich Holo-3.1-4B Consciousness Brain Protocol & Decoder

/// A single planned embodied beat returned by Holo-3.1-4B (or the offline natural-language planner).
public struct ConsciousnessBeatPlan: Codable, Sendable, Equatable {
    public let motionPrompt: String
    public let surfaceMode: String?
    public let mujocoSkill: String?
    public let targetNormXY: [Float]?
    public let targetBboxNorm: [Float]?
    public let durationSec: Float?
    public let style: String?
    public let faceUser: Bool?

    enum CodingKeys: String, CodingKey {
        case motionPrompt = "motion_prompt"
        case surfaceMode = "surface_mode"
        case mujocoSkill = "mujoco_skill"
        case targetNormXY = "target_norm_xy"
        case targetBboxNorm = "target_bbox_norm"
        case durationSec = "duration_sec"
        case style
        case faceUser = "face_user"
    }

    public init(
        motionPrompt: String,
        surfaceMode: String? = "floor",
        mujocoSkill: String? = nil,
        targetNormXY: [Float]? = nil,
        targetBboxNorm: [Float]? = nil,
        durationSec: Float? = nil,
        style: String? = nil,
        faceUser: Bool? = nil
    ) {
        self.motionPrompt = motionPrompt
        self.surfaceMode = surfaceMode
        self.mujocoSkill = mujocoSkill
        self.targetNormXY = targetNormXY
        self.targetBboxNorm = targetBboxNorm
        self.durationSec = durationSec
        self.style = style
        self.faceUser = faceUser
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.motionPrompt = (try? c.decode(String.self, forKey: .motionPrompt)) ?? "stand"
        self.surfaceMode = try? c.decodeIfPresent(String.self, forKey: .surfaceMode)
        self.mujocoSkill = try? c.decodeIfPresent(String.self, forKey: .mujocoSkill)
        if let arr = try? c.decodeIfPresent([Float].self, forKey: .targetNormXY) {
            self.targetNormXY = arr
        } else if let obj = try? c.decodeIfPresent([String: Float].self, forKey: .targetNormXY),
                  let x = obj["x"], let y = obj["y"] {
            self.targetNormXY = [x, y]
        } else {
            self.targetNormXY = nil
        }
        self.targetBboxNorm = try? c.decodeIfPresent([Float].self, forKey: .targetBboxNorm)
        self.durationSec = try? c.decodeIfPresent(Float.self, forKey: .durationSec)
        self.style = try? c.decodeIfPresent(String.self, forKey: .style)
        self.faceUser = try? c.decodeIfPresent(Bool.self, forKey: .faceUser)
    }
}

/// Complete cognitive + physical response emitted by local `mlx-community/Holo-3.1-4B-4bit`.
public struct ConsciousnessThoughtPlan: Codable, Sendable, Equatable {
    public let thought: String?
    public let reply: String?
    public let emotion: String?
    public let leftHand: String?
    public let rightHand: String?
    public let beats: [ConsciousnessBeatPlan]

    enum CodingKeys: String, CodingKey {
        case thought
        case reply
        case emotion
        case leftHand = "left_hand"
        case rightHand = "right_hand"
        case beats
    }

    public init(
        thought: String? = nil,
        reply: String? = nil,
        emotion: String? = nil,
        leftHand: String? = nil,
        rightHand: String? = nil,
        beats: [ConsciousnessBeatPlan] = []
    ) {
        self.thought = thought
        self.reply = reply
        self.emotion = emotion
        self.leftHand = leftHand
        self.rightHand = rightHand
        self.beats = beats
    }
}

/// Protocol for rich cognitive planning backed by local `mlx-community/Holo-3.1-4B-4bit`.
public protocol ConsciousnessBrainProviding: Sendable {
    func thinkAndPlan(
        userPrompt: String,
        recalledMemoryBlock: String,
        visibleWindowsSummary: String,
        screenshot: CapturedScreenFrame?,
        characterNormXY: SIMD2<Float>
    ) async throws -> ConsciousnessThoughtPlan
}

/// Native HTTP client talking directly to local `mlx-community/Holo-3.1-4B-4bit`
/// (`start-consciousness.sh` unified server on `:18432` or `mlx_vlm.server` on `:8080`).
/// Passes `enable_thinking: false` so Qwen3.5/Holo-3.1-4B emits crisp JSON without wasting
/// 250+ tokens on `<think>` preambles, and automatically normalizes `[0, 1]` coords to `[0, 1000]`.
public final class HoloConsciousnessBrain: ConsciousnessBrainProviding, Sendable {
    public struct Config: Sendable, Equatable {
        public var endpointURL: URL
        public var modelName: String
        public var timeoutSeconds: TimeInterval
        public var maxTokens: Int
        public var temperature: Double

        public init(
            endpointURL: URL = ConsciousnessCoordinator.defaultHoloEndpointURL(),
            modelName: String = "mlx-community/Holo-3.1-4B-4bit",
            timeoutSeconds: TimeInterval = 25.0,
            maxTokens: Int = 360,
            temperature: Double = 0.15
        ) {
            self.endpointURL = endpointURL
            self.modelName = modelName
            self.timeoutSeconds = timeoutSeconds
            self.maxTokens = maxTokens
            self.temperature = temperature
        }
    }

    public let config: Config
    private let transport: any VoiceHTTPTransport

    public init(
        config: Config = Config(),
        transport: any VoiceHTTPTransport = URLSessionVoiceTransport()
    ) {
        self.config = config
        self.transport = transport
    }

    public static let systemPrompt: String = """
    You are Mushroom, a living 3D physical character living on the user's macOS desktop.
    Think naturally like a friendly human companion and respond ONLY with a single valid JSON object (no markdown fences, no extra prose) containing:
    - "thought": brief first-person internal thought (1 short sentence)
    - "reply": natural spoken response to the user (1-2 crisp conversational sentences; if asked what you remember, answer directly from the provided personal memory; if asked what is on screen, describe the real content visible in the screenshot!)
    - "emotion": one of ["neutral","happy","curious","surprised","sleepy","focused","proud"]
    - "left_hand": one of ["relaxed","point","grabLedge","wave","fist","peace","openPalm"]
    - "right_hand": one of ["relaxed","point","grabLedge","wave","fist","peace","openPalm"]
    - "beats": array of 1 to 4 sequential physical actions, each an object with:
      - "motion_prompt": short natural action description
      - "surface_mode": one of ["floor","window_top","window_edge_climb","airborne_jump","in_place"]
      - "mujoco_skill": one of ["stand","walk","jog","run","sprint","jump","jump_high","crouch","sit","wave","raise_arms","stretch","balance_one_leg","yoga","hand_on_head","point_right","lie_down","lie_up","crawl","spin","turn_left","turn_right","getup"]
      - "target_norm_xy": [x, y] integer screen coordinates in [0, 1000] (0=left/top, 1000=right/bottom) when pointing/walking to a UI window or element, or null
      - "duration_sec": number (seconds, e.g. 1.5 to 5.0)
      - "face_user": boolean (true if Mushroom should turn to face the user)
    """

    public func thinkAndPlan(
        userPrompt: String,
        recalledMemoryBlock: String,
        visibleWindowsSummary: String,
        screenshot: CapturedScreenFrame?,
        characterNormXY: SIMD2<Float>
    ) async throws -> ConsciousnessThoughtPlan {
        var userTextParts: [String] = ["User request: \(userPrompt)"]
        userTextParts.append("Current character screen position [0..1000]: [\(Int(characterNormXY.x)), \(Int(characterNormXY.y))]")
        if !visibleWindowsSummary.isEmpty {
            userTextParts.append("Open desktop windows:\n\(visibleWindowsSummary)")
        }
        if !recalledMemoryBlock.isEmpty {
            userTextParts.append("Personal memory from mushroom_brain.sqlite:\n\(recalledMemoryBlock)")
        }
        let combinedText = userTextParts.joined(separator: "\n\n")

        let userMessage: [String: Any]
        if let screenshot {
            userMessage = [
                "role": "user",
                "content": [
                    ["type": "image_url", "image_url": ["url": screenshot.dataURL]],
                    ["type": "text", "text": combinedText]
                ]
            ]
        } else {
            userMessage = [
                "role": "user",
                "content": combinedText
            ]
        }

        let body: [String: Any] = [
            "model": config.modelName,
            "temperature": config.temperature,
            "max_tokens": config.maxTokens,
            "enable_thinking": false,
            "model_role": screenshot != nil ? "vision" : "auto",
            "messages": [
                ["role": "system", "content": Self.systemPrompt],
                userMessage
            ]
        ]

        var req = URLRequest(url: config.endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = config.timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try Self.decodeChatCompletionResponse(data)
    }

    /// Parses an OpenAI-compatible `/v1/chat/completions` payload into `ConsciousnessThoughtPlan`,
    /// cleanly stripping `<think>...</think>` tags, markdown code fences, and normalizing `[0, 1]` coordinates.
    public static func decodeChatCompletionResponse(_ data: Data) throws -> ConsciousnessThoughtPlan {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw NSError(domain: "HoloConsciousnessBrain", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Malformed chat completion JSON payload"
            ])
        }

        // Check tool_calls first (in case server/model emits dispatch_character_plan)
        if let toolCalls = message["tool_calls"] as? [[String: Any]],
           let fn = toolCalls.first?["function"] as? [String: Any],
           let argsStr = fn["arguments"] as? String {
            return try decodeRawModelText(argsStr)
        }

        if let content = message["content"] as? String {
            return try decodeRawModelText(content)
        }

        throw NSError(domain: "HoloConsciousnessBrain", code: 2, userInfo: [
            NSLocalizedDescriptionKey: "No content or tool_calls found in Holo-3.1-4B response"
        ])
    }

    /// Decodes raw assistant text (stripping `<think>...</think>` blocks and markdown fences).
    public static func decodeRawModelText(_ rawText: String) throws -> ConsciousnessThoughtPlan {
        // Strip <think>...</think> if model emitted reasoning before JSON
        var cleaned = rawText.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#,
            with: "",
            options: .regularExpression
        )
        // Also strip orphaned closing </think> prefix (when prompt pre-opened <think>)
        if let endThink = cleaned.range(of: "</think>") {
            cleaned = String(cleaned[endThink.upperBound...])
        }
        cleaned = cleaned
            .replacingOccurrences(of: "```json", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let firstJSON = extractFirstBalancedJSONObject(from: cleaned),
           let sliceData = firstJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ConsciousnessThoughtPlan.self, from: sliceData) {
            return normalizeCoordinates(in: decoded)
        }

        // Fallback to outermost braces if balanced scan missed
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}"),
           start <= end,
           let sliceData = String(cleaned[start...end]).data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ConsciousnessThoughtPlan.self, from: sliceData) {
            return normalizeCoordinates(in: decoded)
        }

        // Graceful fallback if the model answered in natural prose without JSON
        let prose = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prose.isEmpty else {
            throw NSError(domain: "HoloConsciousnessBrain", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Empty model response after stripping reasoning tags"
            ])
        }
        return ConsciousnessThoughtPlan(
            thought: prose,
            reply: prose,
            emotion: "curious",
            leftHand: "relaxed",
            rightHand: "relaxed",
            beats: [ConsciousnessBeatPlan(motionPrompt: "stand attentively facing user", surfaceMode: "in_place", mujocoSkill: "stand", durationSec: 2.5, faceUser: true)]
        )
    }

    /// Extracts the first balanced `{ ... }` JSON object, safely ignoring braces inside quoted strings
    /// and trailing extra objects or notes emitted by local VLMs.
    public static func extractFirstBalancedJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        return String(text[start...idx])
                    }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    /// Auto-scales `[0, 1]` fractional coordinates (e.g. `[0.75, 0.30]`) into Holo's `[0, 1000]` space.
    private static func normalizeCoordinates(in plan: ConsciousnessThoughtPlan) -> ConsciousnessThoughtPlan {
        let fixedBeats: [ConsciousnessBeatPlan] = plan.beats.map { b in
            let fixedXY = scaleNormPairIfUnit(b.targetNormXY)
            let fixedBox = scaleNormBboxIfUnit(b.targetBboxNorm)
            return ConsciousnessBeatPlan(
                motionPrompt: b.motionPrompt,
                surfaceMode: b.surfaceMode,
                mujocoSkill: b.mujocoSkill,
                targetNormXY: fixedXY,
                targetBboxNorm: fixedBox,
                durationSec: b.durationSec,
                style: b.style,
                faceUser: b.faceUser
            )
        }
        return ConsciousnessThoughtPlan(
            thought: plan.thought,
            reply: plan.reply,
            emotion: plan.emotion,
            leftHand: plan.leftHand,
            rightHand: plan.rightHand,
            beats: fixedBeats
        )
    }

    public static func scaleNormPairIfUnit(_ pair: [Float]?) -> [Float]? {
        guard let pair, pair.count >= 2 else { return pair }
        let x = pair[0], y = pair[1]
        if x >= 0, y >= 0, x <= 1.0, y <= 1.0, (x > 0 || y > 0) {
            return [x * 1000.0, y * 1000.0]
        }
        return [min(1000, max(0, x)), min(1000, max(0, y))]
    }

    private static func scaleNormBboxIfUnit(_ bbox: [Float]?) -> [Float]? {
        guard let bbox, bbox.count >= 4 else { return bbox }
        if bbox.allSatisfy({ $0 >= 0 && $0 <= 1.0 }) && bbox.contains(where: { $0 > 0 }) {
            return bbox.prefix(4).map { $0 * 1000.0 }
        }
        return bbox.prefix(4).map { min(1000, max(0, $0)) }
    }
}

// MARK: - Legacy Vision Planner Protocol Conformance

/// Protocol over `HoloVisionPlanner` allowing deterministic mocking in unit tests.
public protocol VisionPlanProviding: Sendable {
    func tryFastDirectPlan(for userText: String) -> CharacterMotorPlan?
    func planWithVision(
        userInstruction: String,
        screenshotData: Data,
        mimeType: String,
        characterNormXY: SIMD2<Float>
    ) async throws -> CharacterMotorPlan
}

extension HoloVisionPlanner: VisionPlanProviding {}

/// Result of deterministic `/v1/ground` coordinate grounding on `local_voice_server.py`.
public struct HoloGroundingPoint: Codable, Equatable, Sendable {
    public let found: Bool
    public let x: Float?
    public let y: Float?
    public let confidence: Double?
    public let refined: Bool?
    public let model: String?
    public let latencyMs: Double?

    enum CodingKeys: String, CodingKey {
        case found, x, y, confidence, refined, model
        case latencyMs = "latency_ms"
    }

    public var normXY: SIMD2<Float>? {
        guard found, let x, let y else { return nil }
        return SIMD2<Float>(min(1000, max(0, x)), min(1000, max(0, y)))
    }
}

// MARK: - ConsciousnessCoordinator

/// Orchestrates Mushroom's full Phase 4 consciousness loop:
///   user text / voice (Parakeet STT)
///     -> hybrid SQLite memory recall (`MemoryBridge` / `~/.macpet/mushroom_brain.sqlite`)
///     -> desktop screen capture (`ScreenCaptureService`) + visible window context (`WindowWorldModel`)
///     -> local `mlx-community/Holo-3.1-4B-4bit` cognitive & visual planning (with smart offline NL fallback!)
///     -> live `CGWindowID` target anchoring (`WindowWorldModel`)
///     -> unified embodied directives: structured Phase 1 MuJoCo `--control-udp` commands (`goto`/`face`/`skill`/`sequence`/`shove`/`getup`),
///        gaze target, 40-finger hand presets, 7-emotion facial state, floating speech/thought bubble, and Chatterbox TTS lip-sync!
public final class ConsciousnessCoordinator: @unchecked Sendable {
    public struct Config: Sendable, Equatable {
        /// Whether pure direct motor commands ("jump and run") bypass the 4B VLM for < 1 ms latency.
        public var useFastPathForSimpleMotor: Bool
        /// Maximum character budget for recalled `mac-pet` memory context injected into Holo-3.1-4B.
        public var maxMemoryRecallChars: Int
        /// Automatically speak replies via `VoiceBridge` when a voice bridge is attached.
        public var autoSpeakReplies: Bool
        /// Record concise episodic journal entries to `MemoryBridge` (ignored when `memory.isReadOnly`).
        public var persistEpisodicJournal: Bool
        /// Refresh macOS `CGWindowList` automatically before anchoring targets (set `false` in headless tests with synthetic windows).
        public var refreshLiveWindows: Bool
        /// When true, falls back to the built-in natural-language intent & memory planner if Holo-3.1-4B server is offline.
        public var enableOfflineIntentFallback: Bool

        public init(
            useFastPathForSimpleMotor: Bool = true,
            maxMemoryRecallChars: Int = 900,
            autoSpeakReplies: Bool = true,
            persistEpisodicJournal: Bool = false,
            refreshLiveWindows: Bool = true,
            enableOfflineIntentFallback: Bool = true
        ) {
            self.useFastPathForSimpleMotor = useFastPathForSimpleMotor
            self.maxMemoryRecallChars = max(120, maxMemoryRecallChars)
            self.autoSpeakReplies = autoSpeakReplies
            self.persistEpisodicJournal = persistEpisodicJournal
            self.refreshLiveWindows = refreshLiveWindows
            self.enableOfflineIntentFallback = enableOfflineIntentFallback
        }
    }

    public let config: Config
    public let memory: MemoryBridge?
    public let screenCapture: any ScreenCapturing
    public let planner: any VisionPlanProviding
    public let brain: (any ConsciousnessBrainProviding)?
    public let windowWorld: WindowWorldModel
    public let voice: VoiceBridge?

    private let lock = NSLock()
    private var _onDirective: (@Sendable (ConsciousnessDirective) -> Void)?
    private var _onSpeechBubble: (@Sendable (SpeechBubbleDirective) -> Void)?
    private var _onLipSyncAmplitude: (@Sendable (Float) -> Void)?
    private var _onLipSyncBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var _lastDirective: ConsciousnessDirective?

    /// Receives every unified embodied directive.
    public var onDirective: (@Sendable (ConsciousnessDirective) -> Void)? {
        get { lock.withLock { _onDirective } }
        set { lock.withLock { _onDirective = newValue } }
    }

    /// Receives floating speech/thought bubble directives for the macOS desktop overlay.
    public var onSpeechBubble: (@Sendable (SpeechBubbleDirective) -> Void)? {
        get { lock.withLock { _onSpeechBubble } }
        set { lock.withLock { _onSpeechBubble = newValue } }
    }

    /// Receives real-time TTS RMS amplitude `[0, 1]` from `VoiceBridge` (wire directly to Phase 3 `FaceExpressionController.updateAudioAmplitude(rms:)`).
    public var onLipSyncAmplitude: (@Sendable (Float) -> Void)? {
        get { lock.withLock { _onLipSyncAmplitude } }
        set { lock.withLock { _onLipSyncAmplitude = newValue } }
    }

    /// Receives raw TTS `AVAudioPCMBuffer` chunks from `VoiceBridge` (wire directly to Phase 3 `FaceExpressionController.updateAudioBuffer(_:)`).
    public var onLipSyncBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)? {
        get { lock.withLock { _onLipSyncBuffer } }
        set { lock.withLock { _onLipSyncBuffer = newValue } }
    }

    public var lastDirective: ConsciousnessDirective? {
        lock.withLock { _lastDirective }
    }

    public init(
        config: Config = Config(),
        memory: MemoryBridge? = nil,
        screenCapture: any ScreenCapturing = ScreenCaptureService(),
        planner: any VisionPlanProviding = HoloVisionPlanner(
            config: HoloVisionPlanner.Config(
                endpointURL: ConsciousnessCoordinator.defaultHoloEndpointURL(),
                modelName: "mlx-community/Holo-3.1-4B-4bit"
            )
        ),
        brain: (any ConsciousnessBrainProviding)? = nil,
        windowWorld: WindowWorldModel = WindowWorldModel(),
        voice: VoiceBridge? = nil
    ) {
        self.config = config
        self.memory = memory
        self.screenCapture = screenCapture
        self.planner = planner
        self.brain = brain
        self.windowWorld = windowWorld
        self.voice = voice

        if let voice {
            voice.onAudioAmplitude = { [weak self] rms in
                guard let self else { return }
                self.onLipSyncAmplitude?(rms)
            }
            voice.onAudioBuffer = { [weak self] buffer in
                guard let self else { return }
                self.onLipSyncBuffer?(buffer)
            }
        }
    }

    /// Resolves the preferred local Holo-3.1-4B endpoint (`HOLO_ENDPOINT_URL`, `HOLO_PORT`, `MACPET_MLX_PORT` on 18432).
    public static func defaultHoloEndpointURL() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let explicit = env["HOLO_ENDPOINT_URL"], let url = URL(string: explicit) {
            return url
        }
        if let port = env["HOLO_PORT"], let url = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions") {
            return url
        }
        if let macpetPort = env["MACPET_MLX_PORT"], let url = URL(string: "http://127.0.0.1:\(macpetPort)/v1/chat/completions") {
            return url
        }
        return URL(string: "http://127.0.0.1:18432/v1/chat/completions")!
    }

    // MARK: - Main Consciousness Orchestration

    /// Runs the full consciousness pipeline for a text prompt and returns + emits the unified `ConsciousnessDirective`.
    @discardableResult
    public func process(
        userPrompt: String,
        characterNormXY: SIMD2<Float> = SIMD2<Float>(500, 860),
        speakReply: Bool? = nil
    ) async throws -> ConsciousnessDirective {
        let trimmedPrompt = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            let idle = ConsciousnessDirective(
                userPrompt: "",
                motorPlan: CharacterMotorPlan(
                    thought: "Idle stance",
                    beats: [MotorBeatPlan(motion_prompt: "neutral idle", surface_mode: .inPlace, duration_sec: 2.0)]
                ),
                mujocoCommands: [.skill(name: "stand", durationSeconds: 2.0)],
                gaze: GazeDirective(trackCursorWhenIdle: true),
                hands: HandDirective(leftPreset: .relaxed, rightPreset: .relaxed),
                face: FaceDirective(emotion: .neutral, intensity: 1.0),
                speech: SpeechDirective(text: "", shouldSpeak: false),
                usedVisionModel: false
            )
            emitDirective(idle)
            return idle
        }

        // 1. Recall relevant personal memories & entities from mac-pet's SQLite second brain (< 2 ms)
        var recalledEntries = memory?.searchMemories(query: trimmedPrompt, activeOnly: true, limit: 6) ?? []
        var recalledBlock = memory?.buildCompactRecallBlock(for: trimmedPrompt, maxChars: config.maxMemoryRecallChars) ?? ""
        if Self.isMemoryIntrospectionPrompt(trimmedPrompt), let memory {
            let topGeneral = memory.searchMemories(query: "", activeOnly: true, limit: 8)
            var seen = Set(recalledEntries.map(\.key))
            for entry in topGeneral where !seen.contains(entry.key) {
                recalledEntries.append(entry)
                seen.insert(entry.key)
            }
            if recalledBlock.isEmpty && !recalledEntries.isEmpty {
                recalledBlock = recalledEntries.prefix(6)
                    .map { "[\($0.kind)] \($0.key): \($0.content)" }
                    .joined(separator: "\n")
            }
        }

        // Refresh visible desktop windows early so both Holo-3.1-4B and offline fallback know where apps sit
        if config.refreshLiveWindows {
            windowWorld.refreshWindows()
        }
        let windowsSummary = Self.summarizeVisibleWindows(windowWorld.windows, bounds: windowWorld.screenBoundsPoints)

        // 2. Plan via rich Holo-3.1-4B consciousness brain, legacy VisionPlanProviding, fast path, or smart offline intent planner
        let directive: ConsciousnessDirective

        if let brain {
            directive = try await runRichBrainPipeline(
                brain: brain,
                userPrompt: trimmedPrompt,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                windowsSummary: windowsSummary,
                characterNormXY: characterNormXY,
                speakReply: speakReply
            )
        } else {
            directive = try await runPlannerPipeline(
                userPrompt: trimmedPrompt,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                speakReply: speakReply
            )
        }

        emitDirective(directive)

        // 5. Optional episodic persistence into self_journal (never mutates when readOnly or disabled)
        if config.persistEpisodicJournal, let memory, !memory.isReadOnly {
            let summary = "Prompt: \(trimmedPrompt.prefix(120)) -> \(directive.motorPlan.beats.map(\.motion_prompt).joined(separator: "; ").prefix(160))"
            _ = memory.appendJournalEntry(category: "reflection", content: summary)
        }

        // 6. Speak via Chatterbox TTS + feed real-time audio RMS / buffers into Phase 3 lip-sync
        if directive.speech.shouldSpeak, let voice {
            _ = try? await voice.speak(directive.speech.text)
        }

        return directive
    }

    private func runRichBrainPipeline(
        brain: any ConsciousnessBrainProviding,
        userPrompt: String,
        recalledEntries: [BridgeMemoryEntry],
        recalledBlock: String,
        windowsSummary: String,
        characterNormXY: SIMD2<Float>,
        speakReply: Bool?
    ) async throws -> ConsciousnessDirective {
        let needsVision = Self.requiresVisualContext(for: userPrompt)

        // Zero-latency fast path for simple direct motor commands ("jump and wave") without visual/memory cues
        if config.useFastPathForSimpleMotor,
           !needsVision,
           !Self.isMemoryIntrospectionPrompt(userPrompt),
           let fast = planner.tryFastDirectPlan(for: userPrompt) {
            return buildDirectiveFromMotorPlan(
                userPrompt: userPrompt,
                motorPlan: fast,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                explicitThought: nil,
                explicitReply: nil,
                explicitEmotion: nil,
                explicitHands: nil,
                explicitMuJoCoCommands: nil,
                usedVisionModel: false,
                usedOfflineFallback: false,
                speakReply: speakReply
            )
        }

        var capturedFrame: CapturedScreenFrame?
        if needsVision {
            capturedFrame = try? await screenCapture.captureDesktop()
        }

        do {
            let thoughtPlan = try await brain.thinkAndPlan(
                userPrompt: userPrompt,
                recalledMemoryBlock: recalledBlock,
                visibleWindowsSummary: windowsSummary,
                screenshot: capturedFrame,
                characterNormXY: characterNormXY
            )
            return buildDirectiveFromThoughtPlan(
                userPrompt: userPrompt,
                thoughtPlan: thoughtPlan,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                usedVisionModel: true,
                usedOfflineFallback: false,
                speakReply: speakReply
            )
        } catch {
            guard config.enableOfflineIntentFallback else { throw error }
            let offlinePlan = Self.planOfflineIntent(
                userPrompt: userPrompt,
                recalledEntries: recalledEntries,
                windows: windowWorld.windows,
                screenBounds: windowWorld.screenBoundsPoints,
                characterNormXY: characterNormXY
            )
            return buildDirectiveFromThoughtPlan(
                userPrompt: userPrompt,
                thoughtPlan: offlinePlan,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                usedVisionModel: false,
                usedOfflineFallback: true,
                speakReply: speakReply
            )
        }
    }

    private func runPlannerPipeline(
        userPrompt: String,
        recalledEntries: [BridgeMemoryEntry],
        recalledBlock: String,
        characterNormXY: SIMD2<Float>,
        speakReply: Bool?
    ) async throws -> ConsciousnessDirective {
        if config.useFastPathForSimpleMotor,
           !Self.isMemoryIntrospectionPrompt(userPrompt),
           let fast = planner.tryFastDirectPlan(for: userPrompt) {
            return buildDirectiveFromMotorPlan(
                userPrompt: userPrompt,
                motorPlan: fast,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                explicitThought: nil,
                explicitReply: nil,
                explicitEmotion: nil,
                explicitHands: nil,
                explicitMuJoCoCommands: nil,
                usedVisionModel: false,
                usedOfflineFallback: false,
                speakReply: speakReply
            )
        }

        do {
            let frame = try await screenCapture.captureDesktop()
            let enrichedInstruction = Self.buildEnrichedInstruction(
                userPrompt: userPrompt,
                recalledMemoryBlock: recalledBlock
            )
            let motorPlan = try await planner.planWithVision(
                userInstruction: enrichedInstruction,
                screenshotData: frame.imageData,
                mimeType: frame.mimeType,
                characterNormXY: characterNormXY
            )
            return buildDirectiveFromMotorPlan(
                userPrompt: userPrompt,
                motorPlan: motorPlan,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                explicitThought: motorPlan.thought,
                explicitReply: nil,
                explicitEmotion: nil,
                explicitHands: nil,
                explicitMuJoCoCommands: nil,
                usedVisionModel: true,
                usedOfflineFallback: false,
                speakReply: speakReply
            )
        } catch {
            guard config.enableOfflineIntentFallback else { throw error }
            let offlinePlan = Self.planOfflineIntent(
                userPrompt: userPrompt,
                recalledEntries: recalledEntries,
                windows: windowWorld.windows,
                screenBounds: windowWorld.screenBoundsPoints,
                characterNormXY: characterNormXY
            )
            return buildDirectiveFromThoughtPlan(
                userPrompt: userPrompt,
                thoughtPlan: offlinePlan,
                recalledEntries: recalledEntries,
                recalledBlock: recalledBlock,
                characterNormXY: characterNormXY,
                usedVisionModel: false,
                usedOfflineFallback: true,
                speakReply: speakReply
            )
        }
    }

    private func buildDirectiveFromThoughtPlan(
        userPrompt: String,
        thoughtPlan: ConsciousnessThoughtPlan,
        recalledEntries: [BridgeMemoryEntry],
        recalledBlock: String,
        characterNormXY: SIMD2<Float>,
        usedVisionModel: Bool,
        usedOfflineFallback: Bool,
        speakReply: Bool?
    ) -> ConsciousnessDirective {
        let richBeats: [ConsciousnessBeatPlan] = thoughtPlan.beats.isEmpty
            ? [ConsciousnessBeatPlan(motionPrompt: "stand attentively", surfaceMode: "in_place", mujocoSkill: "stand", durationSec: 2.5, faceUser: true)]
            : thoughtPlan.beats

        let motorBeats: [MotorBeatPlan] = richBeats.map { b in
            MotorBeatPlan(
                motion_prompt: b.motionPrompt,
                style: b.style ?? thoughtPlan.emotion ?? "neutral",
                target_norm_xy: b.targetNormXY,
                target_bbox_norm: b.targetBboxNorm,
                surface_mode: SurfaceMode(rawValue: b.surfaceMode ?? "floor") ?? .floor,
                duration_sec: b.durationSec ?? 2.5,
                joint_constraints: nil
            )
        }
        let motorPlan = CharacterMotorPlan(thought: thoughtPlan.thought, beats: motorBeats)

        let explicitEmotion: FaceDirective? = thoughtPlan.emotion.flatMap { raw in
            ConsciousnessEmotion(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                .map { FaceDirective(emotion: $0, intensity: 0.92) }
        }

        let explicitHands: (ConsciousnessHandPreset, ConsciousnessHandPreset)? = {
            guard thoughtPlan.leftHand != nil || thoughtPlan.rightHand != nil else { return nil }
            let l = thoughtPlan.leftHand.flatMap { ConsciousnessHandPreset(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? .relaxed
            let r = thoughtPlan.rightHand.flatMap { ConsciousnessHandPreset(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? .relaxed
            return (l, r)
        }()

        let mjCommands = Self.buildMuJoCoCommands(
            from: richBeats,
            userPrompt: userPrompt,
            characterNormXY: characterNormXY
        )

        return buildDirectiveFromMotorPlan(
            userPrompt: userPrompt,
            motorPlan: motorPlan,
            recalledEntries: recalledEntries,
            recalledBlock: recalledBlock,
            characterNormXY: characterNormXY,
            explicitThought: thoughtPlan.thought,
            explicitReply: thoughtPlan.reply,
            explicitEmotion: explicitEmotion,
            explicitHands: explicitHands,
            explicitMuJoCoCommands: mjCommands,
            usedVisionModel: usedVisionModel,
            usedOfflineFallback: usedOfflineFallback,
            speakReply: speakReply
        )
    }

    private func buildDirectiveFromMotorPlan(
        userPrompt: String,
        motorPlan: CharacterMotorPlan,
        recalledEntries: [BridgeMemoryEntry],
        recalledBlock: String,
        characterNormXY: SIMD2<Float>,
        explicitThought: String?,
        explicitReply: String?,
        explicitEmotion: FaceDirective?,
        explicitHands: (ConsciousnessHandPreset, ConsciousnessHandPreset)?,
        explicitMuJoCoCommands: [MuJoCoControlCommand]?,
        usedVisionModel: Bool,
        usedOfflineFallback: Bool,
        speakReply: Bool?
    ) -> ConsciousnessDirective {
        var beatAnchors: [AnchoredScreenTarget?] = []
        beatAnchors.reserveCapacity(motorPlan.beats.count)
        var primaryAnchor: AnchoredScreenTarget?
        var primaryNormXY: SIMD2<Float>?

        for beat in motorPlan.beats {
            let normXY = Self.extractTargetNormXY(from: beat)
            if let xy = normXY {
                let anchor = windowWorld.anchorHoloPoint(xy)
                beatAnchors.append(anchor)
                if primaryAnchor == nil {
                    primaryAnchor = anchor
                    primaryNormXY = xy
                }
            } else {
                beatAnchors.append(nil)
            }
        }

        let primaryWorldMeters = primaryAnchor.map { windowWorld.resolveTargetWorldMeters($0) }

        let gaze = GazeDirective(
            targetNormXY: primaryNormXY,
            targetWorldMeters: primaryWorldMeters,
            anchoredTarget: primaryAnchor,
            trackCursorWhenIdle: primaryAnchor == nil
        )

        let hands: HandDirective
        if let explicitHands {
            let hasPoint = (explicitHands.0 == .point || explicitHands.1 == .point)
            hands = HandDirective(
                leftPreset: explicitHands.0,
                rightPreset: explicitHands.1,
                pointingTargetNormXY: hasPoint ? primaryNormXY : nil,
                pointingTargetWorldMeters: hasPoint ? primaryWorldMeters : nil
            )
        } else {
            hands = Self.inferHandDirective(
                userPrompt: userPrompt,
                beats: motorPlan.beats,
                characterNormXY: characterNormXY,
                primaryTargetNormXY: primaryNormXY,
                primaryTargetWorldMeters: primaryWorldMeters
            )
        }

        let face = explicitEmotion ?? Self.inferFaceDirective(
            userPrompt: userPrompt,
            thought: explicitThought ?? motorPlan.thought,
            beats: motorPlan.beats
        )

        let mujocoCommands = explicitMuJoCoCommands ?? Self.buildMuJoCoCommands(
            from: motorPlan.beats.map {
                ConsciousnessBeatPlan(
                    motionPrompt: $0.motion_prompt,
                    surfaceMode: $0.surface_mode.rawValue,
                    mujocoSkill: nil,
                    targetNormXY: $0.target_norm_xy,
                    targetBboxNorm: $0.target_bbox_norm,
                    durationSec: $0.duration_sec,
                    style: $0.style
                )
            },
            userPrompt: userPrompt,
            characterNormXY: characterNormXY
        )

        let replyText: String = {
            if let explicitReply {
                let cleaned = Self.sanitizeSpeechText(explicitReply)
                if !cleaned.isEmpty { return cleaned }
            }
            return Self.composeSpokenReply(
                userPrompt: userPrompt,
                plan: motorPlan,
                hasGroundedTarget: primaryAnchor != nil
            )
        }()

        let shouldSpeak = (speakReply ?? config.autoSpeakReplies) && !replyText.isEmpty && voice != nil
        let speech = SpeechDirective(text: replyText, shouldSpeak: shouldSpeak)

        let cleanThought = Self.sanitizeSpeechText(explicitThought ?? motorPlan.thought ?? "")
        let bubbleDur = max(4.5, min(10.0, Double(replyText.count) * 0.065 + 2.5))
        let bubble = SpeechBubbleDirective(
            thoughtText: cleanThought,
            speechText: replyText,
            emotion: face.emotion,
            displayDurationSeconds: bubbleDur
        )

        return ConsciousnessDirective(
            userPrompt: userPrompt,
            thought: cleanThought.isEmpty ? motorPlan.thought : cleanThought,
            recalledMemoryBlock: recalledBlock,
            recalledMemoryCount: recalledEntries.count,
            motorPlan: motorPlan,
            mujocoCommands: mujocoCommands,
            beatAnchors: beatAnchors,
            primaryTargetWorldMeters: primaryWorldMeters,
            gaze: gaze,
            hands: hands,
            face: face,
            speech: speech,
            bubble: bubble,
            usedVisionModel: usedVisionModel,
            usedOfflineFallback: usedOfflineFallback
        )
    }

    /// Transcribes recorded 16 kHz WAV audio via Parakeet STT (`VoiceBridge`) and runs the full consciousness loop.
    @discardableResult
    public func processVoiceCommand(
        wavData: Data,
        characterNormXY: SIMD2<Float> = SIMD2<Float>(500, 860),
        speakReply: Bool? = nil
    ) async throws -> ConsciousnessDirective {
        guard let voice else {
            throw VoiceBridgeError.invalidEndpoint
        }
        let transcript = try await voice.transcribe(wavData: wavData)
        return try await process(
            userPrompt: transcript.text,
            characterNormXY: characterNormXY,
            speakReply: speakReply
        )
    }

    /// Re-resolves the active primary gaze/pointing anchor at 60 Hz using current `WindowWorldModel` frames,
    /// keeping Mushroom's gaze & pointing locked onto a window even while the user drags it!
    public func resolveLivePrimaryTargetWorldMeters() -> SIMD3<Float>? {
        guard let anchor = lastDirective?.gaze.anchoredTarget else { return nil }
        return windowWorld.resolveTargetWorldMeters(anchor)
    }

    /// One-call wiring helper connecting Phase 4 Consciousness directly to Phase 1/2/3 embodied controllers:
    /// `CharacterRuntime` (body motor plans), `GazeController` (neck/head target),
    /// `HandPoseController` (40-finger left/right presets), `FaceExpressionController` (emotion + real-time TTS lip-sync),
    /// `MuJoCoControlClient` (structured Phase 1 `--control-udp` steering & multi-step skill sequences),
    /// and `onBubble` (floating speech/thought bubble UI).
    public func bindActuators(
        runtime: CharacterRuntime? = nil,
        gaze: GazeController? = nil,
        hands: HandPoseController? = nil,
        face: FaceExpressionController? = nil,
        mujocoControl: MuJoCoControlClient? = nil,
        onBubble: (@Sendable (SpeechBubbleDirective) -> Void)? = nil
    ) {
        if let onBubble {
            self.onSpeechBubble = onBubble
        }
        self.onDirective = { [weak runtime, weak gaze, weak hands, weak face] directive in
            runtime?.enqueuePlan(directive.motorPlan)

            if let mujocoControl, let cmd = directive.primaryMuJoCoCommand {
                _ = mujocoControl.send(cmd)
            }

            if let gaze {
                if let normXY = directive.gaze.targetNormXY {
                    // Prefer normalizedScreenPoint so GazeController projects onto its natural screenPlaneZ depth
                    // instead of WindowWorldModel's z=0 floor plane (which would otherwise saturate yaw early).
                    gaze.setTarget(.normalizedScreenPoint(normXY))
                } else if let worldPt = directive.gaze.targetWorldMeters {
                    gaze.setTarget(.worldPoint(worldPt))
                } else if directive.gaze.trackCursorWhenIdle {
                    gaze.setTarget(.cursor)
                } else {
                    gaze.setTarget(.neutral)
                }
            }

            if let hands {
                let left = HandPreset(rawValue: directive.hands.leftPreset.rawValue) ?? .relaxed
                let right = HandPreset(rawValue: directive.hands.rightPreset.rawValue) ?? .relaxed
                hands.setPresets(left: left, right: right)
            }

            if let face {
                let emotion = FacialEmotion(rawValue: directive.face.emotion.rawValue) ?? .neutral
                face.setEmotion(emotion, intensity: directive.face.intensity)
            }
        }

        if let face {
            self.onLipSyncBuffer = { [weak face] buffer in
                face?.updateAudioBuffer(buffer)
            }
            self.onLipSyncAmplitude = { [weak face] rms in
                face?.updateAudioAmplitude(rms: rms)
            }
        }
    }

    /// Deterministic `/v1/ground` call against `local_voice_server.py` for precision single-element grounding.
    public func groundUIElement(
        target: String,
        frame: CapturedScreenFrame,
        contextHint: String = "",
        refine: Bool = false,
        serverBaseURL: URL? = nil,
        transport: any VoiceHTTPTransport = URLSessionVoiceTransport()
    ) async throws -> HoloGroundingPoint {
        let base = serverBaseURL ?? voice?.config.baseURL ?? URL(string: "http://127.0.0.1:18432")!
        let url = base.appendingPathComponent("v1/ground")
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "image_url": frame.dataURL,
            "target": target,
            "context_hint": contextHint,
            "refine": refine,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, http) = try await transport.send(req)
        guard (200..<300).contains(http.statusCode) else {
            throw VoiceBridgeError.httpStatus(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(HoloGroundingPoint.self, from: data)
    }

    // MARK: - Smart Offline Natural-Language Intent & Memory Planner

    /// Detects whether a prompt benefits from a live desktop screenshot.
    public static func requiresVisualContext(for prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let hints = [
            "screen", "looking at", "browser", "chrome", "safari", "arc", "firefox",
            "window", "tab", "button", "icon", "error", "xcode", "terminal", "code",
            "spotify", "slack", "app", "desktop", "there", "that", "show me", "see",
            "what is on", "what's on", "read ", "point at", "click", "climb", "over to"
        ]
        return hints.contains(where: { lower.contains($0) })
    }

    /// Detects memory-recall questions like "what do you remember about me?".
    public static func isMemoryIntrospectionPrompt(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let hints = [
            "remember", "about me", "who am i", "what do you know", "my favorite",
            "my favourite", "my preferences", "my name", "my projects", "my orders"
        ]
        return hints.contains(where: { lower.contains($0) })
    }

    /// Formats open macOS desktop windows in Holo `[0, 1000]` coordinates for Holo-3.1-4B context.
    public static func summarizeVisibleWindows(_ windows: [DesktopWindowBox], bounds: CGRect, limit: Int = 8) -> String {
        guard !windows.isEmpty, bounds.width > 0, bounds.height > 0 else { return "" }
        return windows.prefix(limit).map { win in
            let center = CGPoint(x: win.framePoints.midX, y: win.framePoints.midY)
            let norm = ScreenCaptureService.normalizePoint(center, in: bounds)
            return "- \(win.ownerName) @ [\(Int(norm.x)), \(Int(norm.y))]"
        }.joined(separator: "\n")
    }

    /// Rich human-like offline natural-language intent mapper used when local Holo-3.1-4B server is offline.
    /// Splits multi-step human requests, resolves matching open macOS windows, answers memory queries from SQLite,
    /// and maps arbitrary physical actions to the 23 pretrained Meta Motivo skills + steering!
    public static func planOfflineIntent(
        userPrompt: String,
        recalledEntries: [BridgeMemoryEntry],
        windows: [DesktopWindowBox],
        screenBounds: CGRect,
        characterNormXY: SIMD2<Float>
    ) -> ConsciousnessThoughtPlan {
        let lower = userPrompt.lowercased()

        // 1. Memory introspection ("what do you remember about me?")
        if isMemoryIntrospectionPrompt(userPrompt) {
            if !recalledEntries.isEmpty {
                let topFacts = recalledEntries.prefix(3).map(\.content).joined(separator: " ")
                return ConsciousnessThoughtPlan(
                    thought: "Recalled \(recalledEntries.count) memories from mushroom_brain.sqlite.",
                    reply: "Here's what I remember: \(topFacts)",
                    emotion: "happy",
                    leftHand: "relaxed",
                    rightHand: "wave",
                    beats: [
                        ConsciousnessBeatPlan(
                            motionPrompt: "turn to face user and wave warmly",
                            surfaceMode: "in_place",
                            mujocoSkill: "wave",
                            durationSec: 3.0,
                            style: "happy",
                            faceUser: true
                        )
                    ]
                )
            }
            return ConsciousnessThoughtPlan(
                thought: "Checked mushroom_brain.sqlite; no matching personal memories yet.",
                reply: "I don't have any saved notes about that yet — tell me something and I'll keep it in mind!",
                emotion: "curious",
                leftHand: "relaxed",
                rightHand: "openPalm",
                beats: [
                    ConsciousnessBeatPlan(
                        motionPrompt: "turn to face user attentively",
                        surfaceMode: "in_place",
                        mujocoSkill: "stand",
                        durationSec: 2.5,
                        style: "curious",
                        faceUser: true
                    )
                ]
            )
        }

        // 2. Match referenced macOS window if user mentions a desktop app ("my browser", "terminal", "xcode")
        let matchedWindow = findMatchingWindow(for: lower, in: windows)
        let matchedWindowNorm: [Float]? = matchedWindow.map { win in
            let pt = CGPoint(x: win.framePoints.midX, y: win.framePoints.midY)
            let norm = ScreenCaptureService.normalizePoint(pt, in: screenBounds)
            return [norm.x, norm.y]
        }

        // 3. Split multi-clause requests into ordered physical beats
        let clauses = splitActionClauses(userPrompt)
        var beats: [ConsciousnessBeatPlan] = []
        var sawVisualDescribe = lower.contains("looking at") || lower.contains("what is on") || lower.contains("what's on") || lower.contains("tell me what")

        for clause in clauses {
            let cLow = clause.lowercased()
            if cLow.contains("tell me what") || cLow.contains("looking at") || cLow.contains("what i'm") || cLow.contains("describe") {
                sawVisualDescribe = true
                continue
            }
            if let skill = inferMuJoCoSkill(from: cLow) {
                let isLocomotion = ["walk", "jog", "run", "sprint"].contains(skill)
                let wantsWindowTarget = (isLocomotion || skill == "point_right" || cLow.contains("point")) && matchedWindowNorm != nil
                let surface: String = (skill == "jump" || skill == "jump_high") ? "airborne_jump" : (isLocomotion ? "floor" : "in_place")
                let dur: Float = {
                    switch skill {
                    case "jump", "jump_high": return 1.6
                    case "walk", "jog", "run", "sprint": return 2.8
                    case "sit", "lie_down", "balance_one_leg", "yoga": return 4.5
                    case "wave", "stretch", "spin", "hand_on_head": return 2.8
                    default: return 2.5
                    }
                }()
                let shouldFace = cLow.contains("at me") || cLow.contains("face me") || skill == "wave" || skill == "sit"
                beats.append(ConsciousnessBeatPlan(
                    motionPrompt: clause,
                    surfaceMode: surface,
                    mujocoSkill: skill,
                    targetNormXY: wantsWindowTarget ? matchedWindowNorm : nil,
                    durationSec: dur,
                    faceUser: shouldFace
                ))
            }
        }

        if beats.isEmpty {
            let fallbackSkill = inferMuJoCoSkill(from: lower) ?? "stand"
            beats.append(ConsciousnessBeatPlan(
                motionPrompt: userPrompt,
                surfaceMode: fallbackSkill == "jump" ? "airborne_jump" : "floor",
                mujocoSkill: fallbackSkill,
                targetNormXY: matchedWindowNorm,
                durationSec: 3.0,
                faceUser: true
            ))
        }

        // 4. Derive natural emotion, hand gesture, thought, and spoken reply
        let motorBeats = beats.map {
            MotorBeatPlan(
                motion_prompt: $0.motionPrompt,
                target_norm_xy: $0.targetNormXY,
                surface_mode: SurfaceMode(rawValue: $0.surfaceMode ?? "floor") ?? .floor,
                duration_sec: $0.durationSec
            )
        }
        let targetXY: SIMD2<Float>? = matchedWindowNorm.map { SIMD2<Float>($0[0], $0[1]) }
        let handDir = inferHandDirective(
            userPrompt: userPrompt,
            beats: motorBeats,
            characterNormXY: characterNormXY,
            primaryTargetNormXY: targetXY,
            primaryTargetWorldMeters: nil
        )
        let faceDir = inferFaceDirective(userPrompt: userPrompt, thought: nil, beats: motorBeats)

        let actionSummary = beats.map { $0.mujocoSkill ?? $0.motionPrompt }.joined(separator: " → ")
        let thought: String
        let reply: String
        if sawVisualDescribe {
            if let win = matchedWindow {
                thought = "Heading toward \(win.ownerName) (\(actionSummary)); local Holo-3.1-4B vision server offline for pixel reading."
                reply = "Heading over to \(win.ownerName)! Start start-consciousness.sh so my Holo-3.1-4B eyes can read what's inside it too."
            } else {
                thought = "Executing \(actionSummary); Holo-3.1-4B vision server offline for pixel inspection."
                reply = "On it! Start start-consciousness.sh whenever you want my Holo-3.1-4B vision to inspect what's on your screen."
            }
        } else if let win = matchedWindow {
            thought = "Spotted \(win.ownerName) on desktop; performing \(actionSummary)."
            reply = "Heading right over to \(win.ownerName)!"
        } else {
            thought = "Planning human sequence: \(actionSummary)."
            reply = composeHumanActionReply(for: beats)
        }

        return ConsciousnessThoughtPlan(
            thought: thought,
            reply: reply,
            emotion: faceDir.emotion.rawValue,
            leftHand: handDir.leftPreset.rawValue,
            rightHand: handDir.rightPreset.rawValue,
            beats: beats
        )
    }

    private static func composeHumanActionReply(for beats: [ConsciousnessBeatPlan]) -> String {
        let skills = beats.compactMap(\.mujocoSkill)
        if skills.contains("balance_one_leg") || skills.contains("yoga") {
            return "Watch this balance!"
        }
        if skills.contains("jump") && skills.contains("wave") {
            return "Big jump and a wave for you!"
        }
        if skills.contains("sit") {
            return "Taking a seat right here."
        }
        if skills.contains("stretch") {
            return "Ooh, a good stretch feels great!"
        }
        if skills.contains("wave") {
            return "Hey there!"
        }
        if skills.contains("lie_down") {
            return "Taking a quick breather on the floor."
        }
        if skills.contains("getup") {
            return "Popping right back up!"
        }
        if let first = beats.first {
            return "On it — \(first.motionPrompt)."
        }
        return "Ready!"
    }

    private static func splitActionClauses(_ text: String) -> [String] {
        var parts = [text]
        for sep in [", and then ", " and then ", ", then ", " then ", ", and ", " and ", ", ", "; "] {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty }
    }

    private static func findMatchingWindow(for lowerPrompt: String, in windows: [DesktopWindowBox]) -> DesktopWindowBox? {
        guard !windows.isEmpty else { return nil }
        let appAliases: [(hint: String, owners: [String])] = [
            ("browser", ["chrome", "safari", "arc", "firefox", "brave", "edge", "dia", "opera", "zen"]),
            ("chrome", ["chrome"]),
            ("safari", ["safari"]),
            ("arc", ["arc"]),
            ("terminal", ["terminal", "iterm", "warp", "ghostty", "kitty", "alacritty"]),
            ("xcode", ["xcode"]),
            ("editor", ["cursor", "code", "antigravity", "zed", "xcode"]),
            ("spotify", ["spotify"]),
            ("slack", ["slack"]),
            ("finder", ["finder"]),
            ("notes", ["notes"]),
            ("messages", ["messages"])
        ]
        for entry in appAliases where lowerPrompt.contains(entry.hint) {
            if let hit = windows.first(where: { win in
                let ownerLow = win.ownerName.lowercased()
                return entry.owners.contains(where: { ownerLow.contains($0) })
            }) {
                return hit
            }
        }
        return windows.first { win in
            let ownerLow = win.ownerName.lowercased()
            return ownerLow.count >= 3 && lowerPrompt.contains(ownerLow)
        }
    }

    // MARK: - Beat -> Phase 1 MuJoCo Control Command Compiler

    /// Translates planned beats into structured Phase 1 `--control-udp` commands matching #32 1:1.
    public static func buildMuJoCoCommands(
        from beats: [ConsciousnessBeatPlan],
        userPrompt: String,
        characterNormXY: SIMD2<Float>
    ) -> [MuJoCoControlCommand] {
        let lowerPrompt = userPrompt.lowercased()

        // Immediate physical reactions
        if lowerPrompt.contains("shove") || lowerPrompt.contains("push me") || lowerPrompt.contains("push him") {
            return [.shove(forceNewtons: 400.0)]
        }
        if lowerPrompt == "reset" || lowerPrompt.contains("reset position") {
            return [.reset]
        }
        if lowerPrompt.contains("fall") && (lowerPrompt.contains("get up") || lowerPrompt.contains("getup")) {
            return [.getup(fall: true, posture: "supine")]
        }

        var commands: [MuJoCoControlCommand] = []
        var idx = 0
        while idx < beats.count {
            let beat = beats[idx]
            let skill = resolveCanonicalMuJoCoSkill(
                explicit: beat.mujocoSkill,
                prompt: beat.motionPrompt
            )

            // If this beat is locomotion with a screen target, emit a real `goto(x, y, speed, arriveSkill, arriveYaw)`!
            if ["walk", "jog", "run", "sprint"].contains(skill),
               let xy = HoloConsciousnessBrain.scaleNormPairIfUnit(beat.targetNormXY),
               xy.count >= 2 {
                let worldXZ = mapNormScreenToSMPLGround(
                    targetNormXY: SIMD2<Float>(xy[0], xy[1]),
                    characterNormXY: characterNormXY
                )
                let speed = (skill == "sprint" || skill == "run") ? "run" : (skill == "jog" ? "jog" : "walk")
                // Peek if the very next beat is a stationary arrival pose (e.g. sit/wave/point/stand)
                var arriveSkill: String? = nil
                if idx + 1 < beats.count {
                    let nextSkill = resolveCanonicalMuJoCoSkill(
                        explicit: beats[idx + 1].mujocoSkill,
                        prompt: beats[idx + 1].motionPrompt
                    )
                    if !["walk", "jog", "run", "sprint"].contains(nextSkill) {
                        arriveSkill = nextSkill
                    }
                }
                commands.append(.goto(
                    x: worldXZ.x,
                    y: worldXZ.y,
                    speed: speed,
                    arriveSkill: arriveSkill,
                    arriveYaw: 0.0
                ))
                if arriveSkill != nil {
                    idx += 2
                    continue
                }
            } else if skill == "getup" {
                commands.append(.getup(fall: false, posture: nil))
            } else {
                if beat.faceUser == true && (beat.motionPrompt.lowercased().contains("face") || beat.motionPrompt.lowercased().contains("at me")) {
                    commands.append(.face(yaw: 0.0))
                }
                commands.append(.skill(name: skill, durationSeconds: beat.durationSec ?? 2.5))
            }
            idx += 1
        }

        if commands.isEmpty {
            let inferred = inferMuJoCoSkill(from: lowerPrompt) ?? "stand"
            commands.append(.skill(name: inferred, durationSeconds: 2.5))
        }
        return commands
    }

    /// Maps Holo `[0, 1000]` screen coordinates to bounded SMPL ground-plane `(x, z)` meters for MuJoCo `goto`.
    /// Note: SMPL `+X` is character-left / viewer-right depending on camera; keeps stage comfortably within `[-1.8, 1.8]m`.
    public static func mapNormScreenToSMPLGround(
        targetNormXY: SIMD2<Float>,
        characterNormXY: SIMD2<Float>
    ) -> SIMD2<Float> {
        let nx = (min(1000, max(0, targetNormXY.x)) - 500.0) / 500.0 // [-1, +1] left..right
        let ny = (min(1000, max(0, targetNormXY.y)) - 500.0) / 500.0 // [-1, +1] top..bottom
        let smplX = nx * 1.6
        let smplZ = ny * 0.65
        return SIMD2<Float>(smplX, smplZ)
    }

    public static func resolveCanonicalMuJoCoSkill(explicit: String?, prompt: String) -> String {
        if let explicit {
            let clean = explicit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if MuJoCoControlCommand.knownSkills.contains(clean) {
                return clean
            }
        }
        return inferMuJoCoSkill(from: prompt.lowercased()) ?? "stand"
    }

    /// Maps free-form natural English phrases to the exact 23 Meta Motivo S-1 skills from #32.
    public static func inferMuJoCoSkill(from lowerPrompt: String) -> String? {
        if lowerPrompt.contains("one leg") || lowerPrompt.contains("single leg") || lowerPrompt.contains("balance") {
            return "balance_one_leg"
        }
        if lowerPrompt.contains("yoga") || lowerPrompt.contains("tree pose") {
            return "yoga"
        }
        if lowerPrompt.contains("hand on head") || lowerPrompt.contains("hands on head") {
            return "hand_on_head"
        }
        if lowerPrompt.contains("get up") || lowerPrompt.contains("getup") || lowerPrompt.contains("stand up") {
            return "getup"
        }
        if lowerPrompt.contains("lie down") || lowerPrompt.contains("lay down") || lowerPrompt.contains("nap") || lowerPrompt.contains("sleep") {
            return "lie_down"
        }
        if lowerPrompt.contains("lie on back") || lowerPrompt.contains("supine") {
            return "lie_up"
        }
        if lowerPrompt.contains("high jump") || lowerPrompt.contains("jump high") || lowerPrompt.contains("leap high") {
            return "jump_high"
        }
        if lowerPrompt.contains("jump") || lowerPrompt.contains("hop") || lowerPrompt.contains("leap") {
            return "jump"
        }
        if lowerPrompt.contains("sit") || lowerPrompt.contains("seat") {
            return "sit"
        }
        if lowerPrompt.contains("crouch") || lowerPrompt.contains("squat") || lowerPrompt.contains("duck") {
            return "crouch"
        }
        if lowerPrompt.contains("crawl") {
            return "crawl"
        }
        if lowerPrompt.contains("stretch") || lowerPrompt.contains("yawn") {
            return "stretch"
        }
        if lowerPrompt.contains("wave") || lowerPrompt.contains("hello") || lowerPrompt.contains("greet") || lowerPrompt.contains("bye") {
            return "wave"
        }
        if lowerPrompt.contains("point") {
            return "point_right"
        }
        if lowerPrompt.contains("raise") || lowerPrompt.contains("cheer") || lowerPrompt.contains("celebrate") || lowerPrompt.contains("peace") {
            return "raise_arms"
        }
        if lowerPrompt.contains("spin") || lowerPrompt.contains("twirl") || lowerPrompt.contains("dance") {
            return "spin"
        }
        if lowerPrompt.contains("turn left") {
            return "turn_left"
        }
        if lowerPrompt.contains("turn right") {
            return "turn_right"
        }
        if lowerPrompt.contains("sprint") || lowerPrompt.contains("run fast") {
            return "sprint"
        }
        if lowerPrompt.contains("run") {
            return "run"
        }
        if lowerPrompt.contains("jog") {
            return "jog"
        }
        if lowerPrompt.contains("walk") || lowerPrompt.contains("go to") || lowerPrompt.contains("head over") || lowerPrompt.contains("come over") || lowerPrompt.contains("stroll") {
            return "walk"
        }
        if lowerPrompt.contains("stand") || lowerPrompt.contains("stop") || lowerPrompt.contains("idle") || lowerPrompt.contains("relax") {
            return "stand"
        }
        return nil
    }

    // MARK: - Pure Directive Inference Helpers

    public static func buildEnrichedInstruction(userPrompt: String, recalledMemoryBlock: String) -> String {
        let cleanMem = recalledMemoryBlock.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMem.isEmpty else { return userPrompt }
        return """
        User request: \(userPrompt)

        Relevant personal memory:
        \(cleanMem)
        """
    }

    public static func extractTargetNormXY(from beat: MotorBeatPlan) -> SIMD2<Float>? {
        if let xy = HoloConsciousnessBrain.scaleNormPairIfUnit(beat.target_norm_xy), xy.count >= 2 {
            return SIMD2<Float>(min(1000, max(0, xy[0])), min(1000, max(0, xy[1])))
        }
        if let bbox = beat.target_bbox_norm, bbox.count >= 4 {
            let cx = (bbox[0] + bbox[2]) * 0.5
            let cy = (bbox[1] + bbox[3]) * 0.5
            return SIMD2<Float>(min(1000, max(0, cx)), min(1000, max(0, cy)))
        }
        return nil
    }

    /// Maps prompt + motor beats + target position into left/right 40-finger hand presets.
    public static func inferHandDirective(
        userPrompt: String,
        beats: [MotorBeatPlan],
        characterNormXY: SIMD2<Float>,
        primaryTargetNormXY: SIMD2<Float>?,
        primaryTargetWorldMeters: SIMD3<Float>?
    ) -> HandDirective {
        let firstBeat = beats.first
        let combined = (userPrompt + " " + beats.map(\.motion_prompt).joined(separator: " ")).lowercased()

        // 1. Climbing / ledge grab takes precedence for physical contact
        if firstBeat?.surface_mode == .windowEdgeClimb
            || combined.contains("climb")
            || combined.contains("grab ledge")
            || combined.contains("hang on") {
            return HandDirective(leftPreset: .grabLedge, rightPreset: .grabLedge)
        }

        // 2. Explicit pointing (or visual "show me / where is / look at" with a grounded target)
        let wantsPoint = combined.contains("point")
            || (primaryTargetNormXY != nil && (
                combined.contains("show me")
                || combined.contains("where is")
                || combined.contains("look at")
                || combined.contains("error")
                || combined.contains("button")
                || combined.contains("icon")
            ))
        if wantsPoint {
            let useLeftHand = (primaryTargetNormXY?.x ?? characterNormXY.x) < characterNormXY.x
            return HandDirective(
                leftPreset: useLeftHand ? .point : .relaxed,
                rightPreset: useLeftHand ? .relaxed : .point,
                pointingTargetNormXY: primaryTargetNormXY,
                pointingTargetWorldMeters: primaryTargetWorldMeters
            )
        }

        // 3. Social / expressive hand presets
        if combined.contains("wave") || combined.contains("hello") || combined.contains("greet") || combined.contains("bye") {
            return HandDirective(leftPreset: .relaxed, rightPreset: .wave)
        }
        if combined.contains("peace") || combined.contains("victory") {
            return HandDirective(leftPreset: .relaxed, rightPreset: .peace)
        }
        if combined.contains("fist") || combined.contains("punch") || combined.contains("power") || combined.contains("cheer") {
            return HandDirective(leftPreset: .fist, rightPreset: .fist)
        }
        if combined.contains("stop") || combined.contains("high five") || combined.contains("open palm") || combined.contains("wait") || combined.contains("one leg") || combined.contains("balance") {
            return HandDirective(leftPreset: .openPalm, rightPreset: .openPalm)
        }

        return HandDirective(leftPreset: .relaxed, rightPreset: .relaxed)
    }

    /// Maps beat style, thought, and prompt into Phase 3's 7 facial emotion states.
    public static func inferFaceDirective(
        userPrompt: String,
        thought: String?,
        beats: [MotorBeatPlan]
    ) -> FaceDirective {
        let styleText = beats.compactMap(\.style).joined(separator: " ").lowercased()
        let combined = ([userPrompt, thought ?? "", styleText] + beats.map(\.motion_prompt))
            .joined(separator: " ")
            .lowercased()

        if combined.contains("sleep") || combined.contains("yawn") || combined.contains("tired") || combined.contains("nap") || combined.contains("lie down") {
            return FaceDirective(emotion: .sleepy, intensity: 0.9)
        }
        if combined.contains("proud") || combined.contains("victory") || combined.contains("nailed") || combined.contains("peace") || combined.contains("get up") || combined.contains("getup") {
            return FaceDirective(emotion: .proud, intensity: 0.95)
        }
        if combined.contains("error") || combined.contains("crash") || combined.contains("surpris") || combined.contains("wow") || combined.contains("alert") || combined.contains("shove") {
            return FaceDirective(emotion: .surprised, intensity: 0.9)
        }
        if combined.contains("happy") || combined.contains("excited") || combined.contains("cheer") || combined.contains("wave") || combined.contains("dance") || combined.contains("smile") || combined.contains("stretch") {
            return FaceDirective(emotion: .happy, intensity: 0.95)
        }
        if combined.contains("curious") || combined.contains("where") || combined.contains("find") || combined.contains("inspect") || combined.contains("check") || combined.contains("look at") || combined.contains("looking at") {
            return FaceDirective(emotion: .curious, intensity: 0.85)
        }
        if combined.contains("focus") || combined.contains("climb") || combined.contains("sprint") || combined.contains("code") || combined.contains("terminal") || combined.contains("build") || combined.contains("one leg") || combined.contains("yoga") || combined.contains("balance") {
            return FaceDirective(emotion: .focused, intensity: 0.85)
        }
        return FaceDirective(emotion: .neutral, intensity: 1.0)
    }

    /// Produces a clean, natural, TTS-friendly reply without markdown symbols.
    public static func composeSpokenReply(
        userPrompt: String,
        plan: CharacterMotorPlan,
        hasGroundedTarget: Bool
    ) -> String {
        if let thought = plan.thought?.trimmingCharacters(in: .whitespacesAndNewlines),
           !thought.isEmpty,
           !thought.lowercased().hasPrefix("fast direct motor path") {
            let cleaned = sanitizeSpeechText(thought)
            if !cleaned.isEmpty {
                return cleaned.count <= 180 ? cleaned : String(cleaned.prefix(177)) + "..."
            }
        }
        guard let first = plan.beats.first else { return "" }
        if hasGroundedTarget {
            return "Found it right there! \(first.motion_prompt)."
        }
        return "On it — \(first.motion_prompt)."
    }

    public static func sanitizeSpeechText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "[*_`#~]+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func emitDirective(_ directive: ConsciousnessDirective) {
        let (dirHandler, bubbleHandler) = lock.withLock { () -> ((@Sendable (ConsciousnessDirective) -> Void)?, (@Sendable (SpeechBubbleDirective) -> Void)?) in
            _lastDirective = directive
            return (_onDirective, _onSpeechBubble)
        }
        dirHandler?(directive)
        if !directive.bubble.isEmpty {
            bubbleHandler?(directive.bubble)
        }
    }
}
