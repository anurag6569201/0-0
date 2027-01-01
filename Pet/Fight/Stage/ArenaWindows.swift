import AppKit
import ScreenCaptureKit

/// Pictures of the windows that are open, for the ones that come down in a fight. They live as long as the fight, and are
/// never saved or sent. Without the permission to look, a plain drawing of a window comes down instead.
enum ArenaWindows {
    static func pictures(on screen: NSScreen) async -> [CGImage] {
        #if DEBUG
        // Tests take pictures of the stage, and nobody's windows belong in those.
        if FightStore.isTrial { return [] }
        #endif
        guard KickCommand.canSeeWindows, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return [] }
        let own = ProcessInfo.processInfo.processIdentifier, top = NSScreen.screens[0].frame.maxY
        let frame = CGRect(x: screen.frame.minX, y: top - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        let windows = content.windows.filter {
            $0.windowLayer == 0 && $0.owningApplication?.processID != own && $0.frame.width > 320 && $0.frame.height > 220 && frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY))
        }
        var pictures: [CGImage] = []
        for window in windows.prefix(3) {
            let setup = SCStreamConfiguration()
            (setup.width, setup.height) = (Int(window.frame.width), Int(window.frame.height))
            setup.showsCursor = false
            if let picture = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: setup) { pictures.append(picture) }
        }
        return pictures
    }
}
