import AppKit
import ScreenCaptureKit

/// Another app's window that the pet can kick, with a picture of it. Without Screen Recording that is only a
/// plain drawing with the app's icon.
final class KickableWindow {
    let id: Int
    let appName: String
    /// Position on screen with the origin at the top left of the main display.
    let frame: CGRect
    let picture: CGImage
    /// Every normal window on screen, front to back, at the time of the kick.
    let windowsFrontToBack: [(id: Int, frame: CGRect)]
    private let mover: WindowMoving
    /// A corner where the window is out of sight. macOS always keeps a sliver of it on screen.
    private let hidingPlace: CGPoint
    /// Where minimized windows go, with the origin at the top left of the main display.
    let dockSpot: CGPoint
    /// Window moves can be slow in some apps, so they never run on the render loop.
    private let queue = DispatchQueue(label: "pet.window-moves", qos: .userInteractive)
    private let lock = NSLock()
    private var pendingMove: CGPoint?

    private init(id: Int, appName: String, frame: CGRect, picture: CGImage, order: [(id: Int, frame: CGRect)], hidingPlace: CGPoint, dockSpot: CGPoint, mover: WindowMoving) {
        self.id = id
        self.appName = appName
        self.frame = frame
        self.picture = picture
        windowsFrontToBack = order
        self.hidingPlace = hidingPlace
        self.dockSpot = dockSpot
        self.mover = mover
    }

    enum Failure: Error { case noWindow, cannotMove }

    private nonisolated struct Still: WindowMoving {
        var onMove: @Sendable () -> Void = {}
        func move(to position: CGPoint) { onMove() }
        func minimize() -> Bool { true }
    }

    /// Only the picture of a window. Whatever happens to it, no window of any app is touched.
    static func likeness(id: Int, frame: CGRect, picture: CGImage, screen: CGSize) -> KickableWindow {
        KickableWindow(
            id: id, appName: "", frame: frame, picture: picture, order: [], hidingPlace: .zero, dockSpot: CGPoint(x: screen.width * 0.7, y: screen.height + 20), mover: Still()
        )
    }

    #if DEBUG
    /// A window that exists only on film.
    static func prop(id: Int, frame: CGRect, picture: CGImage, screen: CGSize, onMove: @escaping @Sendable () -> Void) -> KickableWindow {
        return KickableWindow(
            id: id, appName: "prop", frame: frame, picture: picture, order: [(id, frame)], hidingPlace: .zero,
            dockSpot: CGPoint(x: screen.width * 0.7, y: screen.height + 20), mover: Still(onMove: onMove)
        )
    }
    #endif

    /// Finds the frontmost window of another app on `screen` and takes its picture.
    static func frontmost(on screen: NSScreen) async throws -> KickableWindow {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let screenFrame = CGRect(
            x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width, height: screen.frame.height
        )
        let myPID = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = list.compactMap { info -> (id: Int, pid: pid_t, app: String, frame: CGRect)? in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != myPID,
                  let id = info[kCGWindowNumber as String] as? Int,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (id, pid, info[kCGWindowOwnerName as String] as? String ?? "", frame)
        }
        guard let target = windows.first(where: { window in
            window.frame.width >= 200 && window.frame.height >= 150
                && window.frame != screenFrame
                && screenFrame.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
        }) else { throw Failure.noWindow }

        var mover: WindowMoving? = AccessibilityWindowMover(pid: target.pid, frame: target.frame)
        #if DEBUG
        if CommandLine.arguments.contains("--fake-moves") { mover = NotificationWindowMover(id: target.id) }
        #endif
        guard let mover else { throw Failure.cannotMove }

        let displays = NSScreen.screens.map(\.frame)
        let corner = CGPoint(
            x: (displays.map(\.maxX).max() ?? screen.frame.maxX) - 1,
            y: primaryHeight - (displays.map(\.minY).min() ?? 0) - 1
        )
        return KickableWindow(
            id: target.id, appName: target.app, frame: target.frame,
            picture: await picture(ofWindow: target.id, size: target.frame.size, scale: screen.backingScaleFactor)
                ?? standIn(for: target.pid, size: target.frame.size, scale: screen.backingScaleFactor),
            order: windows.map { ($0.id, $0.frame) }, hidingPlace: corner,
            dockSpot: Dock.minimizedWindowSpot() ?? CGPoint(x: screenFrame.minX + screenFrame.width * 0.7, y: screenFrame.maxY + 20),
            mover: mover
        )
    }

