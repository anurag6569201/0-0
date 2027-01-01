import AppKit
import SceneKit
import SwiftUI

/// A window that can take the keys although it has no title bar.
final class FightWindow: NSWindow {
    #if DEBUG
    /// For a test that must not take the keys away from anybody: everything in here behaves as if it had them.
    static var seemsKey = false
    override var isKeyWindow: Bool { Self.seemsKey || super.isKeyWindow }
    #endif
    override var canBecomeKey: Bool {
        #if DEBUG
        if Self.seemsKey { return false }
        #endif
        return true
    }
    override var canBecomeMain: Bool { true }

    /// Covers the whole screen, the Dock and the menu bar included. `above` counts from the Dock.
    init(covering screen: NSScreen, above: Int) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + above)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        title = "Dock Fight"
        setFrame(screen.frame, display: false)
    }
}

/// The see-through window the fight happens in. It lies over the whole screen, the Dock included, and lets every click through
/// to what is below.
final class FightOverlay {
    let window: FightWindow
    private let view: SCNView
    private let dim = NSView()
    private let hud = NSHostingView(rootView: FightHUD(display: FightDisplay(), top: 0))
    private let top: CGFloat
    private var dimming = 0.0
    private var night = 0.0
    private var focus = 0.0

    init(on screen: NSScreen) {
        window = FightWindow(covering: screen, above: 1)
        window.ignoresMouseEvents = true
        top = screen.frame.maxY - screen.visibleFrame.maxY
        let content = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        content.wantsLayer = true
        dim.frame = content.bounds
        dim.wantsLayer = true
        content.addSubview(dim)

        view = SCNView(frame: content.bounds)
        view.backgroundColor = .clear
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling4X
        view.loops = true
        view.preferredFramesPerSecond = screen.maximumFramesPerSecond
        content.addSubview(view)
        hud.frame = content.bounds
        hud.isHidden = true
        content.addSubview(hud)
        window.contentView = content
    }

    /// Gets a stage ready without showing it yet, so that changing to it takes no time.
    func prepare(_ session: FightSession) async { _ = await view.prepare([session.stage.scene] + session.stage.arena.supplies) }

    /// Shows another fight from now on.
    func show(_ session: FightSession) {
        if view.scene == nil {
            // The first two come in softly, once the graphics card has everything.
            view.alphaValue = 0
            Task {
                try? await Task.sleep(for: .seconds(0.45))
                await NSAnimationContext.runAnimationGroup { $0.duration = 0.35; view.animator().alphaValue = 1 }
            }
        }
        view.delegate = nil
        session.enter()
        session.onNight = { [weak self] dark in self?.night = dark; self?.shade() }
        session.onFocus = { [weak self] much in self?.focus = much; self?.shade() }
        view.scene = session.stage.scene
        view.pointOfView = session.stage.camera
        view.delegate = session
        view.isPlaying = true
        view.rendersContinuously = true
        hud.rootView = FightHUD(display: session.display, top: top)
    }

    func showDisplay(_ isShown: Bool) { hud.isHidden = !isShown }

    func appear() {
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.35; window.animator().alphaValue = 1 }
    }

    /// Takes the light off the desktop behind the fight.
    func dim(to amount: Double) {
        dimming = amount
        shade()
    }

    private func shade() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(max(dimming + (0.86 - dimming) * night, dimming + (0.56 - dimming) * focus)).cgColor
        CATransaction.commit()
    }

    #if DEBUG
    /// What it shows right now, without the desktop behind it.
    func picture() -> NSImage? {
        guard let content = window.contentView, let over = hud.isHidden ? nil : Optional(hud.bitmapImageRepForCachingDisplay(in: hud.bounds)) ?? nil else { return view.snapshot() }
        hud.cacheDisplay(in: hud.bounds, to: over)
        let scene = view.snapshot()
        return NSImage(size: content.bounds.size, flipped: false) { rect in
            scene.draw(in: rect)
            over.draw(in: rect)
            return true
        }
    }
    #endif

    func close() {
        view.delegate = nil
        view.rendersContinuously = false
        view.isPlaying = false
        let window = window
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; window.animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                window.close()
            }
        })
    }
}
