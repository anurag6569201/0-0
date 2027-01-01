#if DEBUG
import AppKit
import SceneKit
import simd

/// Development aid: tries out one part of the movement at a time and draws the result as a row of pictures.
///
///     Pet --lab plan|... --into <folder> [--figure ninja]
enum MotionLab {
    static func run(_ name: String, into folder: URL, figure: Figure) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let body = FighterFigure(figure, outfit: figure.outfits[0]) else { print("LAB no character"); return }
        let studio = SheetStudio()
        studio.scene.rootNode.addChildNode(body.root)
        func picture(_ pose: Pose, angle: Float = 0, at x: Float = 0) -> CGImage? {
            body.show(pose, at: simd_float3(x, 0, 0), facing: 1, pointsPerCentimetre: 1)
            return studio.picture(around: simd_float3(x, 0, 0), angle: angle)
        }
        switch name {
        case "plan":
            // Poses from recordings, next to what is left of them after being written down as a plan.
            var pictures: [(CGImage?, String)] = []
            for (file, time) in [("kick/flying-kick.dae", Float(1.45)), ("dance/Free Test Pack/back flip to uppercut.dae", 0), ("dance/Free Test Pack/back flip to uppercut.dae", 3.9), ("kick/roundhouse-kick.dae", 0)] {
                guard let clip = MotionLoader.clip(file) else { continue }
                var pose = clip.pose(at: time)
                pose.hips.x = 0
                pose.hips.z = 0
                let plan = BodyPlan(pose, rig: body.rig)
                print("PLAN \(file) \(time)\n  hips \(plan.hips) pelvis \(plan.pelvis) chest \(plan.chest) head \(plan.head)\n  L \(plan.left)\n  R \(plan.right)\n  Lf \(plan.leftFoot)\n  Rf \(plan.rightFoot)")
                let again = plan.pose(body.rig)
                for angle in [Float(0), .pi / 2] {
                    pictures.append((picture(pose, angle: angle), "recorded"))
                    pictures.append((picture(again, angle: angle), "planned"))
                }
            }
            SheetStudio.sheet(pictures, title: "plan", columns: 4)?.write(to: folder.appendingPathComponent("plan.png"))
        case "stances":
            // Everyone as they stand, ducked and guarding, from the side and from the front.
            for figure in Figure.all {
                guard let one = FighterFigure(figure, outfit: figure.outfits[0]) else { continue }
                body.root.isHidden = true
                studio.scene.rootNode.addChildNode(one.root)
                let plan = Stance.of(figure).plan(at: 0)
                var pictures: [(CGImage?, String)] = []
                for (title, plan, angle) in [
                    ("stance", plan, Float(0)), ("", plan, .pi / 2), ("guard", Stance.guarding(plan, 1, crouch: 0), 0), ("", Stance.guarding(plan, 1, crouch: 0), .pi / 2),
                    ("ducked", Stance.crouched(plan, 1), 0), ("low guard", Stance.guarding(Stance.crouched(plan, 1), 1, crouch: 1), 0), ("mirrored", plan, 0)
                ] {
                    let isMirrored = title == "mirrored"
                    one.show(plan.pose(one.rig), at: .zero, facing: isMirrored ? -1 : 1, pointsPerCentimetre: 1)
                    pictures.append((studio.picture(around: .zero, angle: angle), title))
                }
                SheetStudio.sheet(pictures, title: figure.name, columns: 7)?.write(to: folder.appendingPathComponent("stance-\(figure.id).png"))
                one.root.removeFromParentNode()
            }
        case "blows":
            for (name, gesture) in [("jab", Gesture.jab), ("cross", .cross), ("hook", .hook), ("uppercut", .uppercut), ("body", .bodyBlow), ("elbow", .elbow), ("lowkick", .lowKick), ("knee", .knee), ("backfist", .backfist), ("swipe", .swipe), ("swipeback", .swipeBack), ("slam", .slam), ("palm", .palm)] {
                var pictures: [(CGImage?, String)] = []
                let times = [0, 0.3, 0.6, 0.85, 1].map { $0 * gesture.moment } + [0.35, 0.7].map { gesture.moment + (gesture.length - gesture.moment) * Float($0) }
                for angle in [Float(0), 0.9] {
                    for time in times {
                        pictures.append((picture(gesture.applied(to: Stance.of(figure).plan(at: 0), at: time).pose(body.rig), angle: angle), String(format: "%.2f", time)))
                    }
                }
                SheetStudio.sheet(pictures, title: name, columns: 7)?.write(to: folder.appendingPathComponent("blow-\(name).png"))
            }
        case "kicks":
            // When each foot is furthest forward, how far that is from the hips, and how high.
            let files = ["bencao", "pontera", "chapa 2", "martelo 2", "martelo 3", "meia lua de frente", "armada", "queshada 1", "queshada 2", "rasteira 1", "rasteira 2",
                         "meia lua de compasso", "chapa giratoria 2", "chapaeu de couro", "martelo do chau", "troca 1"].map { "dance/Capoeira Pack/\($0).dae" }
                + ["kick/roundhouse-kick.dae", "kick/flying-kick.dae"]
            for file in files {
                guard let clip = MotionLoader.clip(file) else { continue }
                var line = "KICK \(file.components(separatedBy: "/").last!.dropLast(4))"
                for side in Side.allCases {
                    var best: (far: Float, time: Float, high: Float, side: Float, pace: Float) = (0, 0, 0, 0, 0), last = simd_float3.zero
                    var down: [String] = [], wasDown = true
                    for step in 0...Int(clip.duration * 60) {
                        let time = Float(step) / 60, pose = clip.pose(at: time), at = Body(body.rig, pose), sole = (at.place(side.foot) + at.place(side.toe)) / 2, far = sole.z - pose.hips.z
                        if far > best.far { best = (far, time, sole.y, sole.x - pose.hips.x, simd_length(sole - last) * 60) }
                        last = sole
                        let isDown = min(at.place(body.rig.soles[side.rawValue * 2]).y, at.place(body.rig.soles[side.rawValue * 2 + 1]).y) < 2.5
                        if isDown != wasDown { down.append(String(format: isDown ? "down %.2f" : "up %.2f", time)); wasDown = isDown }
                    }
                    line += String(format: "\n   %@ %.2f s: %.0f cm ahead, %.0f high, %.0f aside, %.0f cm/s, travelled %.0f, hips %.0f  [", side == .left ? "L" : "R", best.time, best.far, best.high, best.side,
                                   best.pace, clip.pose(at: best.time).hips.z - clip.frames[0].hips.z, clip.pose(at: best.time).hips.y) + down.joined(separator: " ") + "]"
                }
                print(line)
            }
        default:
            print("LAB knows no \(name)")
        }
        print("LAB done")
    }
}
#endif
