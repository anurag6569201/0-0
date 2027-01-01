import AppKit

/// Each physical display has its own horizontal strip of Mission Control Spaces.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let overlays = WorldOverlays()
    private var world = PetWorldTopology(displays: [])
    private var current: WorldDisplaySlice?
    private var destination: WorldDisplaySlice?
    private var mouseMonitor: Any?
    private var topologyTimer: Timer?
    private var spaceRefresh: Task<Void, Never>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        #if DEBUG
        if CommandLine.arguments.contains("--check-world") {
            Task { await WorldPlayback.run() }
            return
        }
        if FilmStudio.runIfRequested() { return }
        #endif
        world = currentWorld()
        guard let display = world.display(containingPoint: NSEvent.mouseLocation) else { return }
        let pet = PetController.shared
        current = display
        pet.configure(with: display.worldSize)
        pet.currentScreenFrame = display.frame
        pet.activeDesktopIndex = display.visibleSpaceIndex
        pet.characterNode.position.x = display.worldX(
            forLocalX: max(display.screenWidth - 200, display.screenWidth / 2), inSpace: display.visibleSpaceIndex
        )
        pet.onCrossDisplayDepartureCompleted = { [weak self] geometry in self?.completeHandoff(from: geometry) }
        pet.onMouseDetectedOnDifferentScreen = { [weak self] in self?.routeMouse() }
        overlays.show(display)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown]
        ) { [weak self] event in
            let location = NSEvent.mouseLocation
            pet.updateCachedMouseLocation(location)
            if event.type == .leftMouseDown {
                pet.handleGlobalMouseClick(at: location, time: ProcessInfo.processInfo.systemUptime)
            }
            self?.routeMouse()
        }
        // Adding/reordering an inactive Desktop need not change the active Space.
        topologyTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshWorld() }
        #if DEBUG
        DebugSnapshot.runIfRequested(window: overlays.activeWindow)
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        spaceRefresh?.cancel()
        topologyTimer?.invalidate()
        overlays.close()
        PetController.shared.returnKickedWindow()
    }

    private func currentWorld() -> PetWorldTopology {
        let snapshot = MacPetEnvironment.shared.getSpaceTopologySnapshot()
        if let visible = snapshot?.visibleSpacesByDisplay { PetController.shared.visibleSpacesByDisplay = visible }
        var number = 1
        let displays = NSScreen.screens.enumerated().map { index, screen -> WorldDisplaySlice in
            let hardware = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                ?? UInt32(index + 1)
            // Match by hardware ID even if AppKit and CoreGraphics enumerate external screens differently.
            let id = (snapshot?.hardwareIDs.firstIndex(of: hardware) ?? index) + 1
            let previous = world.display(forHardwareID: hardware)
            let spaces = snapshot?.spaceIDsByDisplay[id].flatMap { $0.isEmpty ? nil : $0 }
                ?? previous?.spaceIDs ?? [-id]
            let visible = snapshot?.visibleSpacesByDisplay[id] ?? previous?.visibleSpaceIndex ?? 0
            defer { number += spaces.count }
            return WorldDisplaySlice(
                displayID: id, hardwareDisplayID: hardware, frame: screen.frame,
                spaceIDs: spaces, visibleSpaceIndex: min(max(visible, 0), spaces.count - 1),
                globalDesktopNumbers: Array(number..<(number + spaces.count))
            )
        }
        return PetWorldTopology(displays: displays, displaysHaveSeparateSpaces: NSScreen.screensHaveSeparateSpaces)
    }

    private func routeMouse() {
        guard let source = current, let target = world.display(containingPoint: NSEvent.mouseLocation) else { return }
        let pet = PetController.shared
        if destination != nil && pet.crossDisplayDepartureGeometry == nil {
            // Hiding the pet from the menu can interrupt a transfer.
            destination = nil
            overlays.hidePortal()
        }
        guard pet.isVisible, !pet.isKicking, !pet.isPetDropInProgress,
              pet.activeDesktopIndex == source.visibleSpaceIndex else { return }
        let hop = world.nextHopDisplay(from: source, toward: target)
        if let destination {
            // After crossing the edge, finish the transfer before turning around.
            if destination.hardwareDisplayID == hop.hardwareDisplayID || pet.hasLeftDisplayFloor { return }
            cancelHandoff()
        }
        guard source.hardwareDisplayID != target.hardwareDisplayID, pet.canDepart(from: source) else { return }
        let geometry = DisplayTraversalGeometry(
            source: source.frame, destination: hop.frame,
            sourceSpace: source.visibleSpaceIndex, destinationSpace: hop.visibleSpaceIndex,
            scale: PetConfig.characterScale.x, preferredGlobalPoint: NSEvent.mouseLocation
        )
        overlays.showPortal(on: hop, geometry: geometry)
        destination = hop
        overlays.driver.changeWorld { pet.beginCrossDisplayDeparture(geometry: geometry) }
    }

    private func cancelHandoff() {
        destination = nil
        overlays.driver.changeWorld { PetController.shared.cancelCrossDisplayDeparture() }
        overlays.hidePortal()
    }

    private func completeHandoff(from geometry: DisplayTraversalGeometry) {
        let pet = PetController.shared
        guard let destination, pet.crossDisplayDepartureGeometry == geometry else { return }
        let fresh = currentWorld()
        guard let target = fresh.display(forHardwareID: destination.hardwareDisplayID),
              target.frame == geometry.destination else {
            cancelHandoff()
            refreshWorld()
            return
        }
        // Only the target Desktop can change during this hop. The crossing point
        // was fixed when the pet set off, even if the pointer has moved since.
        let seamX = geometry.departureX - CGFloat(geometry.sourceSpace) * geometry.source.width
        let entry = DisplayTraversalGeometry(
            source: geometry.source, destination: target.frame,
            sourceSpace: geometry.sourceSpace, destinationSpace: target.visibleSpaceIndex,
            scale: geometry.scale, preferredGlobalPoint: CGPoint(x: geometry.source.minX + seamX, y: 0)
        )
        self.destination = nil
        world = fresh
        current = target
        overlays.driver.changeWorld {
            pet.completeCrossDisplayEntry(geometry: entry, destinationWorldSize: target.worldSize)
        }
        overlays.show(target, arriving: true)
        pet.refreshVisibleWindows()
        routeMouse()
    }

    private func refreshWorld() {
        let fresh = currentWorld()
        guard !fresh.isEmpty, let previous = current else { return }
        world = fresh
        let pet = PetController.shared
        let source = fresh.display(forHardwareID: previous.hardwareDisplayID)
        let layoutChanged = source?.frame != previous.frame || source?.spaceIDs != previous.spaceIDs
        if let destination {
            let hop = fresh.display(forHardwareID: destination.hardwareDisplayID)
            if layoutChanged || hop?.frame != destination.frame || pet.crossDisplayDepartureGeometry == nil {
                cancelHandoff()
            } else if let hop, let geometry = pet.crossDisplayDepartureGeometry {
                if hop.spaceID(atLocalIndex: hop.visibleSpaceIndex) != destination.spaceID(atLocalIndex: destination.visibleSpaceIndex) {
                    overlays.showPortal(on: hop, geometry: geometry)
                    self.destination = hop
                }
                if source?.visibleSpaceIndex == previous.visibleSpaceIndex {
                    routeMouse()
                    return
                }
                if pet.hasLeftDisplayFloor {
                    // The old Space can go offscreen during the last few frames.
                    overlays.finishOnPortal()
                    return
                }
                cancelHandoff()
            }
        }
        guard let display = source ?? fresh.display(containingPoint: NSEvent.mouseLocation) else { return }
        if layoutChanged {
            overlays.driver.changeWorld {
                pet.cancelCrossDisplayDeparture()
                // Remap the Space under the feet, which can differ from the selected
                // Desktop during a long run. Only layout edits may move the origin.
                let occupied = previous.spaceIndex(containingWorldX: pet.characterNode.position.x)
                if let update = fresh.reconcile(
                    previousDisplayID: previous.displayID, previousHardwareDisplayID: previous.hardwareDisplayID,
                    previousScreenFrame: previous.frame, previousSpaceIndex: occupied,
                    previousSpaceID: previous.spaceID(atLocalIndex: occupied),
                    characterWorldX: pet.characterNode.position.x, characterY: pet.characterNode.position.y,
                    characterScale: PetConfig.characterScale.x, preferredFallbackPoint: NSEvent.mouseLocation
                ) {
                    pet.applyWorldReconciliation(update)
                }
            }
        }
        current = display
        if pet.activeDesktopIndex != display.visibleSpaceIndex && !pet.isKicking && !pet.isPetDropInProgress {
            overlays.driver.changeWorld {
                pet.beginSameDisplaySpaceEntry(
                    from: pet.activeDesktopIndex, to: display.visibleSpaceIndex, screenSize: display.frame.size
                )
            }
            pet.refreshVisibleWindows()
        } else if layoutChanged {
            pet.refreshVisibleWindows()
        }
        if previous != display { overlays.show(display) }
        routeMouse()
    }

    @objc private func screenParametersChanged() {
        PetController.shared.refreshScreenCache()
        spaceChanged()
    }

    @objc private func spaceChanged() {
        spaceRefresh?.cancel()
        refreshWorld()
        // The notification can precede the final native order, particularly during fullscreen zoom.
        spaceRefresh = Task { @MainActor [weak self] in
            for delay in [40, 120, 300, 650] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                self?.refreshWorld()
            }
        }
    }
}
