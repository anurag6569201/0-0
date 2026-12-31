import SceneKit
import simd

/// The outline of a body without its arms, in the pose it was modelled in and in centimetres.
nonisolated struct BodyShape: Decodable, Sendable {
    /// Heights of the knee, the hip joint, the three joints of the back, the neck, the head and the top of it.
    let marks: [Float]
    /// For every level, how far forward the middle is, and how far out the surface is in every direction.
    let axis: [Float]
    let table: [Float]
    /// Half the thickness of the upper arm and of the forearm.
    let arm: [Float]

    private static let steps: Float = 4
    private var sectors: Int { table.count / axis.count }

    func level(at height: Float) -> Float {
        guard height > marks[0] else { return (height - marks[0]) / (marks[1] - marks[0]) }
        for i in 1..<marks.count where height <= marks[i] { return Float(i - 1) + (height - marks[i - 1]) / max(marks[i] - marks[i - 1], 0.01) }
        return Float(marks.count - 1) + (height - marks[marks.count - 1]) / 20
    }

    func height(at level: Float) -> Float {
        guard level > 0 else { return marks[0] + level * (marks[1] - marks[0]) }
        let i = Int(level)
        guard i < marks.count - 1 else { return marks[marks.count - 1] + (level - Float(marks.count - 1)) * 20 }
        return marks[i] + (level - Float(i)) * (marks[i + 1] - marks[i])
    }

    func middle(at level: Float) -> Float {
        let row = min(max(level * Self.steps, 0), Float(axis.count) - 1.001), i = Int(row)
        return axis[i] + (axis[i + 1] - axis[i]) * (row - Float(i))
    }

    func radius(at level: Float, angle: Float) -> Float {
        let row = min(max(level * Self.steps, 0), Float(axis.count) - 1.001), i = Int(row), n = sectors
        let turn = (angle + .pi) / (2 * .pi) * Float(n) - 0.5, whole = turn.rounded(.down), t = turn - whole
        let j = (Int(whole) % n + n) % n, k = (j + 1) % n, down = row - Float(i)
        func at(_ i: Int) -> Float { table[i * n + j] * (1 - t) + table[i * n + k] * t }
        // Above the head and below the knees there is nothing to go round.
        let fade = min(max((Float(marks.count) - 0.6 - level) / 0.6, 0), 1) * min(max(level + 1, 0), 1)
        return (at(i) * (1 - down) + at(i + 1) * down) * fade
    }

    /// How far a point is outside the surface. Below zero it is inside.
    func distance(_ p: simd_float3) -> Float {
        let level = level(at: p.y), z = p.z - middle(at: level)
        return hypot(p.x, z) - radius(at: level, angle: atan2(z, p.x))
    }
}

/// Makes arms suit the body they are on.
///
/// The moves were made for the first character. On a broader chest the same arms end up inside it. So this works
/// out where the first character's hand would be next to her body, and puts the hand in the same place next to
/// this one. Hands that touch keep touching: a hip, a chin or each other.
final class ArmFitter {
    struct Rig {
        /// Where every joint hangs from the one before it, and the inverse rest positions.
        var steps: [String: simd_float3]
        var rests: [String: simd_float4x4]
        var shape: BodyShape
    }

    private struct Arm {
        let shoulder, upper, lower, hand: SCNNode
        let side: String
        let writer = BoneWriter()
        var swivel = Spring()
        /// How far the hand is from where the animation has it, as seen from the chest. It changes smoothly.
        var offset: simd_float3?
    }

    private let first: Rig, own: Rig
    private let hips, spine, spine1, chest, neck, head: SCNNode
    private var arms: [Arm]
    private var strength = Spring()
    #if DEBUG
    static var checks: [(before: Float, after: Float)] = []
    static var report: String {
        guard !checks.isEmpty else { return "" }
        func share(_ values: [Float]) -> String { String(format: "%.0f%% of the time, %.0f cm at worst", 100 * Float(values.filter { $0 > 1.5 }.count) / Float(values.count), values.max() ?? 0) }
        return "ARMS in the body before: \(share(checks.map(\.before))); now: \(share(checks.map(\.after)))"
    }
    #endif

