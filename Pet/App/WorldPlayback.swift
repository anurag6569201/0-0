#if DEBUG
import AppKit
import SceneKit

/// Exercise the regular render loop with a staged cursor, without touching the
/// user's windows, pointer, Space selection or display arrangement.
enum WorldPlayback {
    static func run() async {
        KickSounds.isSilent = true
        MacPetEnvironment.stageWindows = []
        let pet = PetController.shared
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        pet.stageScreenFrames = [screen]
        let w = screen.width
        let center = CGPoint(x: screen.midX, y: screen.minY + 20)
        pet.configure(with: CGSize(width: w * 4, height: screen.height))
        pet.currentScreenFrame = screen
        pet.stageCursor = center
        pet.characterNode.position = SCNVector3(w / 2, 0, 0)
        let driver = WorldSceneDriver()
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = pet.scene
        renderer.delegate = driver
        driver.select(renderer)
        var time = CACurrentMediaTime()
        var failures = 0
        func check(_ passed: Bool, _ message: String) {
            print("\(passed ? "ok" : "FAIL")  \(message)")
            if !passed { failures += 1 }
        }
        func frame() {
            pet.stayAwake()
            time += 1 / 60
            autoreleasepool { renderer.update(atTime: time) }
        }
        func select(_ index: Int) {
            let before = pet.characterNode.position.x
            pet.beginSameDisplaySpaceEntry(from: pet.activeDesktopIndex, to: index, screenSize: screen.size)
            renderer.pointOfView = pet.getOrUpdateSpaceCamera(spaceID: 100 + index, desktopIndex: index, screenSize: screen.size)
            check(pet.characterNode.position.x == before && renderer.pointOfView?.position.x == (CGFloat(index) + 0.5) * w,
                  "Camera moves to Desktop \(index + 1) without moving the body")
        }
        func arrive(_ index: Int) {
            select(index)
            var peak: CGFloat = 0
            for _ in 0..<Int(60 * (6 + 4 * w / 700)) {
                let before = pet.characterNode.position.x
                frame()
                peak = max(peak, abs(pet.characterNode.position.x - before))
                if !pet.isCompletingSpaceSprint { break }
            }
            let x = pet.characterNode.position.x
            check(!pet.isCompletingSpaceSprint && peak < 23 && abs(x - (CGFloat(index) + 0.5) * w) < 85,
                  "Run finishes on Desktop \(index + 1), largest step \(Int(peak)) pt, x \(Int(x))")
        }
        for _ in 0..<20 { frame() }
        arrive(1)
        select(3)
        for _ in 0..<45 { frame() }
        arrive(0)
        arrive(3)
        pet.goSit()
        for _ in 0..<720 {
            frame()
            if pet.isSitting { break }
        }
        check(pet.isSitting, "Seated before switch")
        arrive(1)
        check(!pet.isSitting && !pet.isStandingUp, "Stands up and runs on a Space switch")

        // The next monitor's left edge also happens to be Desktop 2's
        // left edge in this scene. Do not open that camera too early.
        let source = WorldDisplaySlice(displayID: 1, hardwareDisplayID: 1, frame: screen,
                                       spaceIDs: [100, 101, 102, 103], visibleSpaceIndex: 0)
        select(0)
        let right = CGRect(x: screen.maxX, y: 0, width: 1100, height: 800)
        pet.stageScreenFrames = [screen, right]
        pet.stageCursor = CGPoint(x: right.midX, y: 20)
        check(!pet.canDepart(from: source), "Monitor transfer waits for the selected Desktop")
        for _ in 0..<600 {
            frame()
            if pet.canDepart(from: source) { break }
        }
        check(pet.canDepart(from: source) && pet.characterNode.position.x <= w,
              "The pet reaches Desktop 1 before crossing onto the monitor")

        // Use different screen sizes and Space indices on either side. At the
        // instant of transfer both cameras must project the same pixel.
        let width: CGFloat = 1100, height: CGFloat = 800
        let layouts: [CGPoint] = [
            CGPoint(x: screen.maxX, y: 0), CGPoint(x: -width, y: 0),
            CGPoint(x: 100, y: screen.maxY), CGPoint(x: 100, y: -height),
            CGPoint(x: screen.maxX, y: 350), CGPoint(x: screen.maxX, y: -350)
        ]
        for origin in layouts {
            let other = CGRect(origin: origin, size: CGSize(width: width, height: height))
            pet.stageScreenFrames = [screen, other]
            for returning in [false, true] {
                let target = returning ? screen : other
                let cursor = CGPoint(x: target.midX, y: target.minY + 20)
                let route = DisplayTraversalGeometry(
                    source: returning ? other : screen, destination: target,
                    sourceSpace: pet.activeDesktopIndex, destinationSpace: returning ? 1 : 2,
                    scale: pet.characterNode.scale.x, preferredGlobalPoint: cursor
                )
                pet.stageCursor = cursor
                let center = route.portalCameraCenterInSourceScene
                let portal = pet.getOrUpdatePortalCamera(centerX: center.x, centerY: center.y, screenSize: target.size)
                var crossed = false, error = CGFloat.infinity, climbed = false, fell = false
                pet.onCrossDisplayDepartureCompleted = { geometry in
                    let before = pet.characterNode.position
                    let camera = portal.position
                    pet.completeCrossDisplayEntry(geometry: geometry, destinationWorldSize: CGSize(width: 4 * target.width, height: target.height))
                    let after = pet.characterNode.position
                    let primary = pet.getOrUpdateSpaceCamera(
                        spaceID: returning ? 101 : 202, desktopIndex: geometry.destinationSpace, screenSize: target.size
                    )
                    renderer.pointOfView = primary
                    if primary.camera?.orthographicScale == portal.camera?.orthographicScale {
                        error = hypot(after.x - primary.position.x - (before.x - camera.x),
                                      after.y - primary.position.y - (before.y - camera.y))
                    }
                    crossed = true
                }
                pet.beginCrossDisplayDeparture(geometry: route)
                for i in 0..<1200 {
                    frame()
                    climbed = climbed || pet.isClimbingToUpperDisplay || pet.isClimbingToElevatedDisplay
                    fell = fell || pet.isDroppingThroughBottomSeam || pet.isLeapingToLowerDisplay
                    if i % 4 == 0 { await Task.yield() }
                    if crossed && !pet.isFalling { break }
                }
                let needsClimb = route.direction == .above || route.isElevatedSeam
                let needsFall = route.direction == .below || route.isDepressedSeam
                check(crossed && error < 1 && climbed == needsClimb && fell == needsFall && pet.characterNode.position.y == 0,
                      "\(route.direction) offset \(Int(route.verticalOffset)), climb \(climbed), fall \(fell), projection error \(error) pt")
                if !crossed { print("Stalled at \(pet.characterNode.position), \(pet.activity)"); exit(1) }
                for _ in 0..<180 { frame() }
            }
        }
        print("World playback finished with \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
