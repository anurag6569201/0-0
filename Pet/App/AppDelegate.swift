import AppKit
import SwiftUI

/// Hosts the pet in one transparent, click-through window covering the display it lives on.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var overlayWindow: NSWindow?
    private var mouseMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        #if DEBUG
        if FilmStudio.runIfRequested() { return }
        #endif

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let pet = PetController.shared
        pet.configure(with: screen.frame.size)
        pet.currentScreenFrame = screen.frame
        pet.activeDesktopIndex = 0
        showOverlay(on: screen)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown]
        ) { event in
            let location = NSEvent.mouseLocation
            pet.updateCachedMouseLocation(location)
            if event.type == .leftMouseDown {
                pet.handleGlobalMouseClick(at: location, time: ProcessInfo.processInfo.systemUptime)
            }
        }

        #if DEBUG
        DebugSnapshot.runIfRequested(window: overlayWindow)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        PetController.shared.returnKickedWindow()
    }

    private func showOverlay(on screen: NSScreen) {
        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.title = "Pet Overlay"
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.isMovable = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: overlayContent(size: screen.frame.size))
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        overlayWindow = window
    }

    private func overlayContent(size: CGSize) -> some View {
        CharacterView(size: size, desktopIndex: 0, isSpaceTraversalActive: false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
    }

    @objc private func screenParametersChanged() {
        guard let window = overlayWindow,
              let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let pet = PetController.shared
        pet.refreshScreenCache()
        pet.currentScreenFrame = screen.frame
        pet.updateWorldSize(screen.frame.size)
        window.setFrame(screen.frame, display: true)
        window.contentView = NSHostingView(rootView: overlayContent(size: screen.frame.size))
    }
}
