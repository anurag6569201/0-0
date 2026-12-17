import Foundation
import simd

public struct MotorBeatPlan: Codable, Sendable, Equatable {
    public let motion_prompt: String
    public let style: String?
    public let target_norm_xy: [Float]?
    public let target_bbox_norm: [Float]?
    public let surface_mode: SurfaceMode
    public let duration_sec: Float?
    public let joint_constraints: [JointConstraint]?

    public init(
        motion_prompt: String,
        style: String? = "neutral",
        target_norm_xy: [Float]? = nil,
        target_bbox_norm: [Float]? = nil,
        surface_mode: SurfaceMode = .floor,
        duration_sec: Float? = nil,
        joint_constraints: [JointConstraint]? = nil
    ) {
        self.motion_prompt = motion_prompt
        self.style = style
        self.target_norm_xy = target_norm_xy
        self.target_bbox_norm = target_bbox_norm
        self.surface_mode = surface_mode
        self.duration_sec = duration_sec
        self.joint_constraints = joint_constraints
    }
}

public struct CharacterMotorPlan: Codable, Sendable, Equatable {
    public let thought: String?
    public let beats: [MotorBeatPlan]

    public init(thought: String? = nil, beats: [MotorBeatPlan]) {
        self.thought = thought
        self.beats = beats
    }
}

/// Client for local **Holo3.1-4B** (or **Holo3.1-0.8B** on 16GB Macs) served via
/// OpenAI-compatible `/v1/chat/completions` (`llama-server`, `mlx_vlm.server`, or Ollama).
///
/// Includes a zero-latency fast path for simple direct commands ("jump", "run", "wave")
/// so the 4B VLM only runs when visual UI understanding / coordinate grounding is needed.
public final class HoloVisionPlanner: Sendable {
    public struct Config: Sendable {
        public var endpointURL: URL
        public var modelName: String
        public var timeoutSeconds: TimeInterval

        public init(
            endpointURL: URL = URL(string: "http://127.0.0.1:8080/v1/chat/completions")!,
            modelName: String = "mlx-community/Holo-3.1-4B-4bit",
            timeoutSeconds: TimeInterval = 20.0
        ) {
            self.endpointURL = endpointURL
            self.modelName = modelName
            self.timeoutSeconds = timeoutSeconds
        }
    }

    public let config: Config

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Instant (<0.1 ms) parser for non-visual direct motor commands (bypasses VLM completely).
    public func tryFastDirectPlan(for userText: String) -> CharacterMotorPlan? {
        let lower = userText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visualHints = ["button", "window", "icon", "error", "tab", "top", "bar", "click", "terminal", "xcode", "chrome", "safari", "spotify", "there", "that", "here"]
        if visualHints.contains(where: { lower.contains($0) }) {
            return nil
        }

        // Split compound motion commands like "jump and run" into sequential beats
        let parts = lower
            .components(separatedBy: CharacterSet(charactersIn: ",;"))
            .flatMap { $0.components(separatedBy: " and then ") }
            .flatMap { $0.components(separatedBy: " then ") }
            .flatMap { $0.components(separatedBy: " and ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !parts.isEmpty else { return nil }

        let knownVerbs = ["jump", "run", "walk", "jog", "sprint", "climb", "sit", "stand", "wave", "dance", "yawn", "sleep", "idle", "stop", "point", "stretch"]
        let allDirect = parts.allSatisfy { part in knownVerbs.contains(where: { part.contains($0) }) }
        guard allDirect else { return nil }

        let beats: [MotorBeatPlan] = parts.map { p in
            let mode: SurfaceMode
            let dur: Float
            if p.contains("jump") {
                mode = .airborneJump; dur = 1.1
            } else if p.contains("climb") {
                mode = .windowEdgeClimb; dur = 3.0
            } else if p.contains("sit") || p.contains("sleep") {
                mode = .windowTop; dur = 4.0
            } else if p.contains("run") || p.contains("walk") || p.contains("jog") || p.contains("sprint") {
                mode = .floor; dur = 3.5
            } else {
                mode = .inPlace; dur = 2.5
            }
            return MotorBeatPlan(
                motion_prompt: p,
                style: "neutral",
                target_norm_xy: nil,
                target_bbox_norm: nil,
                surface_mode: mode,
                duration_sec: dur,
                joint_constraints: nil
            )
        }
        return CharacterMotorPlan(thought: "Fast direct motor path (no VLM needed)", beats: beats)
    }

    /// Calls local Holo3.1-4B / 0.8B with a desktop screenshot (PNG/JPEG data) + user instruction
    /// and decodes its native `dispatch_character_plan` function call with `[0, 1000]` coordinates.
    public func planWithVision(
        userInstruction: String,
        screenshotData: Data,
        mimeType: String = "image/jpeg",
        characterNormXY: SIMD2<Float>
    ) async throws -> CharacterMotorPlan {
        if let fast = tryFastDirectPlan(for: userInstruction) {
            return fast
        }

        let b64 = screenshotData.base64EncodedString()
        let systemPrompt = """
        You are the visual brain of Mushroom, a 3D physical desktop character living on macOS.
        Given a desktop screenshot and the user's request, locate the exact UI elements in normalized [0, 1000] coordinates (top-left origin) and call `dispatch_character_plan` with 1 to 6 smooth physical movement beats.
        For creative or novel poses (e.g., yoga tree pose, swimming on the floor, pointing at a specific pixel), write a clear physical `motion_prompt` and optionally add sparse `joint_constraints` (pelvis-local meters: +X left, +Y up, +Z forward) for MaskedMimic pose inpainting.
        Current character position: [\(Int(characterNormXY.x)), \(Int(characterNormXY.y))].
        """

        let body: [String: Any] = [
            "model": config.modelName,
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": systemPrompt],
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": userInstruction],
                        ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(b64)"]],
                    ],
                ],
            ],
            "tools": [Self.toolDefinition()],
            "tool_choice": ["type": "function", "function": ["name": "dispatch_character_plan"]],
        ]

