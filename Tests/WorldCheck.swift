// Run with:
// swiftc Pet/World/DisplayTraversalGeometry.swift Tests/WorldCheck.swift -o /tmp/pet-world-check && /tmp/pet-world-check
import CoreGraphics
import Foundation

@main
struct WorldCheck {
    // Four displays form a staircase. Diagonally touching corners cannot take a shortcut.
    private static func checkRoutes(_ mac: WorldDisplaySlice, _ right: WorldDisplaySlice) {
        let lower = WorldDisplaySlice(
            displayID: 3, hardwareDisplayID: 33, frame: CGRect(x: 1000, y: -600, width: 800, height: 600),
            spaceIDs: [301], visibleSpaceIndex: 0
        )
        let far = WorldDisplaySlice(
            displayID: 4, hardwareDisplayID: 44, frame: CGRect(x: 1800, y: -600, width: 900, height: 600),
            spaceIDs: [401], visibleSpaceIndex: 0
        )
        let world = PetWorldTopology(displays: [far, lower, mac, right])
        for path in [[mac, right, lower, far], [far, lower, right, mac]] {
            for (from, next) in zip(path, path.dropFirst()) {
                precondition(world.nextHopDisplay(from: from, toward: path.last!) == next,
                             "Multi-monitor travel must cross each connecting edge in order")
            }
        }
    }

    private static func checkReconciliation(_ mac: WorldDisplaySlice, _ right: WorldDisplaySlice) {
        func reconcile(_ displays: [WorldDisplaySlice], x: CGFloat) -> WorldTopologyReconciliation {
            PetWorldTopology(displays: displays).reconcile(
                previousDisplayID: mac.displayID, previousHardwareDisplayID: mac.hardwareDisplayID,
                previousScreenFrame: mac.frame, previousSpaceIndex: 1, previousSpaceID: 102,
                characterWorldX: x, characterY: 100, characterScale: 1.75,
                preferredFallbackPoint: CGPoint(x: right.frame.midX, y: right.frame.midY)
            )!
        }

        let switched = WorldDisplaySlice(
            displayID: 1, hardwareDisplayID: mac.hardwareDisplayID, frame: mac.frame,
            spaceIDs: [101, 102], visibleSpaceIndex: 0
        )
        let departure = reconcile([switched], x: 1250)
        precondition(!departure.didRemapSpace && departure.characterWorldX == 1250,
                     "Switching visible Spaces must preserve the starting position of the run")

        let reordered = WorldDisplaySlice(
            displayID: 2, hardwareDisplayID: mac.hardwareDisplayID, frame: mac.frame,
            spaceIDs: [103, 101, 102], visibleSpaceIndex: 2
        )
        // The pet is still 200 points short of the destination when a Space is inserted.
        let midRun = reconcile([reordered], x: 800)
        precondition(!midRun.didChangeDisplay && midRun.didRemapSpace && midRun.spaceID == 102)
        precondition(midRun.spaceIndex == 2 && midRun.characterWorldX == 1800,
                     "Reordering must preserve the remaining distance to the Space boundary")

        let disconnected = reconcile([right], x: 1250)
        precondition(disconnected.didChangeDisplay && disconnected.display == right)
        precondition(disconnected.spaceID == 203 && disconnected.characterWorldX == 1800,
                     "After disconnection, keep the pet a quarter of the way across the visible Desktop")
    }

    private static func checkNarrowOverlap(_ source: CGRect) {
        // Just 12 points of shared edge, smaller than the usual padding on either side.
        let lower = CGRect(x: 988, y: -600, width: 800, height: 600)
        for (from, to, direction) in [(source, lower, DisplaySeamDirection.below), (lower, source, .above)] {
            let seam = DisplayTraversalGeometry(
                source: from, destination: to, sourceSpace: 1, destinationSpace: 2,
                scale: 1.75, preferredGlobalPoint: CGPoint(x: to.midX, y: to.midY)
            )
            precondition(seam.direction == direction)
            let mapped = seam.mappedDestinationPosition(fromSourceWorldX: seam.departureX, sourceY: seam.departureY)
            let before = CGPoint(x: from.minX + seam.departureX - from.width, y: from.minY + seam.departureY)
            let after = CGPoint(x: to.minX + mapped.x - 2 * to.width, y: to.minY + mapped.y)
            precondition((lower.minX...source.maxX).contains(before.x))
            precondition(before == after, "The same body point must line up across both screens")
        }
    }

    static func main() {
        let source = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let cases: [(CGRect, DisplaySeamDirection)] = [
            (CGRect(x: 1000, y: 0, width: 800, height: 800), .right),
            (CGRect(x: -800, y: 0, width: 800, height: 800), .left),
            (CGRect(x: 0, y: 800, width: 1000, height: 600), .above),
            (CGRect(x: 0, y: -600, width: 1000, height: 600), .below)
        ]
        for (frame, expected) in cases {
            let geometry = DisplayTraversalGeometry(
                source: source, destination: frame, sourceSpace: 1, destinationSpace: 2,
                scale: 1.75, preferredGlobalPoint: CGPoint(x: 500, y: 400)
            )
            precondition(geometry.direction == expected)
            precondition(geometry.hasDepartedSource(
                characterWorldX: geometry.departureX, characterY: geometry.departureY
            ))
            let mapped = geometry.mappedDestinationPosition(
                fromSourceWorldX: geometry.departureX, sourceY: geometry.departureY
            )
            precondition(mapped.x >= frame.width * 2 && mapped.x <= frame.width * 3)
            precondition(mapped.y >= 0 && mapped.y <= frame.height)
        }
        let first = WorldDisplaySlice(displayID: 1, hardwareDisplayID: 11, frame: source, spaceIDs: [101, 102], visibleSpaceIndex: 1)
        let second = WorldDisplaySlice(displayID: 2, hardwareDisplayID: 22, frame: cases[0].0, spaceIDs: [201, 202, 203], visibleSpaceIndex: 2)
        let topology = PetWorldTopology(displays: [first, second])
        precondition(topology.display(containingPoint: CGPoint(x: 1100, y: 300))?.hardwareDisplayID == 22)
        precondition(topology.display(containingPoint: CGPoint(x: 1000, y: 300)) == second)
        precondition(topology.totalDesktopCount == 5)
        precondition(second.worldX(forLocalX: 100, inSpace: 2) == 1700)
        checkRoutes(first, second)
        checkReconciliation(first, second)
        checkNarrowOverlap(source)
        print("display seams and Space world checks passed")
    }
}
