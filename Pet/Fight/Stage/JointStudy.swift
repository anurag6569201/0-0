#if DEBUG
import Foundation
import simd

/// Development aid: collects what every joint does and how often, to compare it with what human joints can do.
///
///     Pet --fightlab joints --into <folder> [--only fights]
final class JointStudy {
    private let anatomy: Anatomy
    private var values: [String: [(Float, String)]] = [:]
    private var strains: [String: [(Float, String)]] = [:]
    /// How often an upper arm and a thigh point in each direction, in steps of ten degrees.
    private var ways: [String: [Int: Int]] = [:]

    init(_ anatomy: Anatomy) { self.anatomy = anatomy }

    private static let names: [(Bone, [String])] = [
        (.spine, ["forward", "left", "turn"]), (.spine1, ["forward", "left", "turn"]), (.spine2, ["forward", "left", "turn"]), (.neck, ["forward", "left", "turn"]), (.head, ["forward", "left", "turn"]),
        (.leftShoulder, ["forward", "up", "twist"]), (.leftForeArm, ["bend", "aside", "twist"]), (.leftHand, ["bend", "aside", "twist"]), (.leftLeg, ["bend", "aside", "twist"]),
        (.leftFoot, ["up", "inwards", "outwards"]), (.leftToe, ["up", "inwards", "outwards"]),
    ]

    func add(_ pose: Pose, _ what: String) {
        func put(_ name: String, _ value: Float) { values[name, default: []].append((value * 180 / .pi, what)) }
        for (bone, names) in Self.names {
            var both: [(Bone, Float)] = [(bone, Float(1))]
            if bone != bone.opposite { both.append((bone.opposite, Float(-1))) }
            for (bone, sign) in both {
                let angles = anatomy.angles(of: bone, anatomy.turn(of: bone, pose)), title = bone.name.replacingOccurrences(of: "Left", with: "").replacingOccurrences(of: "Right", with: "")
                for (n, name) in names.enumerated() {
                    // A twist about the arm goes the other way on the right.
                    let isTwist = name == "twist" && !title.hasPrefix("Leg")
                    put("\(title) \(name)", angles[n] * (isTwist ? sign : 1))
                }
            }
        }
        let back = [Bone.spine, .spine1, .spine2].reduce(simd_quatf.still) { $0 * anatomy.turn(of: $1, pose) }, neck = anatomy.turn(of: .neck, pose) * anatomy.turn(of: .head, pose)
        for (title, turn) in [("whole back", back), ("whole neck", neck)] { let all = anatomy.angles(of: .spine, turn); for (n, name) in ["forward", "left", "turn"].enumerated() { put("\(title) \(name)", all[n]) } }
        for side in Side.allCases {
            let arm = anatomy.direction(of: side.arm, anatomy.armInChest(side, pose)), own = anatomy.direction(of: side.arm, anatomy.turn(of: side.arm, pose)), leg = anatomy.direction(of: side.upLeg, anatomy.turn(of: side.upLeg, pose))
            put("upper arm twist", own.twist)
            put("upper arm twist in chest", arm.twist)
            put("thigh twist", leg.twist)
            put("thigh flexion", atan2(leg.way.z, -leg.way.y))
            put("thigh outwards", asin(min(max(leg.way.x, -1), 1)))
            let fore = anatomy.angles(of: side.foreArm, anatomy.turn(of: side.foreArm, pose)).z + anatomy.angles(of: side.hand, anatomy.turn(of: side.hand, pose)).z
            put("forearm and hand twist", fore * side.sign)
            for (name, way) in [("arm", arm.way), ("leg", leg.way)] {
                let round = Int((atan2(way.z, way.x) * 18 / .pi).rounded(.down)), high = Int((asin(min(max(way.y, -1), 1)) * 18 / .pi).rounded(.down))
                ways[name, default: [:]][(high + 9) * 36 + round + 18, default: 0] += 1
            }
        }
    }

