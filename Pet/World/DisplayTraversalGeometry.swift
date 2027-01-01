import Foundation
import CoreGraphics

/// Physical relation between two displays in macOS "Arrange Displays" space.
enum DisplaySeamDirection: String, Equatable, Sendable {
    /// Destination display is to the left of the source display.
    case left
    /// Destination display is to the right of the source display.
    case right
    /// Destination display is below the source display (pet runs to overlap X and falls down into destination).
    case below
    /// Destination display is above the source display (pet runs to overlap X and climbs up into destination).
    case above

    var isHorizontal: Bool {
        self == .left || self == .right
    }

    var isVertical: Bool {
        self == .below || self == .above
    }
}

/// Pure geometric model for continuous cross-display pet travel across any pair of
/// physical displays (Left, Right, Above, Below) and their active Mission Control Spaces.
///
/// Models the visible screens as a connected 2D physical canvas (matching macOS "Arrange Displays"),
/// while each display's Mission Control Desktops form its own parallel horizontal strip:
/// - Horizontal seams (`.left` / `.right`): the pet runs continuously across the shared vertical edge,
///   with `portalCameraCenterInSourceScene` placing a secondary camera on the destination display
///   directly abutting the source display's seam so half the pet's body renders on both screens simultaneously.
/// - Downward seams (`.below`, e.g. Monitor -> iPad below): the pet runs to the horizontal overlap
///   seam on the source display and drops through `y = 0`; the destination portal camera views `[-destHeight, 0]`
///   so the pet's legs and feet appear at the top of the lower display while its torso and head are still
///   dropping through the bottom of the upper display.
/// - Upward seams (`.above`, e.g. iPad -> Monitor above): the pet runs to the horizontal overlap
///   seam on the lower display and climbs up through `y = source.height`; the destination portal camera
///   views `[source.height, source.height + destHeight]` so the pet's hands, head, and torso emerge from
///   the bottom of the upper display while its legs are still climbing out of the top of the lower display.
struct DisplayTraversalGeometry: Equatable, Sendable {
    let source: CGRect
    let destination: CGRect
    let sourceSpace: Int
    let destinationSpace: Int
    let scale: CGFloat
    let direction: DisplaySeamDirection
    let movingRight: Bool
    let margin: CGFloat
    /// World X on the source display where departure completes (for horizontal seams, outside the bezel;
    /// for vertical seams, the aligned X inside the shared horizontal overlap between the two displays).
    let departureX: CGFloat
    /// SceneKit Y on the source display where vertical departure completes (`< 0` for `.below`, `source.height` for `.above`).
    let departureY: CGFloat
    /// World X on the destination display where the pet enters.
    let entryX: CGFloat
    /// SceneKit Y on the destination display where handoff occurs after crossing the seam.
    let entryY: CGFloat
    /// World X on the destination display where the pet is fully inside the bezel corridor.
    let arrivalX: CGFloat
    /// SceneKit Y on the destination display where the pet settles (`0` ground).
    let arrivalY: CGFloat
    /// Physical overlap interval `[minX, maxX]` in global AppKit screen coordinates for vertical seams,
    /// or `[minY, maxY]` for horizontal seams.
    let sharedSeamRange: ClosedRange<CGFloat>
    /// Vertical difference in global screen coordinates between destination and source display floors (destination.minY - source.minY).
    let verticalOffset: CGFloat

    /// True if destination display sits substantially higher ("half-up" or elevated monitor) than source display.
    var isElevatedSeam: Bool {
        direction.isHorizontal && verticalOffset >= 195.0
    }

    /// True if destination display sits substantially lower than source display (cliff / drop ledge).
    var isDepressedSeam: Bool {
        direction.isHorizontal && verticalOffset <= -195.0
    }

    /// A step up starts a hand's reach before the wall. On a step down, gravity
    /// takes over as soon as the pet leaves the floor of the source monitor.
    func approachX(reach: CGFloat) -> CGFloat {
        guard isElevatedSeam || isDepressedSeam else { return departureX }
        let edge = CGFloat(sourceSpace + (movingRight ? 1 : 0)) * source.width
        let inset = isElevatedSeam ? min(reach, source.width / 2) : 0
        return edge + (movingRight ? -inset : inset)
    }