        var req = URLRequest(url: config.endpointURL)
        req.httpMethod = "POST"
        req.timeoutInterval = config.timeoutSeconds
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "HoloVisionPlanner", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Holo3.1 server returned non-2xx status"
            ])
        }
        return try Self.decodeToolCallResponse(data)
    }

    public static func decodeToolCallResponse(_ data: Data) throws -> CharacterMotorPlan {
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any]
        else {
            throw NSError(domain: "HoloVisionPlanner", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Malformed OpenAI chat completion payload"
            ])
        }

        if let toolCalls = message["tool_calls"] as? [[String: Any]],
           let fn = toolCalls.first?["function"] as? [String: Any],
           let argsStr = fn["arguments"] as? String,
           let argsData = argsStr.data(using: .utf8) {
            return try JSONDecoder().decode(CharacterMotorPlan.self, from: argsData)
        }

        // Fallback if server returns raw JSON in content
        if let content = message["content"] as? String,
           let start = content.firstIndex(of: "{"),
           let end = content.lastIndex(of: "}"),
           let sliceData = String(content[start...end]).data(using: .utf8) {
            return try JSONDecoder().decode(CharacterMotorPlan.self, from: sliceData)
        }

        throw NSError(domain: "HoloVisionPlanner", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "No dispatch_character_plan tool call found in Holo3.1 output"
        ])
    }

    private static func toolDefinition() -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": "dispatch_character_plan",
                "description": "Dispatch a physical multi-beat plan grounded in [0, 1000] screen coordinates.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "thought": ["type": "string"],
                        "beats": [
                            "type": "array",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "motion_prompt": ["type": "string"],
                                    "style": ["type": "string"],
                                    "target_norm_xy": ["type": "array", "items": ["type": "number"]],
                                    "target_bbox_norm": ["type": "array", "items": ["type": "number"]],
                                    "surface_mode": ["type": "string"],
                                    "duration_sec": ["type": "number"],
                                    "joint_constraints": [
                                        "type": "array",
                                        "items": [
                                            "type": "object",
                                            "properties": [
                                                "joint": ["type": "string"],
                                                "local_xyz": ["type": "array", "items": ["type": "number"]],
                                            ],
                                            "required": ["joint", "local_xyz"],
                                        ],
                                    ],
                                ],
                                "required": ["motion_prompt", "surface_mode"],
                            ],
                        ],
                    ],
                    "required": ["beats"],
                ],
            ],
        ]
    }
}
