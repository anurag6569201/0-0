import AppKit
import CoreML
import Darwin
import Foundation
import MacCharacterCore
import SceneKit

// MARK: - CLI Options

enum AvatarChoice: String {
    case human
    case mushroom

    static func parse(_ raw: String) -> AvatarChoice {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "human", "human_v2", "v2", "realistic":
            return .human
        default:
            return .mushroom
        }
    }
}

struct AppLaunchOptions {
    var verify: Bool = false
    var useMuJoCo: Bool = false
    var avatar: AvatarChoice? = nil
    var mujocoPort: UInt16 = 19870
    var mujocoPortExplicit: Bool = false
    var mujocoControlPort: UInt16 = 19871

    static func parse(_ args: [String]) -> AppLaunchOptions {
        var opts = AppLaunchOptions()
        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--verify":
                opts.verify = true
            case "--mujoco":
                opts.useMuJoCo = true
            case "--avatar":
                if i + 1 < args.count {
                    opts.avatar = AvatarChoice.parse(args[i + 1])
                    i += 1
                }
            case "--mujoco-port":
                if i + 1 < args.count, let p = UInt16(args[i + 1]) {
                    opts.mujocoPort = p
                    opts.mujocoPortExplicit = true
                    i += 1
                }
            case "--mujoco-control-port":
                if i + 1 < args.count, let p = UInt16(args[i + 1]) {
                    opts.mujocoControlPort = p
                    i += 1
                }
            default:
                break
            }
            i += 1
        }
        return opts
    }
}

// MARK: - Embodied Stack Container

struct EmbodiedStack {
    let runtime: CharacterRuntime
    let mujocoBackend: MuJoCoStreamBackend?
    let gaze: GazeController?
    let hands: HandPoseController?
    let face: FaceExpressionController?
    let consciousness: ConsciousnessCoordinator?
    let mujocoControl: MuJoCoControlClient?
}

// MARK: - SceneKit Render Loop

final class RenderLoopDelegate: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    let runtime: CharacterRuntime
    private var lastTime: TimeInterval?

    init(runtime: CharacterRuntime) {
        self.runtime = runtime
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt: Float
        if let prev = lastTime {
            dt = min(0.05, max(1.0 / 120.0, Float(time - prev)))
        } else {
            dt = 1.0 / 60.0
        }
        lastTime = time
        _ = runtime.update(deltaTime: dt)
    }
}

// MARK: - Floating Speech & Thought Bubble Panel

@MainActor
final class FloatingSpeechBubbleController {
    private let panel: NSPanel
    private let thoughtLabel: NSTextField
    private let speechLabel: NSTextField
    private var hideTask: Task<Void, Never>?

    init(screenFrame: NSRect) {
        let bubbleW: CGFloat = 460
        let bubbleH: CGFloat = 92
        let rect = NSRect(
            x: screenFrame.midX - bubbleW / 2,
            y: screenFrame.minY + 124,
            width: bubbleW,
            height: bubbleH
        )
        let p = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: bubbleW, height: bubbleH))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.borderWidth = 1.0
        bg.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        bg.layer?.masksToBounds = true

        let thought = NSTextField(wrappingLabelWithString: "")
        thought.frame = NSRect(x: 16, y: 54, width: bubbleW - 32, height: 28)
        thought.font = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 11), toHaveTrait: .italicFontMask)
        thought.textColor = NSColor.labelColor.withAlphaComponent(0.72)
        thought.maximumNumberOfLines = 2
        thought.lineBreakMode = .byTruncatingTail

        let speech = NSTextField(wrappingLabelWithString: "")
        speech.frame = NSRect(x: 16, y: 10, width: bubbleW - 32, height: 42)
        speech.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        speech.textColor = .labelColor
        speech.maximumNumberOfLines = 2
        speech.lineBreakMode = .byTruncatingTail

        bg.addSubview(thought)
        bg.addSubview(speech)
        p.contentView = bg
        p.alphaValue = 0

        self.panel = p
        self.thoughtLabel = thought
        self.speechLabel = speech
    }

    func show(_ directive: SpeechBubbleDirective) {
        hideTask?.cancel()
        guard !directive.isEmpty else {
            hideImmediately()
            return
        }

        let cleanThought = directive.thoughtText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSpeech = directive.speechText.trimmingCharacters(in: .whitespacesAndNewlines)
        let showThought = !cleanThought.isEmpty && cleanThought.caseInsensitiveCompare(cleanSpeech) != .orderedSame

        thoughtLabel.stringValue = showThought ? "💭 \(cleanThought)" : "[\(directive.emotion.rawValue)]"
        speechLabel.stringValue = cleanSpeech.isEmpty ? cleanThought : cleanSpeech

        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 1.0
        }

        let duration = directive.displayDurationSeconds
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    func fadeOut() {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.35
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                if self?.panel.alphaValue == 0 {
                    self?.panel.orderOut(nil)
                }
            }
        })
    }

    func hideImmediately() {
        hideTask?.cancel()
        panel.alphaValue = 0
        panel.orderOut(nil)
    }
}

