import simd

/// A body that has lost its footing. Weight, speed and the floor decide how it comes down.
///
/// The body is a set of points held together by bones, and the joints only bend as far as they can. Muscles that still
/// work pull it into a pose that breaks the fall. Without them it just drops.
nonisolated struct Ragdoll: Sendable {
    private enum P: Int, CaseIterable {
        case hipL, hipR, pelvis, waist, neck, shoulderL, shoulderR, head, crown, elbowL, elbowR, fistL, fistR, kneeL, kneeR, ankleL, ankleR, toeL, toeR
    }
    private static let count = 19

    private struct Link: Sendable {
        let a, b: Int
        let least, most: Float
        var give: Float = 1
    }

    private var place = InlineArray<19, simd_float3>(repeating: .zero)
    private var speed = InlineArray<19, simd_float3>(repeating: .zero)
    private var hinges = InlineArray<4, simd_float3>(repeating: .zero)
    private let links: [Link]
    private let radius: [Float]
    private let size: Float
    /// Where the arms, legs and head want to be, as seen from the chest or the hips.
    private let wish: [simd_float3]
    private(set) var time: Float = 0
    /// Time that has passed but is not worked out yet.
    private var owed: Float = 0
    private(set) var stillFor: Float = 0
    /// Seconds since the back or the chest met the floor.
    private var sinceFloor: Float?
    /// How much of the muscles is left at the start, and how quickly that fades.
    private let tone: Float
    private let fading: Float
    /// Set when the body meets the floor, with the speed it had.
    private(set) var impact: (place: simd_float3, speed: Float)?

    /// 1 for a point that moves easily.
    private static let ease: [Float] = [0.5, 0.5, 0.3, 0.35, 0.4, 0.6, 0.6, 0.7, 0.9, 1, 1, 1.5, 1.5, 0.8, 0.8, 1.1, 1.1, 1.7, 1.7]

    private static let weight: Float = ease.reduce(0) { $0 + 1 / $1 }

    private static func points(_ body: Body, _ rig: Rig) -> [simd_float3] {
        [
            body.place(.leftUpLeg), body.place(.rightUpLeg), body.place(.hips), body.place(.spine1), body.place(.neck), body.place(.leftArm), body.place(.rightArm),
            body.place(.head), body.place(rig.crown), body.place(.leftForeArm), body.place(.rightForeArm), body.place(rig.fists[0]), body.place(rig.fists[1]),
            body.place(.leftLeg), body.place(.rightLeg), body.place(.leftFoot), body.place(.rightFoot), body.place(.leftToe), body.place(.rightToe),
        ]
    }

    /// Takes over from a moving body, with the speed every part of it has. `velocity` comes on top for the whole body, and
    /// `tone` from 0 to 1 says how much it still resists.
    init(_ body: Body, before: Body, rig: Rig, root: simd_float3, rootBefore: simd_float3, yaw: Float, velocity: simd_float3, tone: Float, fading: Float, deltaTime: Float) {
        let turn = simd_quatf(angle: yaw, axis: .up), size = rig.size
        let now = Self.points(body, rig), last = Self.points(before, rig)
        for i in 0..<Self.count {
            place[i] = root + turn.act(now[i]) * size
            let old = rootBefore + turn.act(last[i]) * size
            speed[i] = ((place[i] - old) / max(deltaTime, 1e-4)).limited(to: 420) * 0.8 + velocity
        }
        self.size = size
        self.tone = tone
        self.fading = fading

        // Every bone keeps the length it has when standing at rest.
        var rest = Pose()
        for bone in Bone.allCases { rest[bone] = bone.parent.map { rig.rest[$0.rawValue].inverse * rig.rest[bone.rawValue] } ?? rig.rest[0] }
        rest.hips = rig.places[0]
        let r = Self.points(Body(rig, rest), rig)
        var links: [Link] = []
        func link(_ a: P, _ b: P, _ least: Float = 1, _ most: Float = 1, give: Float = 1) {
            let length = simd_distance(r[a.rawValue], r[b.rawValue]) * size
            links.append(Link(a: a.rawValue, b: b.rawValue, least: length * least, most: length * most, give: give))
        }
        func fold(_ a: P, _ b: P, over joint: P, _ least: Float, _ most: Float) {
            let length = (simd_distance(r[a.rawValue], r[joint.rawValue]) + simd_distance(r[joint.rawValue], r[b.rawValue])) * size
            links.append(Link(a: a.rawValue, b: b.rawValue, least: length * least, most: length * most))
        }
        link(.hipL, .hipR); link(.hipL, .pelvis); link(.hipR, .pelvis)
        link(.pelvis, .waist); link(.hipL, .waist, 0.88, 1.1); link(.hipR, .waist, 0.88, 1.1)
        link(.waist, .neck, 0.94, 1.02); link(.waist, .shoulderL, 0.9, 1.1); link(.waist, .shoulderR, 0.9, 1.1)
        link(.neck, .shoulderL); link(.neck, .shoulderR); link(.shoulderL, .shoulderR, 0.94, 1.02)
        link(.pelvis, .neck, 0.84, 1.01)
        link(.hipL, .shoulderL, 0.76, 1.08); link(.hipR, .shoulderR, 0.76, 1.08); link(.hipL, .shoulderR, 0.78, 1.08); link(.hipR, .shoulderL, 0.78, 1.08)
        link(.neck, .head); link(.head, .crown); link(.neck, .crown, 0.86, 1.01)
        link(.head, .shoulderL, 0.86, 1.14); link(.head, .shoulderR, 0.86, 1.14); link(.crown, .shoulderL, 0.74, 1.18); link(.crown, .shoulderR, 0.74, 1.18)
        link(.shoulderL, .elbowL); link(.shoulderR, .elbowR); link(.elbowL, .fistL); link(.elbowR, .fistR)
        fold(.shoulderL, .fistL, over: .elbowL, 0.42, 0.985); fold(.shoulderR, .fistR, over: .elbowR, 0.42, 0.985)
        link(.hipL, .kneeL); link(.hipR, .kneeR); link(.kneeL, .ankleL); link(.kneeR, .ankleR)
        fold(.hipL, .ankleL, over: .kneeL, 0.42, 0.99); fold(.hipR, .ankleR, over: .kneeR, 0.42, 0.99)
        link(.ankleL, .toeL); link(.ankleR, .toeR); link(.kneeL, .toeL, 0.84, 1.06); link(.kneeR, .toeR, 0.84, 1.06)
        // What would pass through each other keeps apart.
        for (a, b, gap) in [
            (P.kneeL, P.kneeR, Float(13)), (.ankleL, .ankleR, 10), (.kneeL, .ankleR, 10), (.kneeR, .ankleL, 10), (.elbowL, .waist, 17), (.elbowR, .waist, 17),
            (.fistL, .waist, 14), (.fistR, .waist, 14), (.fistL, .pelvis, 15), (.fistR, .pelvis, 15), (.fistL, .neck, 12), (.fistR, .neck, 12), (.fistL, .head, 13), (.fistR, .head, 13),
            (.elbowL, .neck, 15), (.elbowR, .neck, 15), (.fistL, .fistR, 9), (.kneeL, .waist, 24), (.kneeR, .waist, 24), (.kneeL, .neck, 34), (.kneeR, .neck, 34)
        ] { links.append(Link(a: a.rawValue, b: b.rawValue, least: gap * size, most: 1e6, give: 0.6)) }
        // Whatever is closer together than that already may stay so, or it would be flung apart.
        let start = place
        self.links = links.map { link in
            let now = simd_distance(start[link.a], start[link.b])
            return link.least == link.most ? link : Link(a: link.a, b: link.b, least: min(link.least, now * 0.98), most: max(link.most, now * 1.02), give: link.give)
        }
        let trunk = max(rig.shape.limbs["UpLeg"]?.first ?? 7, 6)
        radius = [
            trunk * 0.9, trunk * 0.9, 10.5, 9.5, 8.5, 7, 7, 7, 4, rig.radius(of: .leftForeArm, 0), rig.radius(of: .rightForeArm, 0), 3.4, 3.4,
            rig.radius(of: .leftLeg, 0), rig.radius(of: .rightLeg, 0), 5, 5, 2.6, 2.6,
        ].map { $0 * size }

        // Arms out to break the fall and the chin drawn in. The legs trail along, one a little more bent than the other.
        var brace = BodyPlan(
            left: BodyPlan.Hand(place: simd_float3(34, -22, 12), elbow: 0.9, roll: 0.8, grip: 0.3), right: BodyPlan.Hand(place: simd_float3(-36, -18, 6), elbow: 0.9, roll: 0.8, grip: 0.3),
            leftFoot: BodyPlan.Foot(place: simd_float3(14, 6, 24), yaw: 0.25), rightFoot: BodyPlan.Foot(place: simd_float3(-13, 0, 6), yaw: -0.25)
        )
        brace.hips.y = -9
        brace.chest.y = 0.12
        brace.head.y = 0.5
        let held = Self.points(Body(rig, brace.pose(rig)), rig).map { $0 * size }
        let upper = Self.frame(held[5] - held[6], held[4] - held[3]).inverse, lower = Self.frame(held[0] - held[1], held[2] - (held[0] + held[1]) / 2).inverse
        wish = held.indices.map { i in i >= P.kneeL.rawValue ? lower.act(held[i] - held[2]) : upper.act(held[i] - held[4]) }
        for i in 0..<Self.count { place[i].y = max(place[i].y, radius[i]) }
        settleHinges()
    }

    /// A frame with its left along `left` and its top as near as it gets to `up`.
    private static func frame(_ left: simd_float3, _ up: simd_float3) -> simd_quatf {
        let x = left.unit(or: simd_float3(1, 0, 0)), y = (up - x * simd_dot(up, x)).unit(or: .up)
        return simd_quatf(simd_float3x3(columns: (x, y, simd_cross(x, y))))
    }

    private func at(_ p: P) -> simd_float3 { place[p.rawValue] }
    private var chestFrame: simd_quatf { Self.frame(at(.shoulderL) - at(.shoulderR), at(.neck) - at(.waist)) }
    private var hipFrame: simd_quatf { Self.frame(at(.hipL) - at(.hipR), (at(.pelvis) - (at(.hipL) + at(.hipR)) / 2) + (at(.waist) - at(.pelvis)) * 0.5) }

    var hips: simd_float3 { at(.pelvis) }
    var chest: simd_float3 { (at(.neck) + at(.waist)) / 2 }
    /// True with the face up.
    var isOnBack: Bool { chestFrame.act(.ahead).y > 0 }
    /// From the hips towards the head, along the floor.
    var lie: simd_float3 { (at(.neck) - at(.pelvis)).flat.unit(or: .ahead) }
    /// Down for good. Arms and legs may still be settling.
    var isAtRest: Bool { stillFor > 0.08 || sinceFloor ?? 0 > 0.3 || time > 2 }

    /// Pushes the body where it was hit.
    mutating func push(at spot: simd_float3, _ change: simd_float3, reach: Float = 34) {
        for i in 0..<Self.count {
            let far = simd_distance(place[i], spot)
            speed[i] += change * exp(-far * far / (reach * reach))
        }
    }

    /// Carries everything along, for something that pulls or blows.
    mutating func accelerate(_ change: simd_float3) { for i in 0..<Self.count { speed[i] += change } }

    /// `walls` are how far the body can go back and forth, and `lane` from side to side.
    mutating func advance(gravity: Float = 981, walls: ClosedRange<Float>, lane: Float = 90, deltaTime: Float) {
        time += deltaTime
        impact = nil
        // Always in steps of the same length. Shorter ones would turn every small correction into a kick, just when time is slowed down.
        let dt: Float = 1.0 / 480
        owed += deltaTime
        let steps = min(Int(owed / dt), 12)
        owed -= Float(steps) * dt
        // Once the back is on the floor the fight goes out of the muscles, and the floor takes up what speed is left.
        let limp = sinceFloor.map { exp(-$0 / 0.07) } ?? 1, strength = tone * exp(-time / max(fading, 0.01)) * limp, drag: Float = sinceFloor == nil ? 0.4 : 3.2
        if let sinceFloor { self.sinceFloor = sinceFloor + deltaTime }
        for _ in 0..<steps {
            var old = place
            for i in 0..<Self.count {
                speed[i].y -= gravity * dt
                speed[i] *= exp(-drag * dt)
                place[i] += speed[i] * dt
            }
            if strength > 0.01 {
                let upper = chestFrame, lower = hipFrame, arms = 1 - exp(-strength * 24 * dt), legs = 1 - exp(-strength * 9 * dt), chestAt = at(.neck), hipsAt = at(.pelvis)
                var moved = simd_float3.zero
                for i in P.head.rawValue..<Self.count {
                    let isLeg = i >= P.kneeL.rawValue, want = (isLeg ? hipsAt : chestAt) + (isLeg ? lower : upper).act(wish[i]), change = ((want - place[i]) * (isLeg ? legs : arms)).limited(to: 210 * dt)
                    place[i] += change
                    // They bend the limbs, but they do not throw them.
                    old[i] += change
                    moved += change / Self.ease[i]
                }
                // Muscles cannot push off from thin air: what the limbs gain, the rest of the body loses.
                let back = moved / Self.weight
                for i in 0..<Self.count { place[i] -= back; old[i] -= back }
            }
            for _ in 0..<5 {
                for link in links {
                    hold(link)
                }
                bendTheRightWay()
                for i in 0..<Self.count {
                    place[i].y = max(place[i].y, radius[i])
                    place[i].z = min(max(place[i].z, walls.lowerBound + radius[i]), walls.upperBound - radius[i])
                    place[i].x = min(max(place[i].x, -lane), lane)
                }
            }
            // What stands or lies on the floor carries the weight, and that is what holds it in place.
            var touching: Float = 0
            for i in 0..<Self.count where place[i].y <= radius[i] + 0.05 { touching += 1 }
            for i in 0..<Self.count {
                if place[i].y <= radius[i] + 0.05 {
                    let slide = (place[i] - old[i]).flat, press = gravity * dt + max(-speed[i].y, 0) * 0.5
                    place[i] -= slide * min(0.7 * press * Self.weight * Self.ease[i] / touching * dt / max(simd_length(slide), 1e-4), 1)
                    if speed[i].y < -90, speed[i].y < -(impact?.speed ?? 0), i <= P.crown.rawValue { impact = (place[i], -speed[i].y) }
                    if i >= P.pelvis.rawValue, i <= P.head.rawValue, sinceFloor == nil { sinceFloor = 0 }
                }
                let fell = speed[i].y
                speed[i] = ((place[i] - old[i]) / dt).limited(to: 1600)
                // Nothing throws a body back up once it is down.
                if sinceFloor != nil { speed[i].y = min(speed[i].y, 45) }
                // Flesh hardly bounces.
                if place[i].y <= radius[i] + 0.05 { speed[i].y = min(speed[i].y, max(-fell * 0.08, 0)) }
                old[i] = place[i]
            }
            calm(dt)
        }
        settleHinges()
        var fastest: Float = 0
        for i in 0..<Self.count { fastest = max(fastest, simd_length(speed[i])) }
        stillFor = fastest < 55 && sinceFloor != nil ? stillFor + deltaTime : 0
    }

    private mutating func hold(_ link: Link) {
        let way = place[link.b] - place[link.a], length = max(simd_length(way), 1e-4)
        guard length < link.least || length > link.most else { return }
        let goal = length < link.least ? link.least : link.most, a = Self.ease[link.a], b = Self.ease[link.b]
        let change = way * ((length - goal) / length * link.give / (a + b))
        place[link.a] += change * a
        place[link.b] -= change * b
    }

    /// Knees and elbows only bend one way, and that way turns along with the limb.
    private mutating func bendTheRightWay() {
        for (i, limb) in Self.limbs.enumerated() {
            let (root, joint, end) = limb, a = at(root), b = at(joint), c = at(end), line = c - a, along = line.unit(or: -.up)
            let push = simd_cross(along, hinges[i]), size = simd_length(push)
            guard size > 0.3 else { continue }
            let out = push / size, share = Ease.clamp(simd_dot(b - a, line) / max(simd_length_squared(line), 1)), depth = 0.5 - simd_dot(b - a - line * share, out)
            guard depth > 0 else { continue }
            let j = Self.ease[joint.rawValue], r = Self.ease[root.rawValue] * (1 - share), e = Self.ease[end.rawValue] * share
            let force = out * (depth * 0.5 / (j + r * (1 - share) + e * share))
            place[joint.rawValue] += force * j
            place[root.rawValue] -= force * r
            place[end.rawValue] -= force * e
        }
    }

    /// Joints are not free of friction, and flesh does not bounce.
    private mutating func calm(_ dt: Float) {
        let share = 1 - exp(-9 * dt)
        for (a, b) in Self.neighbours {
            // The heavier one hardly notices the lighter one.
            let middle = (speed[a] * Self.ease[b] + speed[b] * Self.ease[a]) / (Self.ease[a] + Self.ease[b])
            speed[a] += (middle - speed[a]) * share
            speed[b] += (middle - speed[b]) * share
        }
    }
    private static let neighbours: [(Int, Int)] = [
        (.pelvis, .waist), (.waist, .neck), (.neck, .head), (.head, .crown), (.shoulderL, .elbowL), (.shoulderR, .elbowR), (.elbowL, .fistL), (.elbowR, .fistR),
        (.hipL, .kneeL), (.hipR, .kneeR), (.kneeL, .ankleL), (.kneeR, .ankleR), (.ankleL, .toeL), (.ankleR, .toeR), (.pelvis, .neck),
    ].map { (a: P, b: P) in (a.rawValue, b.rawValue) }

    private static let limbs: [(P, P, P)] = [(.shoulderL, .elbowL, .fistL), (.shoulderR, .elbowR, .fistR), (.hipL, .kneeL, .ankleL), (.hipR, .kneeR, .ankleR)]

    /// Remembers which way each joint bends, for when it is straight.
    private mutating func settleHinges() {
        let hip = hipFrame, chest = chestFrame
        for (i, limb) in Self.limbs.enumerated() {
            let usual = i < 2 ? chest.act(simd_float3(0, i == 0 ? -1 : 1, 0)) : hip.act(simd_float3(1, 0, 0))
            let upper = (at(limb.1) - at(limb.0)).unit(or: -.up), lower = (at(limb.2) - at(limb.1)).unit(or: -.up), cross = simd_cross(upper, lower), sure = Ease.ramp(simd_length(cross), 0.03, 0.3)
            var last = hinges[i]
            if last == .zero { last = usual }
            let mixed = (cross.unit(or: last) * sure + last * (1 - sure)).unit(or: usual)
            hinges[i] = (mixed - upper * simd_dot(mixed, upper)).unit(or: usual)
        }
    }

    /// The pose that fits the points, seen from the floor under the hips with the body facing along z.
    func pose(_ rig: Rig, root: simd_float3) -> Pose {
        var pose = Pose()
        pose.hips = (at(.pelvis) - root) / size
        let rest = rig.places
        func place(_ bone: Bone) -> simd_float3 { rest[bone.rawValue] }
        let restHip = Self.frame(place(.leftUpLeg) - place(.rightUpLeg), (place(.hips) - (place(.leftUpLeg) + place(.rightUpLeg)) / 2) + (place(.spine1) - place(.hips)) * 0.5)
        let restChest = Self.frame(place(.leftArm) - place(.rightArm), place(.neck) - place(.spine1))
        let hip = hipFrame * restHip.inverse, chest = chestFrame * restChest.inverse
        pose[.hips] = hip * rig.rest[0]
        var body = Body(rig, pose)
        func set(_ bone: Bone, _ turn: simd_quatf) {
            pose[bone] = bone.parent.map { body.turn($0).inverse * turn } ?? turn
            body.update(rig, pose, from: bone.rawValue)
        }
        for (bone, share) in [(Bone.spine, Float(0.3)), (.spine1, 0.66), (.spine2, 1)] { set(bone, hip.toward(chest, share) * rig.rest[bone.rawValue]) }
        let skull = (at(.crown) - at(.head)).unit(or: .up), restSkull = rig.rest[Bone.head.rawValue].act(rig.crown.place).unit(or: .up)
        let head = simd_quatf(from: chest.act(restSkull), to: skull) * chest
        set(.neck, chest.toward(head, 0.5) * rig.rest[Bone.neck.rawValue])
        set(.head, head * rig.rest[Bone.head.rawValue])
        for side in Side.allCases {
            let (a, b, c) = Self.limbs[side.rawValue]
            set(side.shoulder, chest * rig.rest[side.shoulder.rawValue])
            BodyPlan.setArm(&pose, &body, rig, side, (at(b) - at(a)).unit(or: -.up), (at(c) - at(b)).unit(or: -.up), hinge: hinges[side.rawValue], palm: nil)
            let (d, e, f) = Self.limbs[side.rawValue + 2], toe = at(side == .left ? .toeL : .toeR)
            let hinge = hinges[side.rawValue + 2], restToe = rig.rest[side.foot.rawValue].act(rig.offsets[side.toe.rawValue]).unit(or: .ahead)
            let foot = BodyPlan.frame((toe - at(f)).unit(or: .ahead), hinge) * BodyPlan.frame(restToe, simd_float3(1, 0, 0)).inverse
            BodyPlan.setLeg(
                &pose, &body, rig, side, (at(e) - at(d)).unit(or: -.up), (at(f) - at(e)).unit(or: -.up), hinge: hinge,
                foot: foot * rig.rest[side.foot.rawValue], toe: foot * rig.rest[side.toe.rawValue]
            )
        }
        return pose
    }

    #if DEBUG
    /// Height and movement together. On its own a falling body can only lose it.
    var energy: Float {
        var sum: Float = 0
        for i in 0..<Self.count { sum += (simd_length_squared(speed[i]) / 2 + 981 * place[i].y) / Self.ease[i] }
        return sum / Self.weight / 981
    }
    #endif

    /// True numbers only. A solver that has lost its way must not take the match down with it.
    var isSound: Bool {
        for i in 0..<Self.count where !(place[i].x.isFinite && place[i].y.isFinite && place[i].z.isFinite) { return false }
        return true
    }
}
