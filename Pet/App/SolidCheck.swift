#if DEBUG
import AppKit
import SceneKit

/// Development aid: plays every clip there is on a character, corrected as on the desktop, and looks at the real skin for arms and legs
/// that go into the body.
///
///     Pet --solid [--figure ninja] [--table <file.csv>] [--raw]
///
/// The table has a line for every clip: for how much of the time something overlaps and how deep it gets, as animated and as drawn, what
/// it is, and the hardest jolt of a wrist, elbow, knee or ankle in g. `--raw` leaves the correction out.
final class SolidCheck: NSObject, SCNSceneRendererDelegate {
    private var solid: PetSolid?
    private var players: [SCNAnimationPlayer] = []
    private var clipTime = 0.0
    private var corrects = false
    /// Nil where nobody stands on anything.
    private var floor: Float? = 0
    private var isHolding = false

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
        solid?.apply(scale: 1, isHolding: isHolding, floor: floor, keepsFeet: false, deltaTime: 1 / 60)
    }

    private nonisolated struct Found: Sendable { var moments = 0, over = 0, far = 0; var worst: Float = 0; var what = ""; var at = 0.0 }

    /// Looks at the skin in all these poses, on all cores.
    private static func look(_ poses: [(pose: Pose, time: Double, grips: (Float, Float))], _ skin: SkinCheck.Skin, _ rig: Rig) async -> Found {
        await withTaskGroup(of: Found.self) { group in
            for part in stride(from: 0, to: poses.count, by: 24) {
                let some = Array(poses[part..<min(part + 24, poses.count)])
                group.addTask {
                    var found = Found()
                    for (pose, time, grips) in some {
                        let own = SkinCheck.own(SkinCheck.Moment(skin, skin.model.shown(Body(rig, pose), grips: grips))), most = own.max { $0.value < $1.value }
                        found.moments += 1
                        // An upper arm lies against the chest, and flesh gives way there.
                        if own.contains(where: { $0.value > ($0.key == "own upper arm in trunk" ? 2.5 : 1) }) { found.over += 1 }
                        if let most, most.value > 3 { found.far += 1 }
                        if let most, most.value > found.worst { (found.worst, found.what, found.at) = (most.value, most.key, time) }
                    }
                    return found
                }
            }
            return await group.reduce(into: Found()) { all, one in
                all.moments += one.moments; all.over += one.over; all.far += one.far
                if one.worst > all.worst { (all.worst, all.what, all.at) = (one.worst, one.what, one.at) }
            }
        }
    }

    static func run(_ figures: [Figure], table: String?) async {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory),
              let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return }
        let clips = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" && $0.lastPathComponent != "character.dae" }.map {
            String($0.path.dropFirst(assets.path.count + 1))
        }.sorted()
        var lines = "figure,clip,shareBefore,worstBefore,shareAfter,worstAfter,what,at,joltBefore,joltAfter\n"
        for figure in figures {
            let check = SolidCheck()
            var total = [Found(), Found()], frames = 0, time = 0.0, jolts: [(Float, String)] = [], deepest: [(Float, String)] = []
            guard let scene = SCNScene(named: PetConfig.characterModel) else { return }
            scene.rootNode.enumerateChildNodes { node, _ in node.removeAllAnimations() }
            guard let first = scene.rootNode.childNodes(passingTest: { node, _ in node.skinner != nil }).first else { return }
            let cast = Cast(first: first)
            if figure.hasOwnBody { guard let body = FigureBody(figure), cast.add(body, as: figure, material: SCNMaterial()) else { continue } }
            cast.show(figure)
            guard let solid = PetSolid(figure, skeleton: scene.rootNode), let rig = MotionLoader.rig(for: figure), let skin = SkinCheck.Skin(figure, rig: rig) else { print("SOLID cannot read \(figure.id)"); continue }
            check.solid = solid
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
                solid.reset()
                check.isHolding = clip.hasPrefix("climbing/")
                check.floor = ["climbing/", "falling/", "wall-sit/"].contains { clip.hasPrefix($0) } ? nil : 0
                // The correction needs every frame to settle the way it does on screen.
                let count = min(Int(length * 60), 600)
                var found = [Found(), Found()], jolt = [Float(0), Float(0)], where_ = ["", ""]
                for pass in 0..<2 {
                    // The first pass only looks at the joints as they are animated.
                    check.corrects = pass == 1 && !CommandLine.arguments.contains("--raw")
                    var track: [[simd_float3]] = [], poses: [(pose: Pose, time: Double, grips: (Float, Float))] = []
                    for frame in 0..<count {
                        check.clipTime = Double(frame) / 60
                        clock += 1.0 / 60
                        let began = CACurrentMediaTime()
                        renderer.update(atTime: clock)
                        if pass == 1 { time += CACurrentMediaTime() - began }
                        if frame % 12 == 6, let pose = solid.pose(scale: 1) { poses.append((pose, check.clipTime, (solid.grip(0), solid.grip(1)))) }
                        track.append(joints.map { $0.presentation.simdWorldPosition })
                        if track.count > 3 { track.removeFirst() }
                        if track.count == 3, frame > 5 {
                            for j in joints.indices {
                                let hard = simd_length(track[2][j] - 2 * track[1][j] + track[0][j]) * 3600 / 981
                                if hard > jolt[pass] { jolt[pass] = hard; where_[pass] = "\((joints[j].name ?? "").replacingOccurrences(of: "mixamorig_", with: "")) at \(String(format: "%.2f", check.clipTime)) s" }
                            }
                        }
                    }
                    found[pass] = await look(poses, skin, rig)
                    total[pass].moments += found[pass].moments; total[pass].over += found[pass].over; total[pass].far += found[pass].far; total[pass].worst = max(total[pass].worst, found[pass].worst)
                }
                frames += count
                jolts.append((jolt[1] - jolt[0], "\(clip) \(String(format: "%.0f g instead of %.0f", jolt[1], jolt[0])), \(where_[1])"))
                deepest.append((found[1].worst, "\(clip) at \(String(format: "%.1f", found[1].at)) s, \(found[1].what)"))
                func share(_ one: Found) -> Double { Double(one.over) / Double(max(one.moments, 1)) }
                lines += "\(figure.id),\(clip.replacingOccurrences(of: ",", with: " ")),"
                    + String(format: "%.3f,%.1f,%.3f,%.1f,%@,%.2f,%.1f,%.1f\n", share(found[0]), found[0].worst, share(found[1]), found[1].worst, found[1].what as NSString, found[1].at, jolt[0], jolt[1])
                func strip(_ node: SCNNode) {
                    for key in node.animationKeys where key.hasPrefix("check") { node.removeAnimation(forKey: key) }
                    node.childNodes.forEach(strip)
                }
                strip(scene.rootNode)
                try? await Task.sleep(for: .milliseconds(1))
            }
            func text(_ one: Found) -> String { String(format: "%.1f%% of the time, more than 3 cm for %.1f%%, and %.1f cm at worst", 100 * Double(one.over) / Double(max(one.moments, 1)), 100 * Double(one.far) / Double(max(one.moments, 1)), one.worst) }
            print("SOLID \(figure.id): \(clips.count) clips, \(frames) frames. Something is in the body \(text(total[0])) as animated, \(text(total[1])) as drawn. \(String(format: "%.2f", 1000 * time / Double(max(frames, 1)))) ms a frame")
            for (depth, what) in deepest.sorted(by: { $0.0 > $1.0 }).prefix(4) { print(String(format: "SOLID    %.1f cm in ", depth) + what) }
            for (_, what) in jolts.sorted(by: { $0.0 > $1.0 }).prefix(3) { print("SOLID    jolt in " + what) }
        }
        if let table { try? lines.write(toFile: table, atomically: true, encoding: .utf8) }
    }
}
#endif
