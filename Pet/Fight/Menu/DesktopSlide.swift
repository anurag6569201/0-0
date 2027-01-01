import AppKit

/// Lets the real desktops move while the fight stays where it is.
///
/// macOS goes to the desktop that has the window somebody has just turned to, and slides there by itself. So a window nobody can see is
/// put on the next desktop, and turned to at the right moment. The fight itself needs a layer above all desktops, or it would slide away with
/// the old one. Both need parts of macOS that are not official. If any of it is missing, `next` is nil and the fight shows a made-up
/// desktop instead.
final class DesktopSlide {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Copy = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Create = @convention(c) (Int32, Int32, Int32) -> UInt64
    private typealias Level = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias Show = @convention(c) (Int32, CFArray) -> Int32
    private typealias Put = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    private typealias Destroy = @convention(c) (Int32, UInt64) -> Int32

    private struct Calls {
        let connection: Int32, copy: Copy, create: Create, level: Level, show: Show, put: Put, destroy: Destroy

        init?() {
            guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
            func find<T>(_ name: String, _ type: T.Type) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: type) } }
            guard let connection = find("SLSMainConnectionID", Connection.self), let copy = find("SLSCopyManagedDisplaySpaces", Copy.self), let create = find("SLSSpaceCreate", Create.self),
                  let level = find("SLSSpaceSetAbsoluteLevel", Level.self), let show = find("SLSShowSpaces", Show.self), let put = find("SLSSpaceAddWindowsAndRemoveFromSpaces", Put.self),
                  let destroy = find("SLSSpaceDestroy", Destroy.self) else { return nil }
            (self.connection, self.copy, self.create, self.level, self.show, self.put, self.destroy) = (connection(), copy, create, level, show, put, destroy)
        }
    }

    /// Where the fight is.
    var screen: NSScreen
    private let calls = Calls()
    private let mover = NativeSpacesController.shared
    private var layer: UInt64?
    /// Where it all began.
    private var home: Int?
    private var anchors: [Int: FightWindow] = [:]

    init(on screen: NSScreen) { self.screen = screen }

    /// Everything on this screen from left to right, desktops and full-screen apps, and which one is shown.
    private var desktops: (all: [(id: Int, isDesktop: Bool)], now: Int)? {
        guard let calls, let displays = calls.copy(calls.connection)?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }.map { CFUUIDCreateString(nil, $0) as String }
        // With one Space across all displays there is a single entry with a name of its own.
        guard let display = displays.first(where: { $0["Display Identifier"] as? String == id }) ?? (displays.count == 1 ? displays[0] : nil),
              let now = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int, let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
        return (spaces.compactMap { one in (one["ManagedSpaceID"] as? Int).map { ($0, one["type"] as? Int == 0) } }, now)
    }

    #if DEBUG
    var shown: Int? { desktops?.now }
    #endif

    /// The desktop on that side, 1 is to the right. Nil when there is none.
    private func next(_ way: Float) -> Int? {
        guard let (all, now) = desktops, let index = all.firstIndex(where: { $0.id == now }) else { return nil }
        // Full-screen apps in between are passed by.
        return way > 0 ? all[(index + 1)...].first(where: \.isDesktop)?.id : all[..<index].last(where: \.isDesktop)?.id
    }

    /// Gets everything in place, a moment before it is needed. False when the real desktops cannot move.
    func prepare(_ way: Float, keeping windows: [NSWindow]) -> Bool {
        guard NSApp.isActive, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let calls, let goal = next(way), let now = desktops?.now, place(on: goal) != nil else { return false }
        home = home ?? now
        if layer == nil {
            let own = calls.create(calls.connection, 1, 0)
            guard own != 0 else { return false }
            layer = own
            _ = calls.level(calls.connection, own, 100)
            _ = calls.show(calls.connection, [own] as CFArray)
            _ = calls.put(calls.connection, own, windows.map(\.windowNumber) as CFArray, 7)
        }
        return true
    }

    private func place(on desktop: Int) -> FightWindow? {
        if let known = anchors[desktop] { return known }
        let window = FightWindow(covering: screen, above: 0)
        window.collectionBehavior = [.managed, .ignoresCycle]
        window.level = .normal
        window.setFrame(CGRect(x: screen.frame.minX + 4, y: screen.frame.minY + 4, width: 2, height: 2), display: false)
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        guard mover.pinOverlay(window.windowNumber, to: desktop) else { window.close(); return nil }
        anchors[desktop] = window
        return window
    }

    /// Off it goes. It takes about a seventh of a second to begin, and a quarter of a second to get there.
    func go(_ way: Float) { next(way).flatMap(place)?.makeKeyAndOrderFront(nil) }

    /// Back to the desktop where it began, and nothing stays behind.
    func finish() {
        if let home, let now = desktops?.now, home != now { place(on: home)?.makeKeyAndOrderFront(nil) }
        let old = Array(anchors.values), layer = layer, calls = calls
        (anchors, self.layer, home) = ([:], nil, nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            old.forEach { $0.orderOut(nil); $0.close() }
            if let layer, let calls { _ = calls.destroy(calls.connection, layer) }
        }
    }
}
