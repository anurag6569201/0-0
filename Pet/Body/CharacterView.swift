import AppKit
import SceneKit

/// All the cameras see one skeleton. Only the active view advances it, even during
/// a half swipe. A visible neighbor can take over if macOS suspends that view.
final class WorldSceneDriver: NSObject, SCNSceneRendererDelegate {
    private let lock = NSLock()
    private var primary: ObjectIdentifier?
    private var lastTick: TimeInterval = 0
    private var pendingPose: ObjectIdentifier?
    private var lastActivity: Activity?
    var activityChanged: ((Activity) -> Void)?

    struct Activity: Equatable {
        let fps: Int
        let first: Int
        let last: Int

        init(pet: PetController, width: CGFloat) {
            let radius = 180 * max(pet.characterNode.scale.x, 0.05)
            let x = pet.characterNode.position.x
            first = Int(floor((x - radius) / width))
            last = Int(floor((x + radius) / width))
            fps = pet.preferredFramesPerSecond
        }
    }

    /// Keep a handoff between simulation steps. The render callbacks never wait
    /// on the main thread while SceneKit is evaluating the scene.
    func changeWorld(_ change: () -> Void) {
        lock.withLock {
            pendingPose = nil
            change()
        }
    }

    func select(_ view: SCNSceneRenderer) {
        lock.withLock {
            primary = ObjectIdentifier(view)
            lastActivity = nil
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        let id = ObjectIdentifier(renderer)
        guard time - lastTick >= 0.002, id == primary || time - lastTick > 0.05 else { return }
        let pet = PetController.shared
        guard let size = pet.currentScreenFrame?.size, size.width > 0, size.height > 0 else { return }
        lastTick = time
        pendingPose = id
        #if DEBUG
        let began = CACurrentMediaTime()
        #endif
        pet.update(atTime: time, screenSize: size)
        #if DEBUG
        FrameLog.shared.add(at: began, work: CACurrentMediaTime() - began)
        #endif
        let activity = Activity(pet: pet, width: size.width)
        if activity != lastActivity {
            lastActivity = activity
            DispatchQueue.main.async { [weak self] in self?.activityChanged?(activity) }
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
        guard lock.try() else { return }
        defer { lock.unlock() }
        guard pendingPose == ObjectIdentifier(renderer), time == lastTick else { return }
        pendingPose = nil
        PetController.shared.applySurfaceContactAndRootStabilization()
    }
}

/// One stationary, click-through view for a single Mission Control Space.
private final class CharacterView {
    let window: NSWindow
    let view: SCNView
    private(set) var pinned = false

    init(frame: CGRect) {
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isMovable = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        view = SCNView(frame: CGRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        view.backgroundColor = .clear
        view.autoenablesDefaultLighting = false
        view.audioListener = nil
        view.loops = true
        window.contentView = view
        window.setFrame(frame, display: false)
    }

    func place(on display: WorldDisplaySlice, index: Int, camera: SCNNode) {
        let id = display.spaceIDs[index]
        let resized = window.frame != display.frame
        if resized { window.setFrame(display.frame, display: false) }
        if !pinned || resized {
            // Order the window before pinning so it has a WindowServer ID. A failed
            // inactive pin must never show a second character on the active Space.
            window.title = "Pet Overlay \(id)"
            if id < 0 { window.collectionBehavior.insert(.canJoinAllSpaces) }
            window.orderFrontRegardless()
            pinned = id < 0 || NativeSpacesController.shared.pinOverlay(window.windowNumber, to: id)
            if !pinned {
                window.orderOut(nil)
                guard index == display.visibleSpaceIndex else { return }
                window.collectionBehavior.insert(.moveToActiveSpace)
                window.orderFrontRegardless()
                window.collectionBehavior.remove(.moveToActiveSpace)
            }
        }
        if view.scene == nil {
            view.scene = PetController.shared.scene
            view.isPlaying = true
        }
        view.pointOfView = camera
    }

    func render(at fps: Int, live: Bool) {
        if view.rendersContinuously != live { view.rendersContinuously = live }
        let rate = live ? fps : 1
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
    }

    func close() {
        view.delegate = nil
        view.rendersContinuously = false
        window.orderOut(nil)
        window.close()
    }
}

/// Each display owns a strip of Desktops. Keep the strip for the current display
/// and one extra camera across a physical seam while the pet is crossing it.
final class WorldOverlays {
    let driver = WorldSceneDriver()
    private var views: [Int: CharacterView] = [:]
    private var display: WorldDisplaySlice?
    private var portal: CharacterView?
    private var portalSpaceID: Int?

    var activeWindow: NSWindow? {
        guard let display else { return nil }
        return views[display.spaceIDs[display.visibleSpaceIndex]]?.window
    }

    init() {
        driver.activityChanged = { [weak self] activity in self?.updateRendering(activity) }
    }

    func show(_ next: WorldDisplaySlice, arriving: Bool = false) {
        let pet = PetController.shared
        let changingDisplay = display?.hardwareDisplayID != next.hardwareDisplayID
        let old = display
        display = next
        for id in Array(views.keys) where changingDisplay || !next.spaceIDs.contains(id) {
            views.removeValue(forKey: id)?.close()
            pet.removeSpaceCamera(spaceID: id)
        }

        // Reuse the destination drawable for the new primary camera. Its first
        // frame is already visible, so there is no timed portal teardown.
        let active = next.visibleSpaceIndex
        if arriving, let portal, portalSpaceID == next.spaceIDs[active] {
            views[next.spaceIDs[active]] = portal
            self.portal = nil
            portalSpaceID = nil
        }
        hidePortal()
        pet.scene.isPaused = false
        for index in [active] + next.spaceIDs.indices.filter({ $0 != active }) {
            let id = next.spaceIDs[index]
            let slot = views[id] ?? CharacterView(frame: next.frame)
            views[id] = slot
            if !slot.pinned || old?.frame != next.frame || old?.spaceID(atLocalIndex: index) != id || arriving {
                let camera = pet.getOrUpdateSpaceCamera(spaceID: id, desktopIndex: index, screenSize: next.frame.size)
                slot.place(on: next, index: index, camera: camera)
            }
            if index == active { driver.select(slot.view) }
            slot.view.delegate = driver
        }
        updateRendering(.init(pet: pet, width: next.screenWidth))
    }

    private func updateRendering(_ activity: WorldSceneDriver.Activity) {
        guard let display else { return }
        let active = display.visibleSpaceIndex
        let live = min(active - 1, activity.first)...max(active + 1, activity.last)
        for (index, id) in display.spaceIDs.enumerated() {
            views[id]?.render(at: activity.fps, live: live.contains(index))
        }
        portal?.render(at: activity.fps, live: true)
    }

    func showPortal(on target: WorldDisplaySlice, geometry: DisplayTraversalGeometry) {
        hidePortal()
        let center = geometry.portalCameraCenterInSourceScene
        let pet = PetController.shared
        let camera = pet.getOrUpdatePortalCamera(centerX: center.x, centerY: center.y, screenSize: target.frame.size)
        let slot = CharacterView(frame: target.frame)
        slot.place(on: target, index: target.visibleSpaceIndex, camera: camera)
        slot.view.delegate = driver
        slot.render(at: pet.preferredFramesPerSecond, live: true)
        portal = slot
        portalSpaceID = target.spaceIDs[target.visibleSpaceIndex]
    }

    func finishOnPortal() {
        guard let portal else { return }
        driver.select(portal.view)
    }

    func hidePortal() {
        portal?.close()
        portal = nil
        portalSpaceID = nil
    }

    func close() {
        hidePortal()
        for slot in views.values { slot.close() }
        views.removeAll()
        PetController.shared.removeAllSpaceCameras()
    }
}