    init(
        source: CGRect,
        destination: CGRect,
        sourceSpace: Int,
        destinationSpace: Int,
        scale: CGFloat,
        preferredGlobalPoint: CGPoint? = nil
    ) {
        self.source = source
        self.destination = destination
        self.sourceSpace = max(0, sourceSpace)
        self.destinationSpace = max(0, destinationSpace)

        let seamDirection = Self.resolveSeamDirection(source: source, destination: destination)
        self.direction = seamDirection

        let vOffset = destination.minY - source.minY
        self.verticalOffset = vOffset

        let safeScale = max(scale, 0.05)
        self.scale = safeScale
        let bezelMargin = min(100.0 * safeScale, destination.width * 0.45)
        self.margin = bezelMargin

        let sourceWidth = max(source.width, 1)
        let destinationWidth = max(destination.width, 1)
        let sourceSpaceBaseX = CGFloat(self.sourceSpace) * sourceWidth
        let destinationSpaceBaseX = CGFloat(self.destinationSpace) * destinationWidth

        let maxArrivalInset = max(min(destinationWidth * 0.45, destinationWidth - 1), 1)
        let arrivalInset = min(bezelMargin, maxArrivalInset)

        let isElevated = seamDirection.isHorizontal && vOffset >= 195.0
        let isDepressed = seamDirection.isHorizontal && vOffset <= -195.0

        switch seamDirection {
        case .right:
            self.movingRight = true
            self.departureX = sourceSpaceBaseX + sourceWidth + bezelMargin
            self.departureY = isElevated ? vOffset : 0
            self.entryX = destinationSpaceBaseX - bezelMargin
            self.entryY = isDepressed ? abs(vOffset) : 0
            self.arrivalX = destinationSpaceBaseX + arrivalInset
            self.arrivalY = 0
            let overlapMinY = max(source.minY, destination.minY)
            let overlapMaxY = min(source.maxY, destination.maxY)
            self.sharedSeamRange = overlapMinY <= overlapMaxY
                ? overlapMinY...overlapMaxY
                : min(source.minY, destination.minY)...max(source.maxY, destination.maxY)

        case .left:
            self.movingRight = false
            self.departureX = sourceSpaceBaseX - bezelMargin
            self.departureY = isElevated ? vOffset : 0
            self.entryX = destinationSpaceBaseX + destinationWidth + bezelMargin
            self.entryY = isDepressed ? abs(vOffset) : 0
            self.arrivalX = destinationSpaceBaseX + destinationWidth - arrivalInset
            self.arrivalY = 0
            let overlapMinY = max(source.minY, destination.minY)
            let overlapMaxY = min(source.maxY, destination.maxY)
            self.sharedSeamRange = overlapMinY <= overlapMaxY
                ? overlapMinY...overlapMaxY
                : min(source.minY, destination.minY)...max(source.maxY, destination.maxY)

        case .below, .above:
            // Compute the horizontal overlap in global AppKit screen space between the upper and lower displays
            // (e.g. the iPad attached beneath the left half of the external monitor in Arrange Displays).
            let rawOverlapMinX = max(source.minX, destination.minX)
            let rawOverlapMaxX = min(source.maxX, destination.maxX)
            let edgePadding = min(36.0 * safeScale, min(sourceWidth, destinationWidth) * 0.25)

            let overlapRange: ClosedRange<CGFloat>
            if rawOverlapMinX + 2 * edgePadding <= rawOverlapMaxX {
                overlapRange = (rawOverlapMinX + edgePadding)...(rawOverlapMaxX - edgePadding)
            } else if rawOverlapMinX <= rawOverlapMaxX {
                let mid = (rawOverlapMinX + rawOverlapMaxX) * 0.5
                overlapRange = mid...mid
            } else {
                let clampedMid = min(max(destination.midX, source.minX + edgePadding), source.maxX - edgePadding)
                overlapRange = clampedMid...clampedMid
            }
            self.sharedSeamRange = overlapRange

            let desiredGlobalX = preferredGlobalPoint?.x ?? ((overlapRange.lowerBound + overlapRange.upperBound) * 0.5)
            let seamGlobalX = min(max(desiredGlobalX, overlapRange.lowerBound), overlapRange.upperBound)

            // Both cameras must use the same global X, even for a narrow overlap
            // where there isn't enough room for the usual edge padding.
            let sourceLocalX = min(max(seamGlobalX - source.minX, 0), sourceWidth)
            let destinationLocalX = min(max(seamGlobalX - destination.minX, 0), destinationWidth)

            self.movingRight = destination.midX >= source.midX
            self.departureX = sourceSpaceBaseX + sourceLocalX
            self.entryX = destinationSpaceBaseX + destinationLocalX
            self.arrivalX = destinationSpaceBaseX + destinationLocalX
            self.arrivalY = 0

            if seamDirection == .below {
                let destHeight = max(destination.height, 1)
                let fullBodyDrop = min(185.0 * safeScale, max(destHeight * 0.45, 60.0 * safeScale))
                self.departureY = -fullBodyDrop
                self.entryY = max(destHeight - fullBodyDrop, 0)
            } else {
                self.departureY = max(source.height, 1)
                self.entryY = 0
            }
        }
    }

