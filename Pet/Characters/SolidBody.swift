import SceneKit
import simd

/// How much room a body takes up, in centimetres and in the pose it was modelled in. `Tools/characters/solid.py` measures it.
nonisolated struct SolidShape: Decodable, Sendable {
    /// The outline of the trunk and the head.
    struct Trunk: Decodable, Sendable {
        /// Heights of the knee, the hip joint, the three joints of the back, the neck, the head and the top of it.
        let marks: [Float]
        /// For every level, how far forward the middle is, and how far out the surface is in every direction.
        let axis: [Float]
        let table: [Float]

        private static let steps: Float = 4
        private var sectors: Int { table.count / axis.count }

        func level(at height: Float) -> Float {
            guard height > marks[0] else { return (height - marks[0]) / (marks[1] - marks[0]) }
            for i in 1..<marks.count where height <= marks[i] { return Float(i - 1) + (height - marks[i - 1]) / max(marks[i] - marks[i - 1], 0.01) }
            return Float(marks.count - 1) + (height - marks[marks.count - 1]) / 20
        }

        /// How far a point is outside the surface, below zero inside, and the way out. Nil where there is no trunk.
        func distance(_ p: simd_float3) -> (away: Float, out: simd_float3)? {
            let level = level(at: p.y)
            // The legs have shapes of their own.
            guard level > 1, level < Float(marks.count) - 0.6 else { return nil }
            let row = min(max(level * Self.steps, 0), Float(axis.count) - 1.001), i = Int(row), down = row - Float(i), n = sectors
            let z = p.z - (axis[i] + (axis[i + 1] - axis[i]) * down), far = hypot(p.x, z)
            let turn = (atan2(z, p.x) + .pi) / (2 * .pi) * Float(n) - 0.5, whole = turn.rounded(.down), t = turn - whole
            let j = (Int(whole) % n + n) % n, k = (j + 1) % n
            func at(_ i: Int) -> Float { table[i * n + j] * (1 - t) + table[i * n + k] * t }
            // Rounds off at the top of the head, and begins gently at the hips.
            let fade = min(max((Float(marks.count) - 0.6 - level) / 0.6, 0), 1) * min((level - 1) / 0.4, 1)
            let out = far > 0.3 ? simd_float3(p.x / far, 0, z / far) : simd_float3(0, 0, 1)
            return (far - (at(i) * (1 - down) + at(i + 1) * down) * fade, out)
        }
    }

    let shape: Trunk
    /// Half the thickness at both ends of every part of an arm and a leg.
    let limbs: [String: [Float]]

    init?(_ figure: Figure) {
        let id = figure.hasOwnBody ? figure.id : Figure.jackie.id
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("\(PetConfig.assetsDirectory)/characters/\(id)/solid.json"),
              let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(SolidShape.self, from: data),
              ["Arm", "ForeArm", "Hand", "UpLeg", "Leg", "Foot"].allSatisfy({ known.limbs[$0]?.count == 2 }) else { return nil }
        self = known
    }

    func radius(_ part: String, _ t: Float) -> Float {
        guard let ends = limbs[part] else { return 0 }
        return ends[0] + (ends[1] - ends[0]) * min(max(t, 0), 1)
    }
}

/// Keeps the arms and the legs out of the body and out of each other.
///
/// It works on the finished pose of a frame. Where nothing overlaps it changes nothing. Where something does, the
/// elbow and the wrist, or the knee and the ankle, move out by as much as it takes and no further. Bones keep their
/// length, hands and feet keep the way they point, and a hand that holds on to something or a foot that carries
/// weight stays where it is.
final class SolidBody {
    /// Two bones: from `a` over `b` to `c`, with a hand or a foot at the end.
    private struct Limb {
        let root, middle, end: SCNNode
        /// Points on the hand or the foot.
        let tips: [SCNNode]
        let writer = BoneWriter()
        /// How far the middle and the end are from where the animation has them, as seen from the chest or the hips.
        var offset = (middle: Glide(), end: Glide())
    }

    /// Follows a target without a jolt: like a `Spring`, in space.
    private struct Glide {
        var value = simd_float3.zero, speed = simd_float3.zero

        mutating func settle(on target: simd_float3, stiffness: Float, deltaTime: Float) {
            let away = value - target, pull = speed + stiffness * away, fade = exp(-stiffness * deltaTime)
            let next = (speed - stiffness * pull * deltaTime) * fade, change = next - speed, size = simd_length(change), most = 3.5 * 981 * deltaTime
            if stiffness < 500, size > most {
                // Nobody yanks an arm away harder than this.
                speed += change / size * most
                value += speed * deltaTime
            } else {
                value = target + (away + pull * deltaTime) * fade
                speed = next
            }
        }
    }