    init?(bones: [String: SCNNode], first: Rig, own: Rig) {
        func bone(_ name: String) -> SCNNode? { bones["mixamorig_\(name)"] }
        guard let hips = bone("Hips"), let spine = bone("Spine"), let spine1 = bone("Spine1"), let chest = bone("Spine2"), let neck = bone("Neck"), let head = bone("Head") else { return nil }
        self.first = first
        self.own = own
        (self.hips, self.spine, self.spine1, self.chest, self.neck, self.head) = (hips, spine, spine1, chest, neck, head)
        arms = ["Left", "Right"].compactMap { side in
            guard let shoulder = bone("\(side)Shoulder"), let upper = bone("\(side)Arm"), let lower = bone("\(side)ForeArm"), let hand = bone("\(side)Hand") else { return nil }
            return Arm(shoulder: shoulder, upper: upper, lower: lower, hand: hand, side: side)
        }
        guard arms.count == 2 else { return nil }
    }

    /// A body in a pose: takes points from the scene to the modelled pose and back.
    private struct Pose {
        /// For the hips, the chest and the head.
        let frames: [simd_float4x4]
        let inverses: [simd_float4x4]
        let heights: [Float]

        init(_ frames: [simd_float4x4], heights: [Float]) {
            self.frames = frames
            inverses = frames.map(\.inverse)
            self.heights = heights
        }