    /// Classifies how `destination` is arranged relative to `source` in macOS Display Arrangement.
    static func resolveSeamDirection(source: CGRect, destination: CGRect) -> DisplaySeamDirection {
        let overlapX = min(source.maxX, destination.maxX) - max(source.minX, destination.minX)
        let overlapY = min(source.maxY, destination.maxY) - max(source.minY, destination.minY)

        let dx: CGFloat
        if destination.minX >= source.maxX - 2 {
            dx = destination.minX - source.maxX
        } else if destination.maxX <= source.minX + 2 {
            dx = source.minX - destination.maxX
        } else {
            dx = -overlapX
        }

        let dy: CGFloat
        if destination.minY >= source.maxY - 2 {
            dy = destination.minY - source.maxY
        } else if destination.maxY <= source.minY + 2 {
            dy = source.minY - destination.maxY
        } else {
            dy = -overlapY
        }

        // Any positive length of shared edge is traversable. A single corner
        // isn't an edge, even when the two displays are very close together.
        if overlapX > 0 && overlapY <= 0 {
            return destination.midY < source.midY ? .below : .above
        }

        // If the two screens share vertical overlap and sit side by side, treat as horizontal.
        if overlapY > 0 && overlapX <= 0 {
            return destination.midX >= source.midX ? .right : .left
        }

        // Fallback for diagonal or gapped arrangements: pick the dominant axis.
        let centerDX = destination.midX - source.midX
        let centerDY = destination.midY - source.midY
        if abs(centerDY) > abs(centerDX) && dy >= dx {
            return centerDY < 0 ? .below : .above
        }
        return centerDX >= 0 ? .right : .left
    }

    /// Center `(x, y)` in the Source display's SceneKit coordinate space where the Destination
    /// display's portal camera frustum (`destination.size`) abuts the shared seam.
    ///
    /// Because the two camera frustums touch along the exact seam line, any part of the pet's 3D mesh
    /// that crosses the source screen edge is immediately and simultaneously rendered on the destination screen.
    var portalCameraCenterInSourceScene: CGPoint {
        let sourceWidth = max(source.width, 1)
        let sourceHeight = max(source.height, 1)
        let destWidth = max(destination.width, 1)
        let destHeight = max(destination.height, 1)
        let sourceSpaceBaseX = CGFloat(sourceSpace) * sourceWidth

        switch direction {
        case .left:
            let seamX = sourceSpaceBaseX
            let destCenterY = destHeight / 2 + (isElevatedSeam || isDepressedSeam ? verticalOffset : 0)
            return CGPoint(x: seamX - destWidth / 2, y: destCenterY)
        case .right:
            let seamX = sourceSpaceBaseX + sourceWidth
            let destCenterY = destHeight / 2 + (isElevatedSeam || isDepressedSeam ? verticalOffset : 0)
            return CGPoint(x: seamX + destWidth / 2, y: destCenterY)
        case .below:
            let alignedCenterX = sourceSpaceBaseX + (destination.midX - source.minX)
            return CGPoint(x: alignedCenterX, y: -destHeight / 2)
        case .above:
            let alignedCenterX = sourceSpaceBaseX + (destination.midX - source.minX)
            return CGPoint(x: alignedCenterX, y: sourceHeight + destHeight / 2)
        }
    }