// MARK: - AppKit Overlay Delegate

@MainActor
final class OverlayDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    let stack: EmbodiedStack
    let runtime: CharacterRuntime
    let renderDelegate: RenderLoopDelegate
    var overlayWindow: NSWindow?
    var commandWindow: NSPanel?
    var inputField: NSTextField?
    var statusLabel: NSTextField?
    var speechBubble: FloatingSpeechBubbleController?
    private var activeCommandTask: Task<Void, Never>?

    init(stack: EmbodiedStack) {
        self.stack = stack
        self.runtime = stack.runtime
        self.renderDelegate = RenderLoopDelegate(runtime: stack.runtime)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame

        // 1. Transparent click-through 3D desktop overlay window for Mushroom
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = .floating
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let scnView = SCNView(frame: NSRect(origin: .zero, size: frame.size))
        scnView.backgroundColor = .clear
        scnView.scene = runtime.scene
        scnView.pointOfView = runtime.scene.rootNode.childNode(withName: "MainCamera", recursively: true)
        scnView.isPlaying = true
        scnView.rendersContinuously = true
        scnView.preferredFramesPerSecond = 60
        scnView.antialiasingMode = .multisampling4X
        scnView.delegate = renderDelegate

        win.contentView = scnView
        win.orderFrontRegardless()
        self.overlayWindow = win

        // 2. Floating frosted-glass speech & thought bubble above Mushroom
        let bubbleCtrl = FloatingSpeechBubbleController(screenFrame: frame)
        self.speechBubble = bubbleCtrl
        stack.consciousness?.onSpeechBubble = { [weak bubbleCtrl] bubbleDirective in
            Task { @MainActor in
                bubbleCtrl?.show(bubbleDirective)
            }
        }

        // 3. Compact floating command bar at bottom-center so you can type ANY prompt live
        let barW: CGFloat = 620
        let barH: CGFloat = 78
        let barRect = NSRect(
            x: frame.midX - barW / 2,
            y: frame.minY + 28,
            width: barW,
            height: barH
        )
        let panel = NSPanel(
            contentRect: barRect,
            styleMask: [.titled, .closable, .hudWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = (stack.mujocoBackend != nil)
            ? "Embodied Mushroom (MuJoCo + Gaze + 40 Fingers + Face + Holo-3.1-4B)"
            : "Mushroom Kinematic Brain"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: barW, height: barH))
        let field = NSTextField(frame: NSRect(x: 12, y: 36, width: barW - 24, height: 28))
        field.placeholderString = (stack.mujocoBackend != nil)
            ? "Ask Mushroom anything (e.g. 'walk over to my browser, sit down, and tell me what I'm looking at', 'stand on one leg', 'what do you remember about me?')"
            : "Tell Mushroom anything (e.g. 'stand on one leg with hand on head', 'jump and swim')"
        field.delegate = self
        field.bezelStyle = .roundedBezel

        let modeDesc: String
        if let mj = stack.mujocoBackend {
            let ctrlPort = stack.mujocoControl?.port ?? 19871
            modeDesc = "MuJoCo UDP :\(mj.boundPort) (ctrl :\(ctrlPort)) | 60Hz Gaze | 40 Fingers | Face + Holo-3.1-4B Consciousness"
        } else if runtime.motor is MotionLLMBackend {
            modeDesc = "Neural Kinematic Motion-LLM + CoreML 5-Part RVQ-VAE active (localhost:8081)"
        } else {
            modeDesc = "Procedural SMPL-22 fallback (PartRVQDecoder.mlpackage not found)"
        }
        let status = NSTextField(labelWithString: modeDesc)
        status.frame = NSRect(x: 14, y: 10, width: barW - 28, height: 18)
        status.font = NSFont.systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        container.addSubview(field)
        container.addSubview(status)
        panel.contentView = container
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.commandWindow = panel
        self.inputField = field
        self.statusLabel = status

        if stack.mujocoBackend != nil {
            stack.face?.setEmotion(.happy, intensity: 0.75)
            stack.hands?.setPresets(left: .relaxed, right: .wave)
            bubbleCtrl.show(SpeechBubbleDirective(
                thoughtText: "Ready to explore the desktop!",
                speechText: "Hey! Ask me to walk over to a window, balance on one leg, or check what you're working on.",
                emotion: .happy,
                displayDurationSeconds: 6.0
            ))
            print("[MacCharacterApp] Embodied Mushroom live (22/22 body + \(stack.hands?.boundBoneCount ?? 0)/40 fingers + 60Hz gaze + face + consciousness).")
        } else {
            dispatchUserCommand("a person waves hello cheerfully with one hand")
            print("[MacCharacterApp] Live overlay running (22/22 SMPL→Mixamo joints bound, zero .dae clips).")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        activeCommandTask?.cancel()
        speechBubble?.hideImmediately()
        stack.mujocoBackend?.stop()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let text = inputField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return true }
            inputField?.stringValue = ""
            dispatchUserCommand(text)
            return true
        }
        return false
    }

    private func dispatchUserCommand(_ text: String) {
        if let consciousness = stack.consciousness {
            statusLabel?.stringValue = "Thinking: \(text)"
            speechBubble?.show(SpeechBubbleDirective(
                thoughtText: "Thinking about: \(text)",
                speechText: "Hmm, let me check...",
                emotion: .curious,
                displayDurationSeconds: 12.0
            ))
            activeCommandTask?.cancel()
            activeCommandTask = Task { [weak self] in
                do {
                    // ConsciousnessCoordinator runs memory recall + screen capture + Holo-3.1-4B (or smart offline NL planner),
                    // then bindActuators automatically dispatches MuJoCoControlClient (goto/face/skill/sequence),
                    // GazeController, HandPoseController, FaceExpressionController, VoiceBridge lip-sync, and SpeechBubble!
                    let directive = try await consciousness.process(userPrompt: text)
                    let brainTag = directive.usedVisionModel
                        ? "Holo-3.1-4B"
                        : (directive.usedOfflineFallback ? "Offline-NL" : "FastPath")
                    let mjSummary = directive.mujocoCommands.map { cmd -> String in
                        switch cmd {
                        case .goto(let x, let y, let spd, let arr, _):
                            return "goto(\(String(format: "%.1f,%.1f", x, y)),\(spd)\(arr.map { "->\($0)" } ?? ""))"
                        case .face: return "face"
                        case .skill(let name, _): return name
                        case .sequence(let s): return "seq(\(s.count))"
                        case .shove: return "shove"
                        case .getup: return "getup"
                        case .reset: return "reset"
                        }
                    }.joined(separator: "→")

                    await MainActor.run {
                        self?.statusLabel?.stringValue = "[\(brainTag)] \(mjSummary) | face=\(directive.face.emotion.rawValue) | hands=\(directive.hands.leftPreset.rawValue)/\(directive.hands.rightPreset.rawValue) | \(directive.speech.text)"
                    }
                } catch {
                    await MainActor.run {
                        self?.statusLabel?.stringValue = "Command error: \(error.localizedDescription)"
                    }
                }
            }
            return
        }

        statusLabel?.stringValue = "Streaming kinematics: \(text)"
        let plan = CharacterMotorPlan(
            thought: "Direct Kinematic Motion-LLM generation",
            beats: [
                MotorBeatPlan(
                    motion_prompt: text,
                    style: "neutral",
                    target_norm_xy: nil,
                    target_bbox_norm: nil,
                    surface_mode: .floor,
                    duration_sec: 12.0,
                    joint_constraints: nil
                )
            ]
        )
        runtime.enqueuePlan(plan)
    }
}

