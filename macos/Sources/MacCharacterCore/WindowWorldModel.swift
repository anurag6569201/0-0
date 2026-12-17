import CoreGraphics
import Foundation
import simd

/// Represents a live macOS desktop window projected into our 3D collider world.
public struct DesktopWindowBox: Sendable, Equatable {
    public let windowID: CGWindowID
    public let ownerName: String
    /// Screen-space frame in top-left global display points.
    public let framePoints: CGRect
    public let layer: Int
}

/// Anchors a Holo3.1 normalized `[0, 1000]` screen coordinate onto its parent
/// `CGWindowID` so even if the user drags the window mid-climb, the character's
/// 3D target updates at 60 Hz without re-running the 4B VLM!
public struct AnchoredScreenTarget: Sendable, Equatable {
    public let windowID: CGWindowID?
    /// Local offset from the owning window's top-left corner (or absolute screen point if windowID == nil).
    public let offsetPoints: CGPoint
    public let originalNormXY: SIMD2<Float>
}

public final class WindowWorldModel {
    public private(set) var windows: [DesktopWindowBox] = []
    public var screenBoundsPoints: CGRect

    /// Virtual scene mapping: how many screen points correspond to 1.0 meter of character height.
    public var pointsPerMeter: CGFloat = 110.0

    public init(screenBoundsPoints: CGRect = CGDisplayBounds(CGMainDisplayID())) {
        self.screenBoundsPoints = screenBoundsPoints
    }

    /// 60 Hz refresh (~0.1 ms) reading visible normal desktop windows via CoreGraphics.
    public func refreshWindows(excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        var parsed: [DesktopWindowBox] = []
        parsed.reserveCapacity(list.count)

        for info in list {
            guard
                let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                let wid = info[kCGWindowNumber as String] as? CGWindowID,
                let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                rect.width >= 60, rect.height >= 40
            else { continue }

            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "Window"
            parsed.append(DesktopWindowBox(windowID: wid, ownerName: owner, framePoints: rect, layer: layer))
        }
        self.windows = parsed
    }

    /// Anchors Holo3.1's `[0, 1000]` normalized screen point to the topmost window underneath it.
    public func anchorHoloPoint(_ normXY: SIMD2<Float>) -> AnchoredScreenTarget {
        let px = screenBoundsPoints.minX + CGFloat(normXY.x / 1000.0) * screenBoundsPoints.width
        let py = screenBoundsPoints.minY + CGFloat(normXY.y / 1000.0) * screenBoundsPoints.height
        let pt = CGPoint(x: px, y: py)

        if let hit = windows.first(where: { $0.framePoints.contains(pt) }) {
            let local = CGPoint(x: pt.x - hit.framePoints.minX, y: pt.y - hit.framePoints.minY)
            return AnchoredScreenTarget(windowID: hit.windowID, offsetPoints: local, originalNormXY: normXY)
        }
        return AnchoredScreenTarget(windowID: nil, offsetPoints: pt, originalNormXY: normXY)
    }

    /// Resolves an anchored target into live 3D world meters (X = horizontal, Y = height above desktop floor, Z = 0).
    public func resolveTargetWorldMeters(_ anchor: AnchoredScreenTarget) -> SIMD3<Float> {
        let pt: CGPoint
        if let wid = anchor.windowID, let win = windows.first(where: { $0.windowID == wid }) {
            pt = CGPoint(
                x: win.framePoints.minX + anchor.offsetPoints.x,
                y: win.framePoints.minY + anchor.offsetPoints.y
            )
        } else {
            pt = anchor.offsetPoints
        }
        return screenPointToWorldMeters(pt)
    }

    public func screenPointToWorldMeters(_ pt: CGPoint) -> SIMD3<Float> {
        let xMeters = Float((pt.x - screenBoundsPoints.midX) / pointsPerMeter)
        // Top-left CG origin -> Y-up world floor at bottom of screen
        let yMeters = Float((screenBoundsPoints.maxY - pt.y) / pointsPerMeter)
        return SIMD3<Float>(xMeters, max(0, yMeters), 0)
    }
}