    private static func picture(ofWindow id: Int, size: CGSize, scale: CGFloat) async -> CGImage? {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { Int($0.windowID) == id }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width * scale)
        configuration.height = Int(size.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.backgroundColor = .clear
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
        )
    }

    private static func standIn(for pid: pid_t, size: CGSize, scale: CGFloat) -> CGImage {
        let icon = NSRunningApplication(processIdentifier: pid)?.icon
        var box = CGRect(x: 0, y: 0, width: 256, height: 256)
        return KickArtwork.standIn(
            size: size, icon: icon?.cgImage(forProposedRect: &box, context: nil, hints: nil),
            isDark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, scale: scale
        )
    }

    // MARK: - Moving

    func hide() {
        send(hidingPlace)
    }

    /// Minimizes the window, then puts it back in its old place while it is out of sight. Clicking it
    /// in the Dock brings it back exactly as it was. A window that cannot be minimized just goes back.
    func sendToDock() {
        lock.withLock { pendingMove = nil }
        queue.async { [mover, frame] in
            if mover.minimize() { Thread.sleep(forTimeInterval: 0.7) }
            mover.move(to: frame.origin)
        }
    }

    /// Returns only once the window has been told to go back, so quitting never loses a window.
    func restore() {
        lock.withLock { pendingMove = nil }
        queue.sync { mover.move(to: frame.origin) }
    }

    /// Keeps only the newest position when an app cannot keep up.
    private func send(_ position: CGPoint) {
        let isIdle = lock.withLock { let isIdle = pendingMove == nil; pendingMove = position; return isIdle }
        guard isIdle else { return }
        queue.async { [weak self] in
            guard let self, let next = self.lock.withLock({ let next = self.pendingMove; self.pendingMove = nil; return next }) else { return }
            self.mover.move(to: next)
        }
    }
}

nonisolated protocol WindowMoving: Sendable {
    func move(to position: CGPoint)
    /// Returns false when the window has no minimize button.
    func minimize() -> Bool
}

/// Reads where the Dock keeps minimized windows, which is next to the Trash.
private enum Dock {
    static func minimizedWindowSpot() -> CGPoint? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let list = children(of: app).first, let trash = children(of: list).last,
              let frame = AccessibilityWindowMover.frame(of: trash) else { return nil }
        return CGPoint(x: frame.minX - frame.width / 2, y: frame.midY)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
}

/// Moves a window through the Accessibility permission.
nonisolated struct AccessibilityWindowMover: WindowMoving, @unchecked Sendable {
    private let element: AXUIElement

    /// Nil when Accessibility is not allowed or the app does not let its window be moved.
    init?(pid: pid_t, frame: CGRect) {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement],
              let match = windows.first(where: { window in
                  guard let found = Self.frame(of: window) else { return false }
                  return abs(found.minX - frame.minX) < 2 && abs(found.minY - frame.minY) < 2
                      && abs(found.width - frame.width) < 2 && abs(found.height - frame.height) < 2
              }) else { return nil }
        var canMove = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(match, kAXPositionAttribute as CFString, &canMove) == .success, canMove.boolValue else { return nil }
        AXUIElementSetMessagingTimeout(match, 0.5)
        element = match
    }

    func move(to position: CGPoint) {
        var position = position
        guard let value = AXValueCreate(.cgPoint, &position) else { return }
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    func minimize() -> Bool {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?, sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return nil }
        var frame = CGRect.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &frame.origin)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &frame.size)
        return frame
    }
}

#if DEBUG
/// Asks a test window to move itself, so the kick can be tested without Accessibility.
nonisolated struct NotificationWindowMover: WindowMoving {
    let id: Int
    func move(to position: CGPoint) {
        post("move", "\(id),\(position.x),\(position.y)")
    }

    func minimize() -> Bool {
        post("minimize", "\(id)")
        return true
    }

    private func post(_ action: String, _ object: String) {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("pet.test." + action), object: object, userInfo: nil, deliverImmediately: true
        )
    }
}
#endif
