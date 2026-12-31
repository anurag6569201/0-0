#if DEBUG
import AppKit
import SceneKit

/// Development aid: plays every clip there is on a character and reports how deep arms and legs go into the body.
///
///     Pet --solid [--figure ninja] [--table <file.csv>]
///
/// The table has a line for every clip: the share of the time something overlaps and how deep it gets, as animated and
/// as drawn, the moment of the worst overlap, and the hardest jolt of a wrist, elbow, knee or ankle in g.
final class SolidCheck: NSObject, SCNSceneRendererDelegate {
    private var solid: SolidBody?
    private let floor: Float = 0
    private var players: [SCNAnimationPlayer] = []
    private var clipTime = 0.0
    private var corrects = false

    // SceneKit only takes a new time for a clip straight away from in here.
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        for player in players {
            player.animation.timeOffset = clipTime
            player.speed = 0
            player.blendFactor = 1
            player.play()
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, didApplyAnimationsAtTime time: TimeInterval) {
        guard corrects else { return }
        solid?.apply(scale: 1, isHolding: false, floor: floor, keepsFeet: false, deltaTime: 1 / 60)
    }

    static func run(_ figures: [Figure], table: String?) async {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory),
              let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return }
        let clips = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" && $0.lastPathComponent != "character.dae" }.map {
            String($0.path.dropFirst(assets.path.count + 1))
        }.sorted()
        let settings = CommandLine.arguments
        if let i = settings.firstIndex(of: "--stiffness") { SolidBody.stiffness = Float(settings[i + 1]) ?? 95 }
        if let i = settings.firstIndex(of: "--easing") { SolidBody.easing = Float(settings[i + 1]) ?? 95 }
        if let i = settings.firstIndex(of: "--rounds") { SolidBody.rounds = Int(settings[i + 1]) ?? 10 }
        var lines = "figure,clip,shareBefore,worstBefore,shareAfter,worstAfter,at,body,leg,arm,legs,joltBefore,joltAfter\n"
        for figure in figures {
            let check = SolidCheck()
            var total = (frames: 0, before: 0, after: 0, deepBefore: Float(0), deepAfter: Float(0), time: 0.0)
            guard let scene = SCNScene(named: PetConfig.characterModel) else { return }
            scene.rootNode.enumerateChildNodes { node, _ in node.removeAllAnimations() }
            guard let first = scene.rootNode.childNodes(passingTest: { node, _ in node.skinner != nil }).first else { return }
            let cast = Cast(first: first)
            if figure.hasOwnBody { guard let body = FigureBody(figure), cast.add(body, as: figure, material: SCNMaterial()) else { continue } }
            cast.show(figure)
            check.solid = cast.solid(figure)
            check.solid?.measures = true
            let joints = ["LeftForeArm", "LeftHand", "RightForeArm", "RightHand", "LeftLeg", "LeftFoot", "RightLeg", "RightFoot"].compactMap {
                scene.rootNode.childNode(withName: "mixamorig_\($0)", recursively: true)
            }
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
            renderer.scene = scene
            renderer.delegate = check
            var clock = CACurrentMediaTime()
            for clip in clips {
                let players = AnimationHelper.loadMixerPlayers(from: clip, to: scene.rootNode, slotKeyPrefix: "check")
                guard let length = players.map(\.animation.duration).max(), length > 0.05 else { continue }
                check.players = players
                SCNTransaction.flush()
                check.solid?.reset()
                // Long clips are sampled in full: the solver needs every frame to settle the way it does on screen.
                let count = min(Int(length * 60), 1200)
                var shares = (0, 0), worst = (Float(0), Float(0)), at = 0.0, kinds = SolidBody.Depths(), jolts = (Float(0), Float(0))
                for pass in 0..<2 {
                    // The first pass only looks at the joints as they are animated.
                    check.corrects = pass == 1
                    var track: [[simd_float3]] = []
                    for frame in 0..<count {
                                                check.clipTime = Double(frame) / 60
                        clock += 1.0 / 60
                        let began = CACurrentMediaTime()
                        renderer.update(atTime: clock)
                        if pass == 1 { total.time += CACurrentMediaTime() - began }
                        track.append(joints.map { $0.presentation.simdWorldPosition })
                        if track.count > 3 { track.removeFirst() }
                        if track.count == 3, frame > 5 {
                            for j in joints.indices {
                                let jolt = simd_length(track[2][j] - 2 * track[1][j] + track[0][j]) * 3600 / 981
                                if pass == 0 { jolts.0 = max(jolts.0, jolt) } else { jolts.1 = max(jolts.1, jolt) }
                            }
                        }
                        guard pass == 1, let solid = check.solid else { continue }
                        if solid.before.worst > 1 { shares.0 += 1 }
                        if solid.after.worst > 1 { shares.1 += 1 }
                        worst.0 = max(worst.0, solid.before.worst)
                        if solid.after.worst > worst.1 { worst.1 = solid.after.worst; at = Double(frame) / 60; kinds = solid.after }
                    }
                }
                total.frames += count; total.before += shares.0; total.after += shares.1
                total.deepBefore = max(total.deepBefore, worst.0); total.deepAfter = max(total.deepAfter, worst.1)
                lines += "\(figure.id),\(clip.replacingOccurrences(of: ",", with: " ")),"
                    + String(format: "%.3f,%.1f,%.3f,%.1f,%.2f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f\n",
                             Double(shares.0) / Double(count), worst.0, Double(shares.1) / Double(count), worst.1, at,
                             kinds.armInBody, kinds.armInLeg, kinds.armInArm, kinds.legInLeg, jolts.0, jolts.1)
                func strip(_ node: SCNNode) {
                    for key in node.animationKeys where key.hasPrefix("check") { node.removeAnimation(forKey: key) }
                    node.childNodes.forEach(strip)
                }
                strip(scene.rootNode)
                try? await Task.sleep(for: .milliseconds(1))
            }
            print(String(format: "SOLID %@: %d clips, %d frames. Overlap over 1 cm %.1f%% of the time and %.1f cm at worst as animated, %.1f%% and %.1f cm as drawn. %.2f ms a frame",
                         figure.id, clips.count, total.frames, 100 * Double(total.before) / Double(max(total.frames, 1)), total.deepBefore,
                         100 * Double(total.after) / Double(max(total.frames, 1)), total.deepAfter, 1000 * total.time / Double(max(total.frames, 1))))
        }
        if let table { try? lines.write(toFile: table, atomically: true, encoding: .utf8) }
    }
}
#endif
