#if DEBUG
import AppKit
import SceneKit

/// Development aid: `Pet --snapshots <folder>` plays a short script, saves what the overlay
/// renders after each step, prints the pet's position, and quits.
enum DebugSnapshot {
    static func runIfRequested(window: NSWindow?) {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--snapshots"), arguments.indices.contains(flag + 1) else { return }
        let folder = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)

        let steps: [(name: String, wait: Double, action: () -> Void)] = [
            ("1-launch", 3, {}),
            ("2-wave", 1.2, { PetActions.playOneHandWave() }),
            ("3-dance", 3, { PetActions.playRandomDancePackCenteredOnActiveDesktop() }),
            ("4-climb", 9, { PetActions.stopDance(); _ = PetActions.climbAndPerchOnWindowAutonomously(wallSitAfterClimb: false) }),
        ]
        Task {
            for step in steps {
                step.action()
                try? await Task.sleep(for: .seconds(step.wait))
                save(step.name, window: window, folder: folder)
            }
            NSApp.terminate(nil)
        }
    }

    private static func save(_ name: String, window: NSWindow?, folder: URL) {
        let pet = PetController.shared
        let position = pet.characterNode.position
        print("SNAPSHOT \(name) x=\(Int(position.x)) y=\(Int(position.y)) dancing=\(pet.isDancing) onWindow=\(pet.isOnWindowTop) climbable=\(pet.climbableWindowsOnActiveScreen().count)")
        guard let view = window?.contentView.flatMap({ sceneView(in: $0) }),
              let data = view.snapshot().tiffRepresentation,
              let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
            print("SNAPSHOT \(name) failed")
            return
        }
        try? png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private static func sceneView(in view: NSView) -> SCNView? {
        if let sceneView = view as? SCNView { return sceneView }
        for subview in view.subviews {
            if let found = sceneView(in: subview) { return found }
        }
        return nil
    }
}
#endif