// MARK: - Helpers

func resolveRepoRoot() -> URL {
    let fm = FileManager.default
    var cur = URL(fileURLWithPath: fm.currentDirectoryPath)
    for _ in 0..<5 {
        let candidate = cur.appendingPathComponent("shared/skeleton_contract.json")
        if fm.fileExists(atPath: candidate.path) {
            return cur
        }
        cur.deleteLastPathComponent()
    }
    return URL(fileURLWithPath: fm.currentDirectoryPath)
}

func makePreferredMotorBackend(repoRoot: URL, pelvisHeight: Float) -> MotorBackend? {
    let modelsDir = repoRoot.appendingPathComponent("macos/Resources/Models")
    let mlPkgURL = modelsDir.appendingPathComponent("PartRVQDecoder.mlpackage")
    let mlCompiledURL = modelsDir.appendingPathComponent("PartRVQDecoder.mlmodelc")
    let metaURL = modelsDir.appendingPathComponent("part_vq_meta.json")
    let fm = FileManager.default

    if fm.fileExists(atPath: metaURL.path) {
        let candidateModelURL: URL?
        if fm.fileExists(atPath: mlCompiledURL.path) {
            candidateModelURL = mlCompiledURL
        } else if fm.fileExists(atPath: mlPkgURL.path) {
            candidateModelURL = try? MLModel.compileModel(at: mlPkgURL)
        } else {
            candidateModelURL = nil
        }

        if let modelURL = candidateModelURL,
           let decoder = try? PartRVQDecoderEngine(decoderModelURL: modelURL, metaURL: metaURL) {
            print("[MacCharacterApp] Loaded CoreML FP16 PartRVQDecoder + MotionLLMBackend (http://127.0.0.1:8081)")
            return MotionLLMBackend(decoder: decoder, pelvisHeight: pelvisHeight)
        }
    }
    return nil
}

