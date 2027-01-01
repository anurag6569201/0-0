#if DEBUG
import AppKit
import simd

/// Development aid: whether skin goes through skin. It knows nothing about the simplified shapes the game works with. It takes the real
/// mesh of a body in a pose and asks of thousands of its points whether they are inside another part, and how deep.
///
///     Pet --fightlab skin [--only 12]
nonisolated enum SkinCheck {
    /// Parts that are looked at separately.
    enum Part: Int, CaseIterable, Sendable {
        case trunk, head, upperArmL, lowerArmL, upperArmR, lowerArmR, thighL, shinL, thighR, shinR

        init(_ bone: Bone) {
            self = switch bone {
            case .hips, .spine, .spine1, .spine2, .neck, .leftShoulder, .rightShoulder: .trunk
            case .head: .head
            case .leftArm: .upperArmL
            case .leftForeArm, .leftHand: .lowerArmL
            case .rightArm: .upperArmR
            case .rightForeArm, .rightHand: .lowerArmR
            case .leftUpLeg: .thighL
            case .leftLeg, .leftFoot, .leftToe: .shinL
            case .rightUpLeg: .thighR
            case .rightLeg, .rightFoot, .rightToe: .shinR
            }
        }
        var name: String { ["trunk", "head", "upper arm", "forearm", "upper arm", "forearm", "thigh", "shin", "thigh", "shin"][rawValue] }
        var isLeft: Bool { [.upperArmL, .lowerArmL, .thighL, .shinL].contains(self) }
    }

    /// What does not change about a skin: which faces lie together.
    struct Skin: Sendable {
        let model: SkinModel
        fileprivate struct Patch: Sendable { let part: Part; let faces: Range<Int> }
        fileprivate let order: [SIMD3<Int32>]
        fileprivate let patches: [Patch]
        /// Points that are asked about, by part, without those next to where the part joins the next one.
        let probes: [[Int32]]

        init?(_ figure: Figure, rig: Rig) {
            guard let model = SkinModel(figure) else { return nil }
            self.model = model
            let owners = model.owners.map(Part.init), points = model.points
            var groups: [[SIMD3<Int32>]] = Array(repeating: [], count: Part.allCases.count)
            for face in model.faces where !(model.isLoose[Int(face.x)] || model.isLoose[Int(face.y)] || model.isLoose[Int(face.z)]) {
                let a = owners[Int(face.x)], b = owners[Int(face.y)], c = owners[Int(face.z)]
                groups[(b == c ? b : a).rawValue].append(face)
            }
            var order: [SIMD3<Int32>] = [], patches: [Patch] = []
            func cut(_ faces: [SIMD3<Int32>], _ part: Part) {
                guard faces.count > 40 else {
                    if !faces.isEmpty { patches.append(Patch(part: part, faces: order.count..<(order.count + faces.count))); order += faces }
                    return
                }
                // Halves it along its longest side.
                let middles = faces.map { (points[Int($0.x)] + points[Int($0.y)] + points[Int($0.z)]) / 3 }
                let low = middles.reduce(middles[0]) { simd_min($0, $1) }, high = middles.reduce(middles[0]) { simd_max($0, $1) }, size = high - low
                let axis = size.x > size.y && size.x > size.z ? 0 : size.y > size.z ? 1 : 2, sorted = zip(faces, middles).sorted { $0.1[axis] < $1.1[axis] }.map(\.0)
                cut(Array(sorted[..<(sorted.count / 2)]), part)
                cut(Array(sorted[(sorted.count / 2)...]), part)
            }
            for part in Part.allCases { cut(groups[part.rawValue], part) }
            (self.order, self.patches) = (order, patches)
            var probes: [[Int32]] = Array(repeating: [], count: Part.allCases.count)
            for n in points.indices where !model.isLoose[n] {
                let part = owners[n]
                // The near half of an upper arm and a thigh always touches what it grows out of.
                if part == .upperArmL || part == .upperArmR || part == .thighL || part == .thighR {
                    let bone = model.owners[n], next: Bone = switch part { case .upperArmL: .leftForeArm; case .upperArmR: .rightForeArm; case .thighL: .leftLeg; default: .rightLeg }
                    let a = rig.places[bone.rawValue], way = rig.places[next.rawValue] - a
                    if simd_dot(points[n] - a, way) / simd_length_squared(way) < 0.45 { continue }
                }
                probes[part.rawValue].append(Int32(n))
            }
            // About as many everywhere.
            self.probes = probes.map { all in all.count > 420 ? stride(from: 0, to: all.count, by: all.count / 420 + 1).map { all[$0] } : all }
        }
    }

    /// A skin at one moment.
    struct Moment: Sendable {
        let skin: Skin
        let points: [simd_float3]
        private var middles: [simd_float3] = []
        private var areas: [simd_float3] = []
        private var reach: [Float] = []
        private var boxes: [(low: simd_float3, high: simd_float3)]

        init(_ skin: Skin, _ points: [simd_float3]) {
            self.skin = skin
            self.points = points
            boxes = Array(repeating: (simd_float3(repeating: 1e9), simd_float3(repeating: -1e9)), count: Part.allCases.count)
            for patch in skin.patches {
                var middle = simd_float3.zero, area = simd_float3.zero, far: Float = 0
                for n in patch.faces { let f = skin.order[n]; middle += points[Int(f.x)] + points[Int(f.y)] + points[Int(f.z)] }
                middle /= Float(patch.faces.count * 3)
                var box = boxes[patch.part.rawValue]
                for n in patch.faces {
                    let f = skin.order[n], a = points[Int(f.x)], b = points[Int(f.y)], c = points[Int(f.z)]
                    area += simd_cross(b - a, c - a) / 2
                    far = max(far, simd_distance_squared(a, middle), simd_distance_squared(b, middle), simd_distance_squared(c, middle))
                    box.low = simd_min(box.low, simd_min(a, simd_min(b, c)))
                    box.high = simd_max(box.high, simd_max(a, simd_max(b, c)))
                }
                boxes[patch.part.rawValue] = box
                middles.append(middle); areas.append(area); reach.append(far.squareRoot())
            }
        }

        func isNear(_ p: simd_float3, _ parts: [Part]) -> Bool {
            parts.contains { let box = boxes[$0.rawValue]; return p.x > box.low.x && p.y > box.low.y && p.z > box.low.z && p.x < box.high.x && p.y < box.high.y && p.z < box.high.z }
        }

        /// How often the surface of some parts goes round a point: 1 inside, 0 outside, something between near an opening.
        func winding(_ p: simd_float3, _ mask: Int) -> Float {
            var sum: Float = 0
            for (n, patch) in skin.patches.enumerated() where mask & (1 << patch.part.rawValue) != 0 {
                let way = middles[n] - p, far = simd_length(way)
                if far > reach[n] * 2.3 { sum += simd_dot(areas[n], way) / (far * far * far); continue }
                for k in patch.faces {
                    let f = skin.order[k], a = points[Int(f.x)] - p, b = points[Int(f.y)] - p, c = points[Int(f.z)] - p
                    let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
                    sum += 2 * atan2(simd_dot(a, simd_cross(b, c)), la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb)
                }
            }
            return sum / (4 * .pi)
        }

        /// How far it is to the surface.
        func depth(_ p: simd_float3, _ mask: Int) -> Float {
            var best: Float = 1e9
            for (n, patch) in skin.patches.enumerated() where mask & (1 << patch.part.rawValue) != 0 && simd_distance(middles[n], p) - reach[n] < best {
                for k in patch.faces {
                    let f = skin.order[k]
                    best = min(best, Self.distance(p, points[Int(f.x)], points[Int(f.y)], points[Int(f.z)]))
                }
            }
            return best
        }

        private static func distance(_ p: simd_float3, _ a: simd_float3, _ b: simd_float3, _ c: simd_float3) -> Float {
            let ab = b - a, ac = c - a, normal = simd_cross(ab, ac), size = simd_length_squared(normal)
            if size > 1e-8 {
                let w = p - a, v = simd_dot(simd_cross(w, ac), normal) / size, u = simd_dot(simd_cross(ab, w), normal) / size
                if v >= 0, u >= 0, v + u <= 1 { return abs(simd_dot(w, normal)) / size.squareRoot() }
            }
            func edge(_ a: simd_float3, _ b: simd_float3) -> Float { let w = b - a, t = min(max(simd_dot(p - a, w) / max(simd_length_squared(w), 1e-9), 0), 1); return simd_distance(p, a + w * t) }
            return min(edge(a, b), edge(b, c), edge(c, a))
        }
    }

    static func mask(_ parts: [Part]) -> Int { parts.reduce(0) { $0 | 1 << $1.rawValue } }

    /// The deepest of some points inside some parts. Anything less than half a centimetre is skin touching skin.
    static func deepest(_ probes: some Sequence<simd_float3>, in moment: Moment, _ parts: [Part]) -> Float {
        let mask = mask(parts)
        var most: Float = 0
        for p in probes where moment.isNear(p, parts) && moment.winding(p, mask) > 0.5 { most = max(most, moment.depth(p, mask)) }
        return most
    }

    /// What goes through what in one body.
    static func own(_ m: Moment) -> [String: Float] {
        func probes(_ part: Part) -> some Sequence<simd_float3> { m.skin.probes[part.rawValue].lazy.map { m.points[Int($0)] } }
        var found: [String: Float] = [:]
        func look(_ part: Part, _ parts: [Part], _ name: String) { found[name] = max(found[name] ?? 0, deepest(probes(part), in: m, parts)) }
        for (upper, lower, other) in [(Part.upperArmL, Part.lowerArmL, [Part.upperArmR, .lowerArmR]), (.upperArmR, .lowerArmR, [.upperArmL, .lowerArmL])] {
            look(lower, [.trunk], "own forearm in trunk"); look(lower, [.head], "own forearm in head"); look(upper, [.trunk, .head], "own upper arm in trunk")
            look(lower, [.thighL, .shinL], "own forearm in leg"); look(lower, [.thighR, .shinR], "own forearm in leg"); look(lower, other, "own forearm in arm")
        }
        look(.shinL, [.thighR, .shinR], "own leg in leg"); look(.shinR, [.thighL, .shinL], "own leg in leg"); look(.thighL, [.thighR, .shinR], "own leg in leg"); look(.thighR, [.thighL, .shinL], "own leg in leg")
        for part in [Part.shinL, .shinR, .thighL, .thighR] { look(part, [.trunk, .head], "own leg in trunk") }
        return found
    }

    /// What goes through what between two bodies.
    static func between(_ a: Moment, _ b: Moment) -> [String: Float] {
        var found: [String: Float] = [:]
        let groups: [(String, [Part])] = [("trunk", [.trunk]), ("head", [.head]), ("arm", [.upperArmL, .lowerArmL]), ("arm", [.upperArmR, .lowerArmR]), ("leg", [.thighL, .shinL]), ("leg", [.thighR, .shinR])]
        for (x, y) in [(a, b), (b, a)] {
            for (name, parts) in groups { for (other, targets) in groups {
                let depth = deepest(parts.lazy.flatMap { part in x.skin.probes[part.rawValue].lazy.map { x.points[Int($0)] } }, in: y, targets)
                let key = "\([name, other].sorted().joined(separator: " in "))"
                found["the other's " + key] = max(found["the other's " + key] ?? 0, depth)
            } }
        }
        return found
    }

    /// Where the skin of a fighter is on the stage.
    static func moment(_ skin: Skin, _ picture: FighterPicture, _ rig: Rig) -> Moment {
        let pose = picture.facing > 0 ? picture.pose : rig.mirrored(picture.pose), grips = picture.facing > 0 ? picture.grips : (picture.grips.right, picture.grips.left)
        let turn = simd_quatf(angle: picture.facing * (.pi / 2 + picture.yaw), axis: .up), place = picture.place + simd_float3(0, 0, picture.depth)
        return Moment(skin, skin.model.shown(Body(rig, pose), grips: grips).map { place + turn.act($0) * rig.size })
    }

    struct Tally: Sendable {
        var moments = 0
        var depths: [String: [(Float, String)]] = [:]
        mutating func add(_ found: [String: Float], _ when: String) { for (name, depth) in found { depths[name, default: []].append((depth, when)) } }
        mutating func add(_ other: Tally) { moments += other.moments; depths.merge(other.depths) { $0 + $1 } }

        /// For how many of a hundred moments something whose name begins like this was deeper than that.
        func share(of prefix: String, over depth: Float) -> Double {
            var deep: Set<String> = []
            for (name, all) in depths where name.hasPrefix(prefix) { for one in all where one.0 > depth { deep.insert(one.1) } }
            return 100 * Double(deep.count) / Double(max(moments, 1))
        }

        func report() {
            func line(_ name: String, _ all: [(Float, String)]) {
                let sorted = all.sorted { $0.0 < $1.0 }, n = Double(max(moments, 1))
                print(String(format: "SKIN %-28@ over 1 cm %5.1f%%  over 3 cm %5.1f%%  worst hundredth %4.1f cm  worst %4.1f cm in %@", name as NSString, 100 * Double(all.filter { $0.0 > 1 }.count) / n, 100 * Double(all.filter { $0.0 > 3 }.count) / n,
                             sorted[min(Int(Double(sorted.count) * 0.99), sorted.count - 1)].0, sorted.last!.0, sorted.last!.1))
            }
            for name in depths.keys.sorted() { line(name, depths[name]!) }
            for (title, prefix) in [("ANYTHING OWN", "own"), ("ANYTHING OF THE OTHER", "the other's"), ("ANYTHING HELD", "held")] {
                var most: [String: Float] = [:]
                for (name, all) in depths where name.hasPrefix(prefix) { for (depth, when) in all { most[when] = max(most[when] ?? 0, depth) } }
                if !most.isEmpty { line(title, most.map { ($0.value, $0.key) }) }
            }
        }
    }

    /// The surface of something in a hand, as points.
    static func probes(_ thing: Thing) -> [simd_float3] {
        if case .drawing(_, let line, _) = thing.kind {
            let middle = line.reduce(.zero, +) / Float(max(line.count, 1))
            return line.map { thing.point(simd_float3($0.x - middle.x, $0.y - middle.y, 0)) }
        }
        var all: [simd_float3] = []
        for x in stride(from: Float(-13), through: 13, by: 6.5) { for y in stride(from: Float(-13), through: 13, by: 6.5) { for z in [Float(-2), 2] { all.append(thing.point(simd_float3(x, y, z))) } } }
        return all
    }

    /// `isSolid` is false to see how it would be without `SolidStage`.
    static func fights(_ everyone: [FighterKit], count: Int, isSolid: Bool = true) async -> Tally {
        let skins = everyone.compactMap { Skin($0.figure, rig: $0.rig) }
        guard skins.count == everyone.count else { print("SKIN cannot read a skin"); return Tally() }
        return await withTaskGroup(of: Tally.self) { group in
            for game in 0..<count { group.addTask(priority: .userInitiated) { await RoomyThread.result {
                let a = game % everyone.count, b = (game * 5 + 1 + game / 6) % everyone.count
                var tally = Tally(), match = Match([everyone[a], everyone[b]], loadouts: [FightCheck.loadout(game), FightCheck.loadout(game + 5)], rules: Match.Rules(wins: 1, width: 615))
                var one = Brain(.hard, seed: UInt64(game * 2 + 31)), two = Brain(.hard, seed: UInt64(game * 2 + 32))
                let stage = isSolid ? SolidStage([a, b].map { (everyone[$0].figure, everyone[$0].rig) }, anatomy: everyone[a].library.anatomy) : nil
                for tick in 0..<1500 {
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    guard match.ticks > 90 else { continue }
                    let plain = match.fighters.map(FighterPicture.init), scene = stage?.settle(plain, things: match.arena.things, deltaTime: Match.step * match.pace), pictures = scene?.pictures ?? plain
                    guard tick % 7 == 0 else { continue }
                    let moments = [moment(skins[a], pictures[0], everyone[a].rig), moment(skins[b], pictures[1], everyone[b].rig)]
                    tally.moments += 1
                    let when = "\(match.ticks) of game \(game): \(everyone[a].figure.id) \(match.fighters[0].summary), \(everyone[b].figure.id) \(match.fighters[1].summary)"
                    var all = between(moments[0], moments[1])
                    for m in moments { all.merge(own(m)) { max($0, $1) } }
                    for thing in match.arena.things where thing.holder != nil {
                        let i = thing.holder!
                        var seen = thing
                        seen.place.z += pictures[i].depth
                        if let held = scene?.held[i] { (seen.place, seen.turn) = (held.place, held.turn) }
                        let points = probes(seen)
                        let forearm: [Part] = [.lowerArmL, .lowerArmR], body = Part.allCases.filter { !forearm.contains($0) }
                        all["held thing in own body", default: 0] = max(all["held thing in own body"] ?? 0, deepest(points, in: moments[i], body))
                        all["held thing in the other", default: 0] = max(all["held thing in the other"] ?? 0, deepest(points, in: moments[1 - i], Part.allCases))
                    }
                    tally.add(all, when)
                    if match.phase != .fighting { break }
                }
                return tally
            } } }
            return await group.reduce(into: Tally()) { $0.add($1) }
        }
    }

    // MARK: Whether it twitches

    /// How much harder joints are jerked because bodies are solid, and how far they are moved by it. A limb that is stopped by a body stops
    /// at once, and that is right. What must not happen is a limb that is moved back and forth, or jumps where nothing hit it.
    @discardableResult
    static func twitches(_ everyone: [FighterKit], count: Int, isQuiet: Bool = false) async -> (shakes: Double, jumps: Double, time: Double) {
        struct Found: Sendable { var moments = 0; var shakes = 0; var moved: [Float] = []; var jumps: [(Float, String)] = []; var time = 0.0; var kinds: [String: (count: Int, sample: String)] = [:] }
        let found = await withTaskGroup(of: Found.self) { group in
            for game in 0..<count { group.addTask(priority: .userInitiated) { await RoomyThread.result {
                let a = game % everyone.count, b = (game * 5 + 1 + game / 6) % everyone.count, kits = [everyone[a], everyone[b]]
                var found = Found(), match = Match(kits, loadouts: [FightCheck.loadout(game), FightCheck.loadout(game + 5)], rules: Match.Rules(wins: 1, width: 615))
                var one = Brain(.hard, seed: UInt64(game * 2 + 31)), two = Brain(.hard, seed: UInt64(game * 2 + 32))
                guard let stage = SolidStage(kits.map { ($0.figure, $0.rig) }, anatomy: everyone[a].library.anatomy) else { return found }
                let bones: [Bone] = [.leftForeArm, .leftHand, .rightForeArm, .rightHand, .leftLeg, .leftFoot, .rightLeg, .rightFoot, .head]
                /// Where the joints are against the body they belong to, with and without.
                var last: [[[simd_float3]]] = []
                for _ in 0..<1500 {
                    match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                    guard match.ticks > 90, match.phase == .fighting else { continue }
                    let plain = match.fighters.map(FighterPicture.init), start = ProcessInfo.processInfo.systemUptime
                    stage.story = []
                    let solid = stage.settle(plain, things: match.arena.things, deltaTime: Match.step * match.pace).pictures
                    found.time += ProcessInfo.processInfo.systemUptime - start
                    let now = (0..<2).map { i -> [simd_float3] in let x = Body(kits[i].rig, plain[i].pose), y = Body(kits[i].rig, solid[i].pose); return bones.map { x.place($0) } + bones.map { y.place($0) } }
                    found.moments += 1
                    if last.count == 3 {
                        for i in 0..<2 { for k in bones.indices {
                            func step(_ n: Int, _ at: Int) -> simd_float3 { (n < 2 ? last[n + 1][i][at] : now[i][at]) - last[n][i][at] }
                            let j = k + bones.count, off = (0..<3).map { last[$0][i][j] - last[$0][i][k] } + [now[i][j] - now[i][k]]
                            found.moved.append(simd_length(off[3]))
                            if simd_length(off[3]) > 16 {
                                func name(_ f: Fighter) -> String { f.attack != nil ? "blow" : String(f.summary.split(separator: " ")[0].split(separator: "(")[0]) }
                                let met = (stage.story ?? []).filter { $0.hasPrefix("\(i):") && $0.contains(bones[k].name.hasPrefix("Left") == (match.fighters[i].facing > 0) ? "left" : "right") }.first.map { $0.contains("in \(i):") ? "own" : "other" } ?? "nothing"
                                found.kinds["\(bones[k].name.replacingOccurrences(of: "Left", with: "").replacingOccurrences(of: "Right", with: "")) \(name(match.fighters[i])) | \(name(match.fighters[1 - i])) meets \(met) \(kits[i].figure.id)", default: (0, "\(Int(simd_length(off[3]))) cm at \(match.ticks) of game \(game)")].count += 1
                            }
                            // What was added to the movement goes one way, back, and the same way again.
                            let a = off[1] - off[0], b = off[2] - off[1], c = off[3] - off[2]
                            if min(simd_length(a), simd_length(b), simd_length(c)) > 0.4, simd_dot(a, b) < 0, simd_dot(b, c) < 0 { found.shakes += 1 }
                            let hard = simd_length(step(2, j) - step(1, j)) - simd_length(step(2, k) - step(1, k))
                            if hard > 3 { found.jumps.append((hard, "\(match.ticks) of game \(game): \(bones[k]) of \(kits[i].figure.id) \(match.fighters[i].summary), moved by \(Int(simd_length(off[2]))) then \(Int(simd_length(off[3]))) cm, other \(match.fighters[1 - i].summary)")) }
                        } }
                        last.removeFirst()
                    }
                    last.append(now)
                }
                return found
            } } }
            return await group.reduce(into: Found()) { $0.moments += $1.moments; $0.shakes += $1.shakes; $0.moved += $1.moved; $0.jumps += $1.jumps; $0.time += $1.time; $0.kinds.merge($1.kinds) { ($0.count + $1.count, $0.sample) } }
        }
        let moved = found.moved.sorted(), n = max(moved.count, 1)
        func at(_ share: Double) -> Float { moved.isEmpty ? 0 : moved[min(Int(Double(n) * share), n - 1)] }
        let result = (shakes: 100 * Double(found.shakes) / Double(n), jumps: 100 * Double(found.jumps.count) / Double(n), time: found.time / Double(max(found.moments, 1)) * 1000)
        if isQuiet { return result }
        print(String(format: "TWITCH %d moments, %.2f ms each. Joints are moved by %.1f cm typically, %.1f in one of ten, %.1f in one of a hundred, %.1f at most", found.moments, found.time / Double(max(found.moments, 1)) * 1000, at(0.5), at(0.9), at(0.99), moved.last ?? 0))
        print(String(format: "TWITCH back and forth %.2f%% of the time, jerked more than 3 cm harder %.2f%% of the time", 100 * Double(found.shakes) / Double(n), 100 * Double(found.jumps.count) / Double(n)))
        for (kind, one) in found.kinds.sorted(by: { $0.value.count > $1.value.count }).prefix(24) { print("TWITCH far \(kind): \(one.count), \(one.sample)") }
        for jump in found.jumps.sorted(by: { $0.0 > $1.0 }).prefix(16) { print(String(format: "TWITCH %.1f cm at ", jump.0) + jump.1) }
        return result
    }

    /// One limb, step by step: where the pose has its end and where it is shown, on the stage, and what it met.
    static func story(_ everyone: [FighterKit], game: Int, from: Int, to: Int, who: Int, _ bone: Bone) async {
        await RoomyThread.result {
            let a = game % everyone.count, b = (game * 5 + 1 + game / 6) % everyone.count, kits = [everyone[a], everyone[b]]
            var match = Match(kits, loadouts: [FightCheck.loadout(game), FightCheck.loadout(game + 5)], rules: Match.Rules(wins: 1, width: 615))
            var one = Brain(.hard, seed: UInt64(game * 2 + 31)), two = Brain(.hard, seed: UInt64(game * 2 + 32))
            guard let stage = SolidStage(kits.map { ($0.figure, $0.rig) }, anatomy: everyone[a].library.anatomy) else { return }
            while match.ticks < to {
                match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                guard match.ticks > 90 else { continue }
                let plain = match.fighters.map(FighterPicture.init)
                stage.story = []
                let solid = stage.settle(plain, things: match.arena.things, deltaTime: Match.step * match.pace).pictures
                guard match.ticks >= from else { continue }
                func place(_ p: FighterPicture) -> simd_float3 {
                    let rig = kits[who].rig, pose = p.facing > 0 ? p.pose : rig.mirrored(p.pose)
                    return p.place + simd_float3(0, 0, p.depth) + simd_quatf(angle: p.facing * (.pi / 2 + p.yaw), axis: .up).act(Body(rig, pose).place(p.facing > 0 ? bone : bone.opposite)) * rig.size
                }
                func text(_ v: simd_float3) -> String { String(format: "(%.0f %.0f %.0f)", v.x, v.y, v.z) }
                print("STORY \(match.ticks) \(match.fighters[who].summary) | \(match.fighters[1 - who].summary) pose \(text(place(plain[who]))) shown \(text(place(solid[who]))) strike \(plain[who].strike.map { String(format: "%.2f", $0.share) } ?? "-") | " + (stage.story ?? []).filter { $0.hasPrefix("\(who):") || $0.contains("in \(who):") }.prefix(5).joined(separator: "; "))
            }
        }
    }

    /// Close-ups of single moments, without solid bodies above and with them below, from the front and from both sides.
    @MainActor static func closeUps(_ everyone: [FighterKit], game: Int, ticks: [Int], around who: Int?, into url: URL) {
        let a = game % everyone.count, b = (game * 5 + 1 + game / 6) % everyone.count, kits = [everyone[a], everyone[b]], cell = CGSize(width: 560, height: 560), studio = SheetStudio(size: cell)
        guard let stage = SolidStage(kits.map { ($0.figure, $0.rig) }, anatomy: everyone[a].library.anatomy), let one = FighterFigure(kits[0].figure, outfit: kits[0].figure.outfits[0]), let two = FighterFigure(kits[1].figure, outfit: kits[1].figure.outfits[a == b ? 1 : 0]) else { return }
        for figure in [one, two] { studio.scene.rootNode.addChildNode(figure.root) }
        var moments: [(Int, [FighterPicture], [FighterPicture], String)] = []
        let last = ticks.max() ?? 0
        RoomyThread().run {
            var match = Match(kits, loadouts: [FightCheck.loadout(game), FightCheck.loadout(game + 5)], rules: Match.Rules(wins: 1, width: 615)), one = Brain(.hard, seed: UInt64(game * 2 + 31)), two = Brain(.hard, seed: UInt64(game * 2 + 32))
            while match.ticks < last {
                match.tick([one.buttons(for: 0, in: match), two.buttons(for: 1, in: match)])
                guard match.ticks > 90 else { continue }
                let plain = match.fighters.map(FighterPicture.init), solid = stage.settle(plain, things: match.arena.things, deltaTime: Match.step * match.pace).pictures
                if ticks.contains(match.ticks) { moments.append((match.ticks, plain, solid, match.fighters.map(\.summary).joined(separator: " | "))) }
            }
        }
        var pictures: [(CGImage?, String)] = []
        for (tick, plain, solid, text) in moments {
            for (name, shown) in [("without", plain), ("solid", solid)] {
                for angle in [Float(0), -0.7, 0.7] {
                    for (figure, picture) in zip([one, two], shown) { figure.show(picture.pose, at: picture.place + simd_float3(0, 0, picture.depth), facing: picture.facing, yaw: picture.yaw, grips: picture.grips, pointsPerCentimetre: 1) }
                    let spot = who.map { shown[$0].place } ?? (shown[0].place + shown[1].place) / 2
                    pictures.append((studio.picture(around: spot, angle: angle, height: who == nil ? 90 : 105, zoom: who == nil ? 108 : 78), angle == 0 ? "\(tick) \(name): \(text)" : name))
                }
            }
        }
        SheetStudio.sheet(pictures, title: "game \(game)", columns: 6, cell: cell)?.write(to: url)
        print("CLOSE \(url.lastPathComponent)")
    }
}
#endif