    private struct Chain {
        var a, b, c: simd_float3
        let tips: [simd_float3]
        let upper, lower: Float
        /// 0 when the end has to stay where it is.
        var freedom: Float = 1
        let b0, c0: simd_float3

        init(_ a: simd_float3, _ b: simd_float3, _ c: simd_float3, tips: [simd_float3]) {
            (self.a, self.b, self.c, b0, c0) = (a, b, c, b, c)
            self.tips = tips.map { $0 - c }
            (upper, lower) = (simd_distance(a, b), simd_distance(b, c))
        }

        /// 0 to 1 is the first bone, 1 to 2 the second, and from 2 on it is the hand or the foot.
        func point(_ t: Float) -> simd_float3 {
            t <= 1 ? a + (b - a) * t : t <= 2 ? b + (c - b) * (t - 1) : c + (tips.last ?? .zero) * (t - 2)
        }

        /// Moves the bones so that the point at `t` moves by `push`.
        mutating func move(_ t: Float, by push: simd_float3) {
            if t <= 1 { b += push / max(t, 0.5); return }
            let s = min(t - 1, 1), pull = s * freedom, all = (1 - s) * (1 - s) + pull * pull
            guard all > 0.04 else { return }
            b += push * (1 - s) / all
            c += push * pull / all
        }

        mutating func keepLengths() {
            func at(_ from: simd_float3, _ to: simd_float3, _ length: Float) -> simd_float3 {
                let d = to - from, l = simd_length(d)
                return l > 0.001 ? from + d / l * length : to
            }
            b = at(a, b, upper)
            let far = at(b, c, lower)
            c += (far - c) * freedom
            guard freedom < 1 else { return }
            for _ in 0..<4 {
                b = at(c, b, lower)
                b = at(a, b, upper)
            }
        }
    }

    /// The trunk and the head in a pose: takes points to the modelled pose and back.
    private struct Pose {
        let frames, inverses: [simd_float4x4]
        let heights: [Float]

        init(_ frames: [simd_float4x4], heights: [Float]) {
            self.frames = frames
            inverses = frames.map(\.inverse)
            self.heights = heights
        }