func resolveAvatarAssets(repoRoot: URL, options: AppLaunchOptions) -> (choice: AvatarChoice, modelURL: URL, contractURL: URL) {
    let fm = FileManager.default
    let humanModel = repoRoot.appendingPathComponent("assets/avatars/human_v2/character.scn")
    let humanContract = repoRoot.appendingPathComponent("assets/avatars/human_v2/skeleton_contract.json")
    let mushroomModel = repoRoot.appendingPathComponent("assets/mushroom/character.dae")
    let mushroomContract = repoRoot.appendingPathComponent("shared/skeleton_contract.json")

    let hasHuman = fm.fileExists(atPath: humanModel.path) && fm.fileExists(atPath: humanContract.path)
    let requested: AvatarChoice = options.avatar ?? ((options.useMuJoCo && hasHuman) ? .human : .mushroom)

    if requested == .human, hasHuman {
        return (.human, humanModel, humanContract)
    }
    return (.mushroom, mushroomModel, mushroomContract)
}

func buildEmbodiedStack(repoRoot: URL, options: AppLaunchOptions) throws -> EmbodiedStack {
    let resolved = resolveAvatarAssets(repoRoot: repoRoot, options: options)
    let daeURL = resolved.modelURL
    let contractURL = resolved.contractURL
    let contract = try SkeletonContract.load(from: contractURL)

    if options.useMuJoCo {
        // In --verify mode, use an ephemeral port unless --mujoco-port was explicitly provided
        let bindPort: UInt16 = (options.verify && !options.mujocoPortExplicit) ? 0 : options.mujocoPort
        let mjConfig = MuJoCoStreamBackend.Config(
            host: "127.0.0.1",
            port: bindPort,
            defaultPelvisHeight: contract.standing_pelvis_height_m
        )
        let mjBackend = try MuJoCoStreamBackend(config: mjConfig, autoStart: true)
        let gaze = GazeController(initialTarget: .cursor)
        let hands = HandPoseController()

        let runtime = try CharacterRuntime(
            daeURL: daeURL,
            contractURL: contractURL,
            motor: mjBackend,
            gazeController: gaze,
            handPoseController: hands
        )

        let face = FaceExpressionController(
            characterRoot: runtime.characterRoot,
            headBoneName: runtime.headBoneName
        )
        runtime.postPoseUpdateHook = { dt, _ in
            let gState = gaze.currentState
            let gLim = gaze.limits
            let normX = gLim.maxYawRadians > 0 ? gState.totalYawRadians / gLim.maxYawRadians : 0
            let normY = gLim.maxPitchRadians > 0 ? gState.totalPitchRadians / gLim.maxPitchRadians : 0
            face.setEyeGazeOffset(SIMD2<Float>(normX, normY))
            _ = face.update(deltaTime: dt)
        }

        // Open ~/.macpet/mushroom_brain.sqlite read-only if present (never creates/mutates in --verify)
        var memory: MemoryBridge? = nil
        if !options.verify {
            let dbPath = MemoryBridge.defaultDatabasePath()
            if FileManager.default.fileExists(atPath: dbPath) {
                memory = MemoryBridge.makeDefault(readOnly: true)
            }
        }

        let voice: VoiceBridge? = options.verify ? nil : VoiceBridge()
        let holoBrain = HoloConsciousnessBrain(
            config: HoloConsciousnessBrain.Config(
                endpointURL: ConsciousnessCoordinator.defaultHoloEndpointURL(),
                modelName: "mlx-community/Holo-3.1-4B-4bit",
                timeoutSeconds: 20.0
            )
        )
        let mujocoControl = MuJoCoControlClient(host: "127.0.0.1", port: options.mujocoControlPort)

        let coordinator = ConsciousnessCoordinator(
            config: ConsciousnessCoordinator.Config(
                useFastPathForSimpleMotor: true,
                autoSpeakReplies: !options.verify,
                persistEpisodicJournal: false,
                refreshLiveWindows: !options.verify,
                enableOfflineIntentFallback: true
            ),
            memory: memory,
            brain: holoBrain,
            windowWorld: runtime.windowWorld,
            voice: voice
        )
        coordinator.bindActuators(
            runtime: runtime,
            gaze: gaze,
            hands: hands,
            face: face,
            mujocoControl: mujocoControl
        )

        return EmbodiedStack(
            runtime: runtime,
            mujocoBackend: mjBackend,
            gaze: gaze,
            hands: hands,
            face: face,
            consciousness: coordinator,
            mujocoControl: mujocoControl
        )
    }

    let preferredMotor = makePreferredMotorBackend(repoRoot: repoRoot, pelvisHeight: contract.standing_pelvis_height_m)
    let runtime = try CharacterRuntime(daeURL: daeURL, contractURL: contractURL, motor: preferredMotor)
    return EmbodiedStack(
        runtime: runtime,
        mujocoBackend: nil,
        gaze: nil,
        hands: nil,
        face: nil,
        consciousness: nil,
        mujocoControl: nil
    )
}