    /// Maps a character's current `(sourceWorldX, sourceY)` in the Source display's SceneKit coordinates
    /// to the exact `(destinationWorldX, destinationY)` on the Destination display's primary camera so
    /// swapping from `portalCameraNode` to `overlayCameraNode` has zero sub-pixel shift.
    func mappedDestinationPosition(fromSourceWorldX sourceWorldX: CGFloat, sourceY: CGFloat) -> CGPoint {
        let destWidth = max(destination.width, 1)
        let destHeight = max(destination.height, 1)
        let portalCenter = portalCameraCenterInSourceScene
        let portalMinX = portalCenter.x - destWidth / 2
        let portalMinY = portalCenter.y - destHeight / 2

        let localDestX = sourceWorldX - portalMinX
        let localDestY = sourceY - portalMinY

        let clampedLocalX = min(max(localDestX, 0), destWidth)
        let destWorldX = CGFloat(destinationSpace) * destWidth + clampedLocalX
        let destY: CGFloat
        switch direction {
        case .below:
            destY = min(max(localDestY, 0), destHeight)
        case .left, .right:
            destY = (isElevatedSeam || isDepressedSeam) ? min(max(localDestY, 0), destHeight) : 0
        case .above:
            destY = 0
        }
        return CGPoint(x: destWorldX, y: destY)
    }

    /// Returns true once the character's position on the source display has crossed the departure threshold
    /// (meaning 100% of the character's 3D body is now inside the destination display's portal camera).
    func hasDepartedSource(characterWorldX: CGFloat, characterY: CGFloat = 0) -> Bool {
        switch direction {
        case .right:
            if isElevatedSeam {
                return characterWorldX >= departureX - 2.0 && characterY >= departureY - 4.0
            }
            return characterWorldX >= departureX - 1.0
        case .left:
            if isElevatedSeam {
                return characterWorldX <= departureX + 2.0 && characterY >= departureY - 4.0
            }
            return characterWorldX <= departureX + 1.0
        case .below:
            return abs(characterWorldX - departureX) <= 14.0 && characterY <= departureY + 2.0
        case .above:
            return abs(characterWorldX - departureX) <= 14.0 && characterY >= departureY - 2.0
        }
    }

    /// Returns true while the character is still inside the bezel entry corridor on the destination display.
    func isInEntryCorridor(characterWorldX: CGFloat, characterY: CGFloat = 0) -> Bool {
        switch direction {
        case .right:
            return characterWorldX < arrivalX || (isDepressedSeam && characterY > 1.0)
        case .left:
            return characterWorldX > arrivalX || (isDepressedSeam && characterY > 1.0)
        case .below, .above:
            return characterY > 1.0
        }
    }
}

/// Immutable descriptor for one physical display and its ordered Mission Control Spaces.
struct WorldDisplaySlice: Equatable, Sendable {
    /// 1-based display index matching `NSScreen.screens` order and `NativeSpacesController`.
    let displayID: Int
    /// Stable CoreGraphics `CGDirectDisplayID` (from `NSScreenNumber`) that survives screen reordering.
    let hardwareDisplayID: UInt32
    /// AppKit global screen frame.
    let frame: CGRect
    /// Ordered native `ManagedSpaceID`s owned by this display.
    let spaceIDs: [Int]
    /// Currently visible 0-based local Space index on this display.
    let visibleSpaceIndex: Int
    /// Global 1-based sequential desktop numbers (e.g. Mac `#1, #2`, Left Monitor `#3, #4, #5`).
    let globalDesktopNumbers: [Int]

    init(
        displayID: Int,
        hardwareDisplayID: UInt32,
        frame: CGRect,
        spaceIDs: [Int],
        visibleSpaceIndex: Int,
        globalDesktopNumbers: [Int] = []
    ) {
        self.displayID = displayID
        self.hardwareDisplayID = hardwareDisplayID
        self.frame = frame
        self.spaceIDs = spaceIDs
        self.visibleSpaceIndex = visibleSpaceIndex
        if globalDesktopNumbers.count == spaceIDs.count && !globalDesktopNumbers.isEmpty {
            self.globalDesktopNumbers = globalDesktopNumbers
        } else {
            self.globalDesktopNumbers = Array(1...max(spaceIDs.count, 1))
        }
    }

