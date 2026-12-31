#if DEBUG
import AppKit
import SceneKit

/// Development aid: `Pet --snapshots <folder>` plays a short script, saves what the overlay
/// renders after each step, prints the pet's position, and quits. Add `--kick` to kick the front window
/// instead, and `--fake-moves` when it is a test window that listens for `pet.test.move`.
enum DebugSnapshot {
    static func runIfRequested(window: NSWindow?) {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--snapshots"), arguments.indices.contains(flag + 1) else { return }
        let folder = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        KickSounds.isSilent = true

        if arguments.contains("--kick") {
            Task {
                await kick(window: window, folder: folder)
                NSApp.terminate(nil)
            }
            return
        }

        if arguments.contains("--outfits") {
            // Changes clothes all the time, to see whether that holds up any frames.
            Task {
                try? await Task.sleep(for: .seconds(3))
                FrameLog.shared.isOn = true
                try? await Task.sleep(for: .seconds(1))
                for outfit in Outfit.all.dropFirst() + [.original] {
                    FrameLog.shared.mark(outfit.id, at: CACurrentMediaTime())
                    Wardrobe.shared.wear(outfit)
                    try? await Task.sleep(for: .seconds(1.2))
                }
                for figure in Figure.all.dropFirst().filter(\.isInstalled) + [.jackie] {
                    FrameLog.shared.mark(figure.id, at: CACurrentMediaTime())
                    Wardrobe.shared.choose(figure)
                    try? await Task.sleep(for: .seconds(1.8))
                }
                for isWorn in [true, false] {
                    for accessory in Accessory.allCases {
                        FrameLog.shared.mark("\(accessory.name) \(isWorn ? "on" : "off")", at: CACurrentMediaTime())
                        Wardrobe.shared.setWorn(isWorn, accessory)
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
                print("TIMING \(FrameLog.shared.report())")
                NSApp.terminate(nil)
            }
            return
        }

        let steps: [(name: String, wait: Double, action: () -> Void)] = [
            ("1-launch", 3, {}),
            ("2-wave", 1.2, { PetActions.playOneHandWave() }),
            ("3-dance", 3, { PetActions.playRandomDancePackCenteredOnActiveDesktop() }),
            ("4-climb", 9, { PetActions.stopDance(); _ = PetActions.climbAndPerchOnWindowAutonomously(wallSitAfterClimb: false) }),
        ]
        Task {
            FrameLog.shared.isOn = arguments.contains("--timing")
            for step in steps {
                FrameLog.shared.mark(step.name, at: CACurrentMediaTime())
                step.action()
                // Follow the pet all the way, since it may finish and move on before the picture is taken.
                var path: [String] = [], reachedWindow = false
                for _ in 0..<Int(step.wait / 0.5) {
                    try? await Task.sleep(for: .seconds(0.5))
                    let position = PetController.shared.characterNode.position
                    path.append("\(Int(position.x)),\(Int(position.y))")
                    reachedWindow = reachedWindow || PetController.shared.isOnWindowTop
                }
                print("PATH \(step.name) reached a window: \(reachedWindow), \(path.joined(separator: " "))")
                if !FrameLog.shared.isOn { save(step.name, window: window, folder: folder) }
            }
            if FrameLog.shared.isOn { print("TIMING \(FrameLog.shared.report())") }
            NSApp.terminate(nil)
        }
    }

    /// Kicks the front window and saves the moments that matter.
    private static func kick(window: NSWindow?, folder: URL) async {
        let pet = PetController.shared
        try? await Task.sleep(for: .seconds(1.2))
        guard let screen = window?.screen else { return }
        if CommandLine.arguments.contains("--climb-first") {
            pet.climbAndPerchOnWindowAutonomously(wallSitAfterClimb: false)
            for _ in 0..<100 where !pet.isOnWindowTop { try? await Task.sleep(for: .seconds(0.1)) }
            try? await Task.sleep(for: .seconds(0.3))
            print("KICK starts on a window: \(pet.isOnWindowTop), y=\(Int(pet.characterNode.position.y))")
        }
        do {
            let asked = CACurrentMediaTime()
            let target = try await KickableWindow.frontmost(on: screen)
            print(String(format: "KICK ready after %.0f ms", (CACurrentMediaTime() - asked) * 1000))
            // Never touch a real window during a test.
            guard !CommandLine.arguments.contains("--fake-moves") || target.appName == "kicktarget" else {
                print("KICK skipped, the front window belongs to \(target.appName)")
                return
            }
            print("KICK \(target.appName) at \(target.frame), real picture: \(CGPreflightScreenCaptureAccess())")
            FrameLog.shared.isOn = CommandLine.arguments.contains("--timing")
            if let flag = CommandLine.arguments.firstIndex(of: "--variation") { pet.kickVariation = Int(CommandLine.arguments[flag + 1]) ?? 0 }
            pet.kick(target)
        } catch {
            print("KICK failed: \(error)")
            return
        }
        let start = CACurrentMediaTime()
        var frame = 0, wasFlying = false
        if CommandLine.arguments.contains("--twice") {
            while pet.isKicking || !pet.isWindowFlying { try? await Task.sleep(for: .seconds(0.05)) }
            if let second = try? await KickableWindow.frontmost(on: screen), second.appName == "kicktarget" {
                print("KICK second window at \(second.frame) while the first lies broken")
                pet.kick(second)
            }
        }
        while CACurrentMediaTime() - start < 18 {
            try? await Task.sleep(for: .seconds(0.02))
            if pet.isKicking || pet.isWindowFlying {
                wasFlying = true
                if !FrameLog.shared.isOn { save(String(format: "kick-%03d", frame), window: window, folder: folder) }
                frame += 1
            } else if wasFlying {
                break
            }
        }
        try? await Task.sleep(for: .seconds(0.5))
        if FrameLog.shared.isOn { print("TIMING \(FrameLog.shared.report())") }
        print(String(format: "KICK sole was %.1f points from the mark, all done after %.1fs", pet.lastKickMiss ?? -1, CACurrentMediaTime() - start))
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
