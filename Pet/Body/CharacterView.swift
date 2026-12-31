import SwiftUI
import SceneKit

struct CharacterView: NSViewRepresentable {
    let size: CGSize
    let desktopIndex: Int
    let isSpaceTraversalActive: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: CGRect(origin: .zero, size: size))
        view.backgroundColor = .clear

        let cameraNode = PetController.shared.makeCameraNode(for: desktopIndex, screenSize: size)

        PetController.shared.scene.isPaused = false
        view.scene = PetController.shared.scene
        view.pointOfView = cameraNode
        view.autoenablesDefaultLighting = false
        view.isPlaying = true
        view.loops = true
        view.rendersContinuously = true
        view.audioListener = nil
        let initialFPS = PetController.shared.preferredFramesPerSecond
        view.preferredFramesPerSecond = initialFPS
        context.coordinator.lastAppliedFPS = initialFPS
        view.delegate = context.coordinator

        return view
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    class Coordinator: NSObject, SCNSceneRendererDelegate {
        let parent: CharacterView
        var currentSize: CGSize?
        var lastValidSize: CGSize = CGSize(width: 1440, height: 900)
        var lastAppliedFPS: Int = 60

        init(parent: CharacterView) {
            self.parent = parent
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            if PetController.shared.scene.isPaused {
                PetController.shared.scene.isPaused = false
            }
            guard !PetController.shared.isSpaceTraversalSimulationActive else { return }
            let authoritativeFrameSize = PetController.shared.currentScreenFrame?.size ?? .zero
            let raw = (authoritativeFrameSize.width > 0 && authoritativeFrameSize.height > 0)
                ? authoritativeFrameSize
                : (currentSize ?? parent.size)
            let size = (raw.width > 0 && raw.height > 0) ? raw : lastValidSize
            if size.width > 0 && size.height > 0 { lastValidSize = size }
            #if DEBUG
            let began = CACurrentMediaTime()
            PetController.shared.update(atTime: time, screenSize: size)
            FrameLog.shared.add(at: began, work: CACurrentMediaTime() - began)
            #else
            PetController.shared.update(atTime: time, screenSize: size)
            #endif

            // Only reconfigure SCNView's display link on the main thread when the target FPS actually changes,
            // preventing per-frame main/render-thread contention and frame-pacing stutter.
            let desiredFPS = PetController.shared.preferredFramesPerSecond
            if desiredFPS != lastAppliedFPS, let scnView = renderer as? SCNView {
                lastAppliedFPS = desiredFPS
                DispatchQueue.main.async { [weak scnView] in
                    guard let scnView, scnView.preferredFramesPerSecond != desiredFPS else { return }
                    scnView.preferredFramesPerSecond = desiredFPS
                }
            }
        }

        func renderer(_ renderer: SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
            PetController.shared.applySurfaceContactAndRootStabilization()
        }
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        context.coordinator.currentSize = size
        if size.width > 0 && size.height > 0 {
            context.coordinator.lastValidSize = size
        }
        let safeSize = (size.width > 0 && size.height > 0) ? size : context.coordinator.lastValidSize
        guard safeSize.width > 0, safeSize.height > 0 else { return }
        let cameraNode = PetController.shared.makeCameraNode(for: desktopIndex, screenSize: safeSize)
        nsView.pointOfView = cameraNode
        if PetController.shared.scene.isPaused {
            PetController.shared.scene.isPaused = false
        }
        if !nsView.isPlaying {
            nsView.isPlaying = true
        }
        if !nsView.rendersContinuously {
            nsView.rendersContinuously = true
        }
        let desiredFPS = PetController.shared.preferredFramesPerSecond
        if nsView.preferredFramesPerSecond != desiredFPS {
            nsView.preferredFramesPerSecond = desiredFPS
            context.coordinator.lastAppliedFPS = desiredFPS
        }
    }
}

/// Secondary `SCNView` used by the destination display/Space portal window during seam crossings.
/// Views `PetController.shared.scene` through `portalCameraNode` and NEVER sets `isPlaying = false`
/// so the shared scene is never paused when the portal activates or deactivates.
struct PortalCharacterView: NSViewRepresentable {
    let size: CGSize
    let cameraCenter: CGPoint
    let isActive: Bool

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView(frame: CGRect(origin: .zero, size: size))
        view.backgroundColor = .clear
        view.scene = PetController.shared.scene
        view.pointOfView = PetController.shared.getOrUpdatePortalCamera(
            centerX: cameraCenter.x,
            centerY: cameraCenter.y,
            screenSize: size
        )
        view.autoenablesDefaultLighting = false
        view.audioListener = nil
        view.loops = true
        view.isPlaying = true
        view.rendersContinuously = isActive
        view.preferredFramesPerSecond = isActive ? 120 : 1
        return view
    }

    func updateNSView(_ nsView: SCNView, context: Context) {
        let safeSize = (size.width > 0 && size.height > 0) ? size : CGSize(width: 1440, height: 900)
        nsView.pointOfView = PetController.shared.getOrUpdatePortalCamera(
            centerX: cameraCenter.x,
            centerY: cameraCenter.y,
            screenSize: safeSize
        )
        if !nsView.isPlaying {
            nsView.isPlaying = true
        }
        if nsView.rendersContinuously != isActive {
            nsView.rendersContinuously = isActive
        }
        let desiredFPS = isActive ? 120 : 1
        if nsView.preferredFramesPerSecond != desiredFPS {
            nsView.preferredFramesPerSecond = desiredFPS
        }
    }
}
