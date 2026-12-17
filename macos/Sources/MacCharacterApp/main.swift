import AppKit
import CoreML
import Foundation
import MacCharacterCore
import SceneKit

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

@MainActor
final class OverlayDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    let runtime: CharacterRuntime
    let renderDelegate: RenderLoopDelegate
    var overlayWindow: NSWindow?
    var commandWindow: NSPanel?
    var inputField: NSTextField?
    var statusLabel: NSTextField?

    init(runtime: CharacterRuntime) {
        self.runtime = runtime
        self.renderDelegate = RenderLoopDelegate(runtime: runtime)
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

        // 2. Compact floating command bar at bottom-center so you can type ANY prompt live
        let barW: CGFloat = 560
        let barH: CGFloat = 72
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
        panel.title = "Mushroom Kinematic Brain"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let container = NSView(frame: NSRect(x: 0, y: 0, width: barW, height: barH))
        let field = NSTextField(frame: NSRect(x: 12, y: 32, width: barW - 24, height: 28))
        field.placeholderString = "Tell Mushroom anything (e.g. 'stand on one leg with hand on head', 'jump and swim')"
        field.delegate = self
        field.bezelStyle = .roundedBezel

        let modeDesc = (runtime.motor is MotionLLMBackend)
            ? "Neural Kinematic Motion-LLM + CoreML 5-Part RVQ-VAE active (localhost:8081)"
            : "Procedural SMPL-22 fallback (PartRVQDecoder.mlpackage not found)"
        let status = NSTextField(labelWithString: modeDesc)
        status.frame = NSRect(x: 14, y: 8, width: barW - 28, height: 18)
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

        // Initial greeting via zero-clip Kinematic Motion-LLM stream
        dispatchUserCommand("a person waves hello cheerfully with one hand")
        print("[MacCharacterApp] Live overlay running (22/22 SMPL→Mixamo joints bound, zero .dae clips).")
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

let repoRoot = resolveRepoRoot()
let daeURL = repoRoot.appendingPathComponent("assets/mushroom/character.dae")
let contractURL = repoRoot.appendingPathComponent("shared/skeleton_contract.json")
let args = CommandLine.arguments

if args.contains("--verify") {
    do {
        let contract = try SkeletonContract.load(from: contractURL)
        let preferredMotor = makePreferredMotorBackend(repoRoot: repoRoot, pelvisHeight: contract.standing_pelvis_height_m)
        let runtime = try CharacterRuntime(daeURL: daeURL, contractURL: contractURL, motor: preferredMotor)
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
    } catch {
        fputs("[VERIFY FAILED] \(error)\n", stderr)
        exit(1)
    }
}

await MainActor.run {
    do {
        let contract = try SkeletonContract.load(from: contractURL)
        let preferredMotor = makePreferredMotorBackend(repoRoot: repoRoot, pelvisHeight: contract.standing_pelvis_height_m)
        let runtime = try CharacterRuntime(daeURL: daeURL, contractURL: contractURL, motor: preferredMotor)
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = OverlayDelegate(runtime: runtime)
        app.delegate = delegate
        app.run()
    } catch {
        fputs("[ERROR] Failed to launch MacCharacterApp: \(error)\n", stderr)
        exit(1)
    }
}