    var spaceCount: Int {
        max(spaceIDs.count, 1)
    }

    /// The global 1-based Desktop number currently visible on this physical display (e.g. `#1` on Mac, `#3` on Monitor).
    var activeGlobalDesktopNumber: Int {
        let idx = clampSpaceIndex(visibleSpaceIndex)
        guard globalDesktopNumbers.indices.contains(idx) else { return idx + 1 }
        return globalDesktopNumbers[idx]
    }

    var screenWidth: CGFloat {
        max(frame.width, 1)
    }

    var screenHeight: CGFloat {
        max(frame.height, 1)
    }

    var stripWidth: CGFloat {
        screenWidth * CGFloat(spaceCount)
    }

    var worldSize: CGSize {
        CGSize(width: stripWidth, height: screenHeight)
    }

    func clampSpaceIndex(_ index: Int) -> Int {
        min(max(index, 0), spaceCount - 1)
    }

    func spaceID(atLocalIndex index: Int) -> Int? {
        guard spaceIDs.indices.contains(index) else { return nil }
        return spaceIDs[index]
    }

    func localSpaceIndex(forSpaceID spaceID: Int) -> Int? {
        spaceIDs.firstIndex(of: spaceID)
    }

    func worldX(forLocalX localX: CGFloat, inSpace spaceIndex: Int) -> CGFloat {
        let clampedSpace = clampSpaceIndex(spaceIndex)
        let clampedLocalX = min(max(localX, 0), screenWidth)
        return CGFloat(clampedSpace) * screenWidth + clampedLocalX
    }

    func localX(forWorldX worldX: CGFloat, inSpace spaceIndex: Int) -> CGFloat {
        let clampedSpace = clampSpaceIndex(spaceIndex)
        return worldX - CGFloat(clampedSpace) * screenWidth
    }

    func spaceIndex(containingWorldX worldX: CGFloat) -> Int {
        guard screenWidth > 0 else { return 0 }
        let raw = Int(floor(worldX / screenWidth))
        return clampSpaceIndex(raw)
    }
}

/// Result of reconciling the pet's world state against an updated display/Space topology.
struct WorldTopologyReconciliation: Equatable, Sendable {
    let display: WorldDisplaySlice
    let spaceIndex: Int
    let spaceID: Int?
    let worldSize: CGSize
    let characterWorldX: CGFloat
    let characterY: CGFloat
    let didChangeDisplay: Bool
    let didRemapSpace: Bool
}

/// Unified, dynamic model of the pet's multi-display, multi-desktop 2D world.
struct PetWorldTopology: Equatable, Sendable {
    let displays: [WorldDisplaySlice]
    let displaysHaveSeparateSpaces: Bool

    init(displays: [WorldDisplaySlice], displaysHaveSeparateSpaces: Bool = true) {
        self.displays = displays
        self.displaysHaveSeparateSpaces = displaysHaveSeparateSpaces
    }

    var isEmpty: Bool {
        displays.isEmpty
    }

    /// Total number of Mission Control Desktops across all connected displays.
    var totalDesktopCount: Int {
        displays.reduce(0) { $0 + $1.spaceCount }
    }

    func display(forDisplayID displayID: Int) -> WorldDisplaySlice? {
        displays.first(where: { $0.displayID == displayID })
    }

    func display(forHardwareID hardwareID: UInt32) -> WorldDisplaySlice? {
        guard hardwareID != 0 else { return nil }
        return displays.first(where: { $0.hardwareDisplayID == hardwareID })
    }

    func display(containingPoint point: CGPoint) -> WorldDisplaySlice? {
        if let exact = displays.first(where: { $0.frame.contains(point) }) {
            return exact
        }
        return displays.min(by: {
             Self.distanceSquared(from: point, to: $0.frame) < Self.distanceSquared(from: point, to: $1.frame)
        })
    }

    func display(matchingFrame frame: CGRect, tolerance: CGFloat = 1.5) -> WorldDisplaySlice? {
        displays.first(where: {
            abs($0.frame.minX - frame.minX) < tolerance &&
            abs($0.frame.minY - frame.minY) < tolerance &&
            abs($0.frame.width - frame.width) < tolerance &&
            abs($0.frame.height - frame.height) < tolerance
        })
    }