        private func apply(_ m: [simd_float4x4], _ p: simd_float3, _ y: Float) -> simd_float3 {
            func soft(_ a: Float, _ b: Float) -> Float { let t = min(max((y - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
            let up = soft(heights[0], heights[1]), top = soft(heights[2], heights[3]), q = simd_float4(p, 1)
            let sum = m[0] * q * (1 - up) + m[1] * q * (up * (1 - top)) + m[2] * q * (up * top)
            return simd_float3(sum.x, sum.y, sum.z)
        }

        func atRest(_ p: simd_float3) -> simd_float3 {
            // The height decides which part of the body counts, so find it first.
            let guess = inverses[1] * simd_float4(p, 1)
            return apply(inverses, p, apply(inverses, p, guess.y).y)
        }

        func posed(_ p: simd_float3) -> simd_float3 { apply(frames, p, p.y) }
    }

    struct Depths {
        var armInBody: Float = 0, armInLeg: Float = 0, armInArm: Float = 0, legInLeg: Float = 0
        var worst: Float { max(armInBody, armInLeg, armInArm, legInLeg) }
    }

    private let shape: SolidShape
    private let hips, chest, head: SCNNode
    private let rests: [simd_float4x4]
    private var arms: [Limb], legs: [Limb]
    private var grip = Spring()
    /// How deep things were in each other before and after, for tests.
    private(set) var before = Depths(), after = Depths()
    var measures = false
    /// How quickly limbs get out of the way, and how quickly they go back. It takes about `2 / stiffness` seconds.
    static var stiffness: Float = 95, easing: Float = 30
    static var rounds = 10

    /// The way out of every overlap in the last frame. When something is so deep inside that either side would do, it
    /// keeps to the side it came from.
    private var ways: [Int: simd_float3] = [:], newWays: [Int: simd_float3] = [:]
    private var isFresh = true

    private func steady(_ way: simd_float3, _ length: Float, room: Float, key: Int, side: simd_float3) -> simd_float3 {
        let own = length > 0.01 ? way / length : side, sure = min(length / max(room, 0.1), 1)
        guard sure < 1 else { newWays[key] = own; return own }
        let last = ways[key] ?? own, mixed = own * sure + last * (1 - sure), size = simd_length(mixed)
        let result = size > 0.05 ? mixed / size : last
        newWays[key] = result
        return result
    }

    /// Skin and cloth give way a little, so things may touch this deep. In centimetres.
    private static let softness: Float = 0.8
    /// Places along an arm that are looked at. The arm begins inside the body, and in the
    /// armpit the two always touch, so only its lower part counts.
    private static let armSpots: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    init?(shape: SolidShape, bones: [String: SCNNode], rests: [String: simd_float4x4]) {
        func bone(_ name: String) -> SCNNode? { bones["mixamorig_\(name)"] }
        func limb(_ a: String, _ b: String, _ c: String, _ tips: [String]) -> Limb? {
            guard let a = bone(a), let b = bone(b), let c = bone(c) else { return nil }
            return Limb(root: a, middle: b, end: c, tips: tips.compactMap(bone))
        }
        guard let hips = bone("Hips"), let chest = bone("Spine2"), let head = bone("Head") else { return nil }
        self.shape = shape
        (self.hips, self.chest, self.head) = (hips, chest, head)
        self.rests = ["Hips", "Spine2", "Head"].compactMap { rests["mixamorig_\($0)"] }
        arms = ["Left", "Right"].compactMap { limb("\($0)Arm", "\($0)ForeArm", "\($0)Hand", ["\($0)HandMiddle1", "\($0)HandMiddle3"]) }
        legs = ["Left", "Right"].compactMap { limb("\($0)UpLeg", "\($0)Leg", "\($0)Foot", ["\($0)ToeBase"]) }
        guard self.rests.count == 3, arms.count == 2, legs.count == 2 else { return nil }
    }

    // MARK: How thick, and how deep

    private func armRadius(_ t: Float) -> Float {
        // Fingers are thinner than the palm.
        t <= 1 ? shape.radius("Arm", t) : t <= 2 ? shape.radius("ForeArm", t - 1) : 1.6 - 0.5 * (t - 2)
    }

    /// Trousers fold away where the legs meet, so only part of their width counts.
    private func legRadius(_ t: Float) -> Float {
        (t <= 1 ? shape.radius("UpLeg", t) : t <= 2 ? shape.radius("Leg", t - 1) : min(shape.radius("Foot", t - 2), 4.2)) * 0.8
    }

    private func pushOut(ofTrunk p: simd_float3, radius: Float, _ pose: Pose, key: Int? = nil) -> simd_float3? {
        let q = pose.atRest(p)
        guard let found = shape.shape.distance(q) else { return nil }
        let depth = radius - Self.softness - found.away
        guard depth > 0 else { return nil }
        // Half way in it is still clear which side is nearer.
        let out = key.map { steady(found.out, 1, room: 1 + max(depth - 6, 0) / 6, key: $0, side: found.out) } ?? found.out
        let way = pose.posed(q + out) - pose.posed(q), length = simd_length(way)
        return length > 0.1 ? way / length * depth : nil
    }

    /// The nearest points of two straight pieces, as shares of their lengths.
    private static func nearest(_ p: simd_float3, _ q: simd_float3, _ r: simd_float3, _ s: simd_float3) -> (Float, Float) {
        let d = q - p, e = s - r, w = p - r, a = max(simd_dot(d, d), 1e-5), c = max(simd_dot(e, e), 1e-5), b = simd_dot(d, e), f = simd_dot(e, w), g = simd_dot(d, w)
        let bottom = a * c - b * b
        var t = bottom > 1e-4 * a * c ? min(max((b * f - g * c) / bottom, 0), 1) : 0.5
        let u = min(max((b * t + f) / c, 0), 1)
        t = min(max((b * u - g) / a, 0), 1)
        return (t, u)
    }

    /// For a piece of one limb and a piece of another, where they meet and how the first has to move to get out.
    private func meet(
        _ x: Chain, _ i: (Float, Float), _ rx: (Float) -> Float, _ y: Chain, _ j: (Float, Float), _ ry: (Float) -> Float, side: simd_float3, key: Int? = nil
    ) -> (t: Float, u: Float, push: simd_float3)? {
        let (s, v) = Self.nearest(x.point(i.0), x.point(i.1), y.point(j.0), y.point(j.1))
        let t = i.0 + (i.1 - i.0) * s, u = j.0 + (j.1 - j.0) * v, way = x.point(t) - y.point(u), length = simd_length(way)
        let depth = rx(t) + ry(u) - Self.softness - length
        guard depth > 0 else { return nil }
        let out = key.map { steady(way, length, room: (rx(t) + ry(u)) * 0.5, key: $0, side: side) } ?? (length > 0.4 ? way / length : side)
        return (t, u, out * depth)
    }

    private static let legPieces: [(Float, Float)] = [(0.45, 1), (1, 2), (2, 3)]
    private static let armPieces: [(Float, Float)] = [(1, 2), (2, 3)]

    private func depths(_ arm: [Chain], _ leg: [Chain], _ pose: Pose) -> Depths {
        var d = Depths()
        for x in arm {
            for t in Self.armSpots { d.armInBody = max(d.armInBody, pushOut(ofTrunk: x.point(t), radius: armRadius(t), pose).map(simd_length) ?? 0) }
            for y in leg { for i in Self.armPieces { for j in [(Float(0.25), Float(1)), (1, 2)] { d.armInLeg = max(d.armInLeg, meet(x, i, armRadius, y, j, legRadius, side: .zero).map { simd_length($0.push) } ?? 0) } } }
        }
        for i in Self.armPieces { for j in Self.armPieces + [(0.6, 1)] {
            for (x, y) in [(arm[0], arm[1]), (arm[1], arm[0])] { d.armInArm = max(d.armInArm, meet(x, i, armRadius, y, j, armRadius, side: .zero).map { simd_length($0.push) } ?? 0) }
        } }
        for i in Self.legPieces { for j in Self.legPieces { d.legInLeg = max(d.legInLeg, meet(leg[0], i, legRadius, leg[1], j, legRadius, side: .zero).map { simd_length($0.push) } ?? 0) } }
        return d
    }

    // MARK: Every frame

    /// Call once per frame when everything else has set the pose.
    ///
    /// `isHolding` is true while the hands hold on to something that has a place of its own, and `floor` is the height
    /// of what the pet stands on, or nil in the air. `keepsFeet` leaves both feet alone, for the moment of a kick.
    func apply(scale: Float, isHolding: Bool, floor: Float?, keepsFeet: Bool, deltaTime: CGFloat) {
        guard scale > 0.01, deltaTime > 0 else { return }
        grip.settle(on: isHolding ? 1 : 0, stiffness: 22, deltaTime: deltaTime)
        // Everything in centimetres, seen from the hips.
        let origin = hips.presentation.simdWorldPosition
        guard origin.x.isFinite, origin.y.isFinite else { return }
        func place(_ node: SCNNode) -> simd_float3 { (node.presentation.simdWorldPosition - origin) / scale }
        func turn(_ node: SCNNode) -> simd_quatf { node.presentation.simdWorldOrientation }
        func chain(_ limb: Limb) -> Chain { Chain(place(limb.root), place(limb.middle), place(limb.end), tips: limb.tips.map(place)) }
        let nodes = [hips, chest, head], turns = nodes.map(turn), marks = shape.shape.marks
        let pose = Pose(zip(zip(nodes, turns), rests).map { pair, rest in
            var m = simd_float4x4(pair.1)
            m.columns.3 = simd_float4(place(pair.0), 1)
            return m * rest
        }, heights: [marks[1] + 4, marks[4], marks[5] + 1, marks[6] + 3])
        var arm = arms.map(chain), leg = legs.map(chain)
        if measures { before = depths(arm, leg, pose) }

        // Legs first, since the arms have to go round them.
        let across = turns[0].act(simd_float3(1, 0, 0))
        for i in 0..<2 {
            let height = floor.map { (min(place(legs[i].end).y - ankleHeight, leg[i].point(3).y - 1.5) + (origin.y - $0) / scale) } ?? 100
            leg[i].freedom = keepsFeet ? 0 : min(max((height - 1.5) / 4, 0), 1)
        }
        (ways, newWays) = (newWays, [:])
        for _ in 0..<Self.rounds {
            var isClear = true
            for (m, i) in Self.legPieces.enumerated() {
                for (n, j) in Self.legPieces.enumerated() {
                    guard let hit = meet(leg[0], i, legRadius, leg[1], j, legRadius, side: across, key: 100 + m * 10 + n) else { continue }
                    isClear = false
                    leg[0].move(hit.t, by: hit.push * 0.4)
                    leg[1].move(hit.u, by: hit.push * -0.4)
                }
            }
            if isClear { break }
            leg[0].keepLengths()
            leg[1].keepLengths()
        }
        for i in 0..<2 { settle(&legs[i], &leg[i], seenFrom: turns[0], deltaTime: deltaTime) }

        let hold = Float(min(max(grip.value, 0), 1))
        for i in 0..<2 { arm[i].freedom = 1 - hold }
        for _ in 0..<Self.rounds {
            var isClear = true
            for i in 0..<2 {
                for (k, t) in Self.armSpots.enumerated() {
                    guard let push = pushOut(ofTrunk: arm[i].point(t), radius: armRadius(t), pose, key: 200 + i * 10 + k) else { continue }
                    isClear = false
                    arm[i].move(t, by: push * 0.7)
                }
                for (m, l) in leg.enumerated() {
                    for (n, piece) in Self.armPieces.enumerated() {
                        for (o, other) in [(Float(0.25), Float(1)), (1, 2)].enumerated() {
                            guard let hit = meet(arm[i], piece, armRadius, l, other, legRadius, side: turns[0].act(simd_float3(0, 0, 1)), key: 300 + i * 100 + m * 20 + n * 5 + o) else { continue }
                            isClear = false
                            arm[i].move(hit.t, by: hit.push * 0.7)
                        }
                    }
                }
            }
            for (m, i) in Self.armPieces.enumerated() {
                for (n, j) in (Self.armPieces + [(0.6, 1)]).enumerated() {
                    for (x, y) in [(0, 1), (1, 0)] {
                        guard let hit = meet(arm[x], i, armRadius, arm[y], j, armRadius, side: turns[1].act(simd_float3(0, 0, 1)), key: 600 + m * 20 + n * 5 + x) else { continue }
                        isClear = false
                        arm[x].move(hit.t, by: hit.push * 0.35)
                        arm[y].move(hit.u, by: hit.push * -0.35)
                    }
                }
            }
            if isClear { break }
            arm[0].keepLengths()
            arm[1].keepLengths()
        }
        for i in 0..<2 { settle(&arms[i], &arm[i], seenFrom: turns[1], deltaTime: deltaTime) }
        isFresh = false
        if measures { after = depths(arms.map(chain), legs.map(chain), pose) }
    }

    private var ankleHeight: Float { shape.shape.marks[1] * 0.09 }

    /// Goes to where the limb should be without a jolt, and turns the bones.
    private func settle(_ limb: inout Limb, _ chain: inout Chain, seenFrom frame: simd_quatf, deltaTime: CGFloat) {
        let back = frame.inverse
        func short(_ v: simd_float3) -> simd_float3 { let l = simd_length(v); return l > 22 ? v / l * 22 : v }
        let wish = (middle: short(back.act(chain.b - chain.b0)), end: short(back.act(chain.c - chain.c0)))
        // Both go at one pace, or the bones would not fit in between.
        let grows = max(simd_length(wish.middle) - simd_length(limb.offset.middle.value), simd_length(wish.end) - simd_length(limb.offset.end.value))
        let share = min(max(grows / 1.5 + 0.5, 0), 1), stiffness = isFresh ? 1000 : Self.easing + (Self.stiffness - Self.easing) * share
        limb.offset.middle.settle(on: wish.middle, stiffness: stiffness, deltaTime: Float(deltaTime))
        limb.offset.end.settle(on: wish.end, stiffness: stiffness, deltaTime: Float(deltaTime))
        guard max(simd_length(limb.offset.middle.value), simd_length(limb.offset.end.value)) > 0.03 else {
            (chain.b, chain.c) = (chain.b0, chain.c0)
            return
        }
        chain.b = chain.b0 + frame.act(limb.offset.middle.value)
        // What has to stay where it is stays there at once.
        chain.c = chain.c0 + frame.act(limb.offset.end.value) * chain.freedom
        for _ in 0..<2 { chain.keepLengths() }

        let a = chain.a, upper = chain.b0 - a, lower = chain.c0 - chain.b0
        guard chain.upper > 0.01, chain.lower > 0.01, simd_distance(chain.b, a) > 0.01, simd_distance(chain.b, chain.c) > 0.01 else { return }
        let upperTurn = simd_quatf(from: simd_normalize(upper), to: simd_normalize(chain.b - a))
        let lowerTurn = simd_quatf(from: simd_normalize(upperTurn.act(lower)), to: simd_normalize(chain.c - chain.b)) * upperTurn
        let parent = limb.root.parent?.presentation.simdWorldOrientation ?? simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        let end = limb.end.presentation.simdWorldOrientation
        let newUpper = upperTurn * limb.root.presentation.simdWorldOrientation, newLower = lowerTurn * limb.middle.presentation.simdWorldOrientation
        limb.writer.write([(limb.root, parent.inverse * newUpper), (limb.middle, newUpper.inverse * newLower), (limb.end, newLower.inverse * end)])
    }

    /// Forgets the last pose, for when the pet is put somewhere else.
    func reset() {
        for i in 0..<2 {
            arms[i].offset = (Glide(), Glide())
            legs[i].offset = (Glide(), Glide())
        }
        (ways, newWays, isFresh) = ([:], [:], true)
    }
}