func sendLoopbackBinaryProbe(to port: UInt16, pelvisHeight: Float) -> Bool {
    var pose = PoseFrame.neutralTpose(pelvisHeight: pelvisHeight)
    pose.rootPositionMeters = SIMD3<Float>(0.12, pelvisHeight + 0.03, 0.05)
    pose.rootYawRadians = 0.2
    let packet = MuJoCoPosePacket(sequence: 1, timestampSeconds: 1.0 / 60.0, pose: pose)
    let payload = MuJoCoPacketCodec.encodeBinary(packet)

    let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }

    var dst = sockaddr_in()
    dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    dst.sin_family = sa_family_t(AF_INET)
    dst.sin_port = port.bigEndian
    _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &dst.sin_addr) }

    let sent = payload.withUnsafeBytes { raw in
        withUnsafePointer(to: &dst) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
    return sent == payload.count
}

// MARK: - Entry Point

let repoRoot = resolveRepoRoot()
let options = AppLaunchOptions.parse(CommandLine.arguments)

if options.verify {
    do {
        let stack = try buildEmbodiedStack(repoRoot: repoRoot, options: options)
        let runtime = stack.runtime
        defer { stack.mujocoBackend?.stop() }

        if let mj = stack.mujocoBackend,
           let gaze = stack.gaze,
           let hands = stack.hands,
           let face = stack.face,
           let consciousness = stack.consciousness {
            let probeSent = sendLoopbackBinaryProbe(
                to: mj.boundPort,
                pelvisHeight: runtime.retargeter.contract.standing_pelvis_height_m
            )
            let deadline = Date().addingTimeInterval(1.0)
            while mj.stats.packetsReceived == 0 && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
            guard probeSent, mj.stats.packetsReceived >= 1 else {
                fputs("[VERIFY FAILED] MuJoCoStreamBackend did not receive loopback 408B MCPF UDP packet on port \(mj.boundPort)\n", stderr)
                exit(1)
            }

            // Exercise ConsciousnessCoordinator -> bound actuators (runtime + gaze + 40 fingers + face + MuJoCo control)
            let directive = try await consciousness.process(userPrompt: "jump and wave", speakReply: false)
            gaze.setTarget(.normalizedScreenPoint(SIMD2<Float>(720, 320)))

            var lastPose = PoseFrame.neutralTpose()
            for _ in 0..<120 {
                lastPose = runtime.update(deltaTime: 1.0 / 60.0)
            }
            let faceSnap = face.update(deltaTime: 0)
            guard runtime.boundJointCount == 22, hands.boundBoneCount >= 30 else {
                fputs("[VERIFY FAILED] Expected 22 body joints & >=30 finger bones (got \(runtime.boundJointCount)/22, \(hands.boundBoneCount))\n", stderr)
                exit(1)
            }

            let avatarName = runtime.retargeter.contract.character
            let leftPreset = hands.currentPreset(for: .left).rawValue
            let rightPreset = hands.currentPreset(for: .right).rawValue
            let yawStr = String(format: "%.2f", gaze.currentState.totalYawRadians)
            let pitchStr = String(format: "%.2f", gaze.currentState.totalPitchRadians)
            let yStr = String(format: "%.3f", lastPose.rootPositionMeters.y)
            print(
                "[VERIFY OK] Mode=EmbodiedMuJoCo Avatar=\(avatarName) (UDP 127.0.0.1:\(mj.boundPort), pkts=\(mj.stats.packetsReceived)), " +
                "Body=\(runtime.boundJointCount)/22, Fingers=\(hands.boundBoneCount) (L=\(leftPreset)/R=\(rightPreset)), " +
                "Gaze=(yaw=\(yawStr)rad, pitch=\(pitchStr)rad), " +
                "Face=(emotion=\(directive.face.emotion.rawValue), morphs=\(faceSnap.boundMorphTargetCount), proceduralRig=\(faceSnap.usesProceduralFaceRig)), " +
                "MuJoCoCmds=\(directive.mujocoCommands.count), stepped 120 frames (y=\(yStr)m)."
            )
            exit(0)
        } else {
            if let plan = runtime.planner.tryFastDirectPlan(for: "jump and run") {
                runtime.enqueuePlan(plan)
            }
            var lastY: Float = 0
            for _ in 0..<120 {
                let pose = runtime.update(deltaTime: 1.0 / 60.0)
                lastY = pose.rootPositionMeters.y
            }
            let backendName = (runtime.motor is MotionLLMBackend) ? "MotionLLMBackend+CoreML" : "ProceduralSMPLBackend"
            print("[VERIFY OK] Backend=\(backendName), Bound \(runtime.boundJointCount)/22 Mixamo joints, stepped 120 frames (y=\(String(format: "%.3f", lastY))m), detected \(runtime.windowWorld.windows.count) desktop windows.")
            exit(0)
        }
    } catch {
        fputs("[VERIFY FAILED] \(error)\n", stderr)
        exit(1)
    }
}

await MainActor.run {
    do {
        let stack = try buildEmbodiedStack(repoRoot: repoRoot, options: options)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = OverlayDelegate(stack: stack)
        app.delegate = delegate
        app.run()
    } catch {
        fputs("[ERROR] Failed to launch MacCharacterApp: \(error)\n", stderr)
        exit(1)
    }
}