    /// Finds the next hop display when traveling from `sourceDisplay` toward `finalDestinationDisplay`.
    func nextHopDisplay(
        from sourceDisplay: WorldDisplaySlice,
        toward finalDestinationDisplay: WorldDisplaySlice
    ) -> WorldDisplaySlice {
        guard sourceDisplay.hardwareDisplayID != finalDestinationDisplay.hardwareDisplayID,
              displays.count > 2 else {
            return finalDestinationDisplay
        }

        // Breadth first, carrying the first step of each path. Even a long
        // chain of monitors must be visited one physical seam at a time.
        var visited: Set<UInt32> = [sourceDisplay.hardwareDisplayID]
        var queue: [(display: WorldDisplaySlice, first: WorldDisplaySlice?)] = [(sourceDisplay, nil)]
        var index = 0
        while index < queue.count {
            let step = queue[index]
            index += 1
            for candidate in displays where !visited.contains(candidate.hardwareDisplayID)
                && sharesDirectSeam(step.display.frame, candidate.frame) {
                let next = step.first ?? candidate
                if candidate.hardwareDisplayID == finalDestinationDisplay.hardwareDisplayID { return next }
                visited.insert(candidate.hardwareDisplayID)
                queue.append((candidate, next))
            }
        }

        return finalDestinationDisplay
    }

    private func sharesDirectSeam(_ a: CGRect, _ b: CGRect, maxGap: CGFloat = 48.0) -> Bool {
        let overlapX = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let overlapY = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let horizontalGap = max(0, max(a.minX - b.maxX, b.minX - a.maxX))
        let verticalGap = max(0, max(a.minY - b.maxY, b.minY - a.maxY))
        return (overlapY > 0 && horizontalGap <= maxGap) || (overlapX > 0 && verticalGap <= maxGap)
    }