    func recordings(_ only: [String]) {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory), let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return }
        let paths = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" && $0.lastPathComponent != "character.dae" }.map { String($0.path.dropFirst(assets.path.count + 1)) }
            .filter { path in only.isEmpty || only.contains { path.contains($0) } }.sorted()
        var frames = 0
        for path in paths {
            guard let clip = MotionLoader.clip(path) else { continue }
            for (n, frame) in clip.frames.enumerated() { add(frame, "\(path) \(String(format: "%.1f", Float(n) / MotionClip.rate)) s"); frames += 1 }
        }
        print("JOINT \(paths.count) recordings, \(frames) moments")
    }

    /// Puts every recording through the limits, for every body, and measures what that changes.
    static func limits(_ anatomy: Anatomy, _ everyone: [FighterKit], _ only: [String]) {
        guard let assets = Bundle.main.resourceURL?.appendingPathComponent(PetConfig.assetsDirectory), let files = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return }
        let paths = files.compactMap { $0 as? URL }.filter { $0.pathExtension == "dae" && $0.lastPathComponent != "character.dae" }.map { String($0.path.dropFirst(assets.path.count + 1)) }
            .filter { path in only.isEmpty || only.contains { path.contains($0) } }.sorted()
        var strains: [Float] = [], again: [Float] = [], moved: [String: [(Float, String)]] = [:], jolts: [(Float, Float, String)] = [], rows: [(Float, String)] = [], kinds: [String: [Float]] = [:], rests: [String: [Float]] = [:]
        for path in paths {
            guard let clip = MotionLoader.clip(path) else { continue }
            var before: [Body] = [], after: [Body] = [], over = 0, which: [String: Int] = [:]
            let rig = everyone[0].rig
            for (n, frame) in clip.frames.enumerated() {
                var pose = frame
                let found = anatomy.settle(&pose), strain = found.worst
                strains.append(strain)
                if strain > 1 { over += 1 }
                var twice = pose
                let left = anatomy.settle(&twice)
                again.append(left.worst)
                for (name, value) in found.all { kinds[name, default: []].append(value); if value > 1 { which[name, default: 0] += 1 } }
                for (name, value) in left.all { rests[name, default: []].append(value) }
                let one = Body(rig, frame), two = Body(rig, pose), when = "\(path) \(String(format: "%.1f", Float(n) / MotionClip.rate)) s"
                before.append(one); after.append(two)
                for (name, bones) in [("hands", [Bone.leftHand, .rightHand]), ("feet", [.leftFoot, .rightFoot]), ("elbows", [.leftForeArm, .rightForeArm]), ("knees", [.leftLeg, .rightLeg]), ("head", [.head])] {
                    for bone in bones { moved[name, default: []].append((simd_distance(one.place(bone), two.place(bone)), when)) }
                }
            }
            rows.append((Float(over) / Float(clip.frames.count), path + "  " + which.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \($0.value * 100 / clip.frames.count)%" }.joined(separator: ", ")))
            // How hard the joints are jerked, before and after.
            for bone in [Bone.leftHand, .rightHand, .leftForeArm, .rightForeArm, .leftFoot, .rightFoot, .leftLeg, .rightLeg, .head] {
                func jolt(_ all: [Body]) -> (Float, Int) {
                    var most: (Float, Int) = (0, 0)
                    for n in 2..<max(all.count, 2) { let j = simd_length(all[n].place(bone) - 2 * all[n - 1].place(bone) + all[n - 2].place(bone)); if j > most.0 { most = (j, n) } }
                    return most
                }
                let a = jolt(before), b = jolt(after)
                jolts.append((b.0 - a.0, b.0, "\(bone) in \(path) at \(String(format: "%.1f", Float(b.1) / MotionClip.rate)) s, was \(Int(a.0)) cm"))
            }
        }
        let n = Float(max(strains.count, 1))
        print(String(format: "HUMAN %d recordings, %d moments: %.1f%% beyond what a joint can do, %.1f%% by more than a quarter. Afterwards %.1f%%", paths.count, strains.count, 100 * Float(strains.filter { $0 > 1 }.count) / n, 100 * Float(strains.filter { $0 > 1.25 }.count) / n, 100 * Float(again.filter { $0 > 1.03 }.count) / n))
        for (name, all) in kinds.sorted(by: { a, b in a.value.filter { $0 > 1 }.count > b.value.filter { $0 > 1 }.count }) {
            let sorted = all.sorted(), rest = rests[name]!.sorted()
            func at(_ x: [Float], _ share: Double) -> Float { x[min(Int(Double(x.count) * share), x.count - 1)] }
            print(String(format: "HUMAN %-14@ beyond it %5.1f%% of the time, usually %.2f, %.2f in one of ten, %.2f in one of a hundred. Afterwards %.1f%%, %.2f at most", name as NSString, 100 * Float(all.filter { $0 > 1 }.count) / n, at(sorted, 0.5), at(sorted, 0.9), at(sorted, 0.99),
                         100 * Float(rest.filter { $0 > 1.02 }.count) / n, rest.last!))
        }
        for (name, all) in moved.sorted(by: { $0.key < $1.key }) {
            let sorted = all.sorted { $0.0 < $1.0 }
            func at(_ share: Double) -> Float { sorted[min(Int(Double(sorted.count) * share), sorted.count - 1)].0 }
            print(String(format: "HUMAN %-7@ move by %.1f cm typically, %.1f in one of ten, %.1f in one of a hundred, %.1f at most in %@", name as NSString, at(0.5), at(0.9), at(0.99), sorted.last!.0, sorted.last!.1))
        }
        for (more, now, what) in jolts.sorted(by: { $0.0 > $1.0 }).prefix(8) { print(String(format: "HUMAN harder jolt by %.1f to %.1f cm a frame twice: %@", more, now, what)) }
        for (share, path) in rows.sorted(by: { $0.0 > $1.0 }).prefix(60) { print(String(format: "HUMAN %3.0f%% of %@", 100 * share, path)) }
    }

    func fights(_ everyone: [FighterKit]) async {
        var moments = 0
        for a in everyone.indices { for b in everyone.indices {
            let poses = await RoomyThread.result { () -> [(Pose, String)] in
                var all: [(Pose, String)] = [], match = Match([everyone[a], everyone[b]], loadouts: [FightCheck.loadout(a + b), FightCheck.loadout(a * 3 + b + 4)], rules: Match.Rules(wins: 1, width: 615))
                var one = Brain(.hard, seed: UInt64(a * 10 + b + 1)), two = Brain(.hard, seed: UInt64(a * 10 + b + 71))
                for _ in 0..<2400 {
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    guard match.phase == .fighting || match.ticks < 200 else { break }
                    for fighter in match.fighters { all.append((fighter.pose, "\(fighter.kit.figure.id): \(fighter.summary)")) }
                }
                return all
            }
            for (pose, what) in poses {
                add(pose, what)
                moments += 1
                var human = pose
                for (name, value) in anatomy.settle(&human).all { strains[name, default: []].append((value, what)) }
            }
        } }
        for (name, all) in strains.sorted(by: { a, b in a.value.filter { $0.0 > 1.03 }.count > b.value.filter { $0.0 > 1.03 }.count }) {
            let worst = all.max { $0.0 < $1.0 }!
            print(String(format: "HUMAN %-14@ beyond it %5.1f%% of the time, %.2f at most: %@", name as NSString, 100 * Float(all.filter { $0.0 > 1.03 }.count) / Float(moments), worst.0, worst.1))
        }
        print("JOINT \(moments) moments of \(everyone.count * everyone.count) fights")
    }

    func report(into folder: URL) {
        for name in values.keys.sorted() {
            let all = values[name]!.sorted { $0.0 < $1.0 }, n = all.count
            func at(_ share: Double) -> Float { all[min(Int(Double(n) * share), n - 1)].0 }
            print(String(format: "JOINT %-26@ least %5.0f | 0.1%% %5.0f | 1%% %5.0f | middle %5.0f | 99%% %5.0f | 99.9%% %5.0f | most %5.0f   least in %@, most in %@", name as NSString, all[0].0, at(0.001), at(0.01), at(0.5), at(0.99), at(0.999), all[n - 1].0, all[0].1, all[n - 1].1))
        }
        // Rows from straight up to straight down, columns from behind over the outside to the front and across.
        for (name, found) in ways.sorted(by: { $0.key < $1.key }) {
            print("JOINT where the \(name) points: columns -180 to 170, 0 is outwards and 90 ahead")
            for high in (0..<18).reversed() {
                print("JOINT " + String(format: "%4d ", (high - 9) * 10) + (0..<36).map { found[high * 36 + $0] ?? 0 }.map { $0 == 0 ? "." : $0 < 10 ? "-" : $0 < 100 ? "o" : "#" }.joined())
            }
        }
    }
}
#endif