        private func shares(_ y: Float) -> [Float] {
            func soft(_ a: Float, _ b: Float) -> Float { let t = min(max((y - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
            let up = soft(heights[0], heights[1]), top = soft(heights[2], heights[3])
            return [1 - up, up * (1 - top), up * top]
        }

        private func apply(_ m: [simd_float4x4], _ p: simd_float3, _ y: Float) -> simd_float3 {
            var sum = simd_float4.zero
            for (matrix, share) in zip(m, shares(y)) where share > 0 { sum += matrix * simd_float4(p, 1) * share }
            return simd_float3(sum.x, sum.y, sum.z)
        }

        func atRest(_ p: simd_float3) -> simd_float3 {
            // The height decides which part of the body counts, so find it first.
            let guess = inverses[1] * simd_float4(p, 1)
            let better = apply(inverses, p, guess.y)
            return apply(inverses, p, better.y)
        }

        func posed(_ p: simd_float3) -> simd_float3 { apply(frames, p, p.y) }
    }

    /// Call once per frame, after the animation and the body's position. `isHolding` is true while the hands hold
    /// on to something that has a place of its own.
    func apply(scale: Float, isHolding: Bool, deltaTime: CGFloat) {
        strength.settle(on: isHolding ? 0 : 1, stiffness: 14, deltaTime: deltaTime)
        let share = Float(min(max(strength.value, 0), 1))
        guard share > 0.01, deltaTime > 0 else { return }

        func turn(_ node: SCNNode) -> simd_quatf { node.presentation.simdWorldOrientation }
        func place(_ node: SCNNode) -> simd_float3 { node.presentation.simdWorldPosition }
        func frame(_ turn: simd_quatf, _ place: simd_float3, _ rest: simd_float4x4, _ scale: Float) -> simd_float4x4 {
            var m = simd_float4x4(turn)
            for i in 0..<3 { m[i] *= scale }
            m.columns.3 = simd_float4(place, 1)
            return m * rest
        }
        func step(_ rig: Rig, _ node: SCNNode) -> simd_float3 { rig.steps[node.name ?? ""] ?? .zero }
        func rest(_ rig: Rig, _ node: SCNNode) -> simd_float4x4 { rig.rests[node.name ?? ""] ?? matrix_identity_float4x4 }

        // The first character in the same pose, with her hips at zero.
        let turns = [hips, spine, spine1, chest, neck, head].map(turn)
        var at = simd_float3.zero, spots = [at]
        for (i, node) in [spine, spine1, chest, neck, head].enumerated() {
            at += turns[i].act(step(first, node))
            spots.append(at)
        }
        func heights(_ s: BodyShape) -> [Float] { [s.marks[1] + 4, s.marks[4], s.marks[5] + 1, s.marks[6] + 3] }
        let hers = Pose([
            frame(turns[0], spots[0], rest(first, hips), 1), frame(turns[3], spots[3], rest(first, chest), 1), frame(turns[5], spots[5], rest(first, head), 1)
        ], heights: heights(first.shape))
        let mine = Pose([
            frame(turns[0], place(hips), rest(own, hips), scale), frame(turns[3], place(chest), rest(own, chest), scale), frame(turns[5], place(head), rest(own, head), scale)
        ], heights: heights(own.shape))

        for index in arms.indices {
            let arm = arms[index]
            let shoulderTurn = turn(arm.shoulder), upperTurn = turn(arm.upper), lowerTurn = turn(arm.lower), handTurn = turn(arm.hand)
            // Her hand.
            let herShoulder = spots[3] + turns[3].act(step(first, arm.shoulder)) + shoulderTurn.act(step(first, arm.upper))
            let herElbow = herShoulder + upperTurn.act(step(first, arm.lower)), herHand = herElbow + lowerTurn.act(step(first, arm.hand))
            let reach = simd_distance(herShoulder, herHand) / (simd_distance(herShoulder, herElbow) + simd_distance(herElbow, herHand))
            let straight = min(max((reach - 0.8) / 0.19, 0), 1)

            // The same place next to this body.
            let q = hers.atRest(herHand), level = first.shape.level(at: q.y), z = q.z - first.shape.middle(at: level), angle = atan2(z, q.x)
            let gap = hypot(q.x, z) - first.shape.radius(at: level, angle: angle)
            let least = own.shape.arm[1] * 0.75 + 1, away = gap > least + 4 ? gap : least + 4 * exp((min(gap, least + 4) - least - 4) / 4)
            let far = own.shape.radius(at: level, angle: angle) + away
            let wanted = mine.posed(simd_float3(cos(angle) * far, own.shape.height(at: level), sin(angle) * far + own.shape.middle(at: level)))

            let a = place(arm.upper), b = place(arm.lower), c = place(arm.hand)
            var target = wanted + (c - wanted) * straight * straight * (3 - 2 * straight)
            // Whatever the mix is, it stays outside.
            var spot = mine.atRest(target)
            let inside = least - own.shape.distance(spot)
            if inside > 0 {
                let l = own.shape.level(at: spot.y), middle = own.shape.middle(at: l), out = simd_float2(spot.x, spot.z - middle)
                let length = max(simd_length(out), 0.5)
                spot.x += out.x / length * inside
                spot.z += out.y / length * inside
                target = mine.posed(spot)
            }
            // The forearm is in front of the hand on the way out of the body, so it counts as well.
            for _ in 0..<2 {
                let toHand = target - a, length = simd_length(toHand), before = simd_quatf(from: simd_normalize(c - a), to: simd_normalize(toHand)).act(b - a)
                let joint = a + before * min(1, length / max(simd_distance(a, c), 0.01))
                var push = simd_float3.zero
                for share in [Float(0.4), 0.75] {
                    let p = mine.atRest(joint + (target - joint) * share), depth = own.shape.arm[1] - own.shape.distance(p)
                    guard depth > 0 else { continue }
                    let out = simd_float3(p.x, 0, p.z - own.shape.middle(at: own.shape.level(at: p.y))), far = max(simd_length(out), 0.5)
                    let world = mine.posed(p + out / far * min(depth, 6)) - mine.posed(p)
                    if simd_length(world) > simd_length(push) { push = world }
                }
                target += push
            }
            let chestTurn = turns[3], wish = chestTurn.inverse.act(target - c)
            let offset = arm.offset.map { $0 + (wish - $0) * (1 - exp(-Float(deltaTime) / 0.075)) } ?? wish
            arms[index].offset = offset
            target = c + chestTurn.act(offset) * share

            // Two bones that end at the target, with the elbow on the side the animation has it.
            let upperLength = simd_distance(a, b), lowerLength = simd_distance(b, c), toTarget = target - a, toEnd = c - a
            guard upperLength > 0.01, lowerLength > 0.01, simd_length(toTarget) > 0.01, simd_length(toEnd) > 0.01 else { continue }
            let direction = simd_normalize(toTarget), swing = simd_quatf(from: simd_normalize(toEnd), to: direction), swung = swing.act(b - a)
            var side = swung - simd_dot(swung, direction) * direction
            guard simd_length(side) > 0.001 else { continue }
            side = simd_normalize(side)
            let distance = min(max(simd_length(toTarget), abs(upperLength - lowerLength) * 1.05), (upperLength + lowerLength) * 0.9995)
            let along = min(max((upperLength * upperLength + distance * distance - lowerLength * lowerLength) / (2 * upperLength * distance), -1), 1)
            let high = sqrt(1 - along * along)
            func elbow(_ angle: Float) -> simd_float3 { (direction * along + simd_quatf(angle: angle, axis: direction).act(side) * high) * upperLength }

            // Then turn the elbow out of the way of the body.
            let end = a + direction * distance
            func overlap(_ angle: Float) -> Float {
                let e = a + elbow(angle)
                var sum: Float = 0
                for (p, thick) in [(a + (e - a) * 0.75, own.shape.arm[0] * 0.7), (e, own.shape.arm[0] * 0.85), (e + (end - e) * 0.35, own.shape.arm[1]), (e + (end - e) * 0.7, own.shape.arm[1])] {
                    let depth = max(thick - own.shape.distance(mine.atRest(p)), 0)
                    sum += depth * depth
                }
                return sum
            }
            var best: Float = 0, cost = overlap(0)
            if cost > 0.05 {
                for k in 1...8 {
                    for sign in [Float(1), -1] {
                        let angle = sign * Float(k) * 0.14, now = overlap(angle) + angle * angle * 9 + abs(angle - Float(arm.swivel.value)) * 1.5
                        if now < cost { cost = now; best = angle }
                    }
                }
            }
            arms[index].swivel.settle(on: CGFloat(best), stiffness: 13, deltaTime: deltaTime)
            let bend = elbow(Float(arms[index].swivel.value) * share)

            let upperNow = simd_quatf(from: simd_normalize(swung), to: simd_normalize(bend)) * swing
            let lowerNow = simd_quatf(from: simd_normalize(upperNow.act(c - b)), to: simd_normalize(direction * distance - bend)) * upperNow
            let newUpper = upperNow * upperTurn, newLower = lowerNow * lowerTurn
            #if DEBUG
            // How deep the hand and the forearm are in the body, as animated and as drawn.
            func depth(_ elbow: simd_float3, _ hand: simd_float3) -> Float {
                [(elbow + (hand - elbow) * 0.4, own.shape.arm[1]), (elbow + (hand - elbow) * 0.7, own.shape.arm[1]), (hand, own.shape.arm[1] * 0.75)]
                    .map { $0.1 - own.shape.distance(mine.atRest($0.0)) }.max() ?? 0
            }
            Self.checks.append((depth(b, c), depth(a + bend, end)))
            #endif
            arm.writer.write([
                (arm.upper, shoulderTurn.inverse * newUpper), (arm.lower, newUpper.inverse * newLower), (arm.hand, newLower.inverse * handTurn)
            ])
        }
    }
}