    /// Reconciles the pet's current display, Space, and position when the world grows or shrinks.
    func reconcile(
        previousDisplayID: Int,
        previousHardwareDisplayID: UInt32,
        previousScreenFrame: CGRect?,
        previousSpaceIndex: Int,
        previousSpaceID: Int?,
        characterWorldX: CGFloat,
        characterY: CGFloat,
        characterScale: CGFloat,
        preferredFallbackPoint: CGPoint? = nil
    ) -> WorldTopologyReconciliation? {
        guard !displays.isEmpty else { return nil }

        let resolvedDisplay: WorldDisplaySlice
        let didChangeDisplay: Bool

        if let byHardware = display(forHardwareID: previousHardwareDisplayID) {
            resolvedDisplay = byHardware
            didChangeDisplay = false
        } else if previousHardwareDisplayID == 0, let prevFrame = previousScreenFrame, let byFrame = display(matchingFrame: prevFrame) {
            resolvedDisplay = byFrame
            didChangeDisplay = false
        } else if let byID = display(forDisplayID: previousDisplayID), previousHardwareDisplayID == 0 {
            resolvedDisplay = byID
            didChangeDisplay = false
        } else if let point = preferredFallbackPoint, let byPoint = display(containingPoint: point) {
            resolvedDisplay = byPoint
            didChangeDisplay = true
        } else {
            resolvedDisplay = displays[0]
            didChangeDisplay = true
        }

        let oldScreenWidth = max(previousScreenFrame?.width ?? resolvedDisplay.screenWidth, 1)
        let newScreenWidth = resolvedDisplay.screenWidth
        let oldLocalX = characterWorldX - CGFloat(max(previousSpaceIndex, 0)) * oldScreenWidth
        let normalizedLocalX = min(max(oldLocalX / oldScreenWidth, 0), 1)

        let safeScale = max(characterScale, 0.05)
        let margin = min(42.0 * safeScale + 8.0, newScreenWidth / 3.0)

        if didChangeDisplay {
            let targetSpaceIndex = resolvedDisplay.visibleSpaceIndex
            let targetSpaceID = resolvedDisplay.spaceID(atLocalIndex: targetSpaceIndex)
            let newLocalX = min(
                max(normalizedLocalX * newScreenWidth, margin),
                max(newScreenWidth - margin, margin)
            )
            let newWorldX = resolvedDisplay.worldX(forLocalX: newLocalX, inSpace: targetSpaceIndex)
            let estimatedHeight = 160.0 * safeScale
            let newY = min(max(characterY, 0), max(resolvedDisplay.screenHeight - estimatedHeight, 0))

            return WorldTopologyReconciliation(
                display: resolvedDisplay,
                spaceIndex: targetSpaceIndex,
                spaceID: targetSpaceID,
                worldSize: resolvedDisplay.worldSize,
                characterWorldX: newWorldX,
                characterY: newY,
                didChangeDisplay: true,
                didRemapSpace: true
            )
        }

        let screenWidthChanged = abs(oldScreenWidth - newScreenWidth) > 1.0
        if let prevSpaceID = previousSpaceID,
           let matchingIndex = resolvedDisplay.localSpaceIndex(forSpaceID: prevSpaceID) {
            let indexShifted = matchingIndex != previousSpaceIndex
            let newWorldX: CGFloat
            if screenWidthChanged {
                let preservedLocalX = normalizedLocalX * newScreenWidth
                newWorldX = CGFloat(matchingIndex) * newScreenWidth + preservedLocalX
            } else if indexShifted {
                // Shift by the exact Space-index delta without clamping `oldLocalX` into [0, screenWidth],
                // so a pet mid-journey across Spaces is never teleported forward onto the active screen.
                let shiftedX = characterWorldX + CGFloat(matchingIndex - previousSpaceIndex) * newScreenWidth
                newWorldX = min(max(shiftedX, 0), resolvedDisplay.stripWidth)
            } else {
                newWorldX = min(max(characterWorldX, 0), resolvedDisplay.stripWidth)
            }
            let estimatedHeight = 160.0 * safeScale
            let newY = min(max(characterY, 0), max(resolvedDisplay.screenHeight - estimatedHeight, 0))

            return WorldTopologyReconciliation(
                display: resolvedDisplay,
                spaceIndex: matchingIndex,
                spaceID: prevSpaceID,
                worldSize: resolvedDisplay.worldSize,
                characterWorldX: newWorldX,
                characterY: newY,
                didChangeDisplay: false,
                didRemapSpace: indexShifted || screenWidthChanged
            )
        }

        let spaceWasDeleted = previousSpaceIndex >= resolvedDisplay.spaceCount || previousSpaceID != nil
        let targetSpaceIndex = spaceWasDeleted
            ? resolvedDisplay.visibleSpaceIndex
            : resolvedDisplay.clampSpaceIndex(previousSpaceIndex)
        let targetSpaceID = resolvedDisplay.spaceID(atLocalIndex: targetSpaceIndex)

        let preservedLocalX = min(
            max(normalizedLocalX * newScreenWidth, margin),
            max(newScreenWidth - margin, margin)
        )
        let newWorldX = spaceWasDeleted || screenWidthChanged
            ? resolvedDisplay.worldX(forLocalX: preservedLocalX, inSpace: targetSpaceIndex)
            : min(max(characterWorldX, 0), resolvedDisplay.stripWidth)
        let estimatedHeight = 160.0 * safeScale
        let newY = min(max(characterY, 0), max(resolvedDisplay.screenHeight - estimatedHeight, 0))

        return WorldTopologyReconciliation(
            display: resolvedDisplay,
            spaceIndex: targetSpaceIndex,
            spaceID: targetSpaceID,
            worldSize: resolvedDisplay.worldSize,
            characterWorldX: newWorldX,
            characterY: newY,
            didChangeDisplay: false,
            didRemapSpace: spaceWasDeleted || screenWidthChanged || targetSpaceIndex != previousSpaceIndex
        )
    }

    private static func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx: CGFloat
        if point.x < rect.minX {
            dx = rect.minX - point.x
        } else if point.x > rect.maxX {
            dx = point.x - rect.maxX
        } else {
            dx = 0
        }

        let dy: CGFloat
        if point.y < rect.minY {
            dy = rect.minY - point.y
        } else if point.y > rect.maxY {
            dy = point.y - rect.maxY
        } else {
            dy = 0
        }

        return dx * dx + dy * dy
    }
}
