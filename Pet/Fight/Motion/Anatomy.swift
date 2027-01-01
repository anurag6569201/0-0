import simd

/// What the joints of a body do, measured the way a doctor does it.
///
/// Every character has the same skeleton, and its bones are turned the same way, so one description fits all of them. Everything starts
/// from standing upright with the arms out to the sides and the palms down. From there each joint is described by three angles in
/// radians. For the parts that point somewhere, the upper arm and the thigh, it is the direction and how far it is turned about itself.
nonisolated struct Anatomy: Sendable {
    /// For every bone, how it is turned in that stance, with arms and legs perfectly straight.
    private let neutral: [simd_quatf]

    /// The one for everybody. Nil when the characters are not there.
    static let shared: Anatomy? = MotionLoader.rig(for: .jackie).map(Anatomy.init)

    /// `rig` is the first character's, the one all recordings are made for.
    init(_ rig: Rig) {
        var neutral = rig.rest
        for side in Side.allCases {
            let out = simd_float3(side.sign, 0, 0)
            for (bone, next, way) in [(side.arm, side.foreArm, out), (side.foreArm, side.hand, out), (side.upLeg, side.leg, -.up), (side.leg, side.foot, -.up)] {
                let rest = rig.rest[bone.rawValue]
                neutral[bone.rawValue] = simd_quatf(from: rest.act(rig.offsets[next.rawValue]).unit(or: way), to: way) * rest
            }
        }
        self.neutral = neutral
    }

    /// How a bone is turned against the one before it, seen along the axes of an upright body.
    func turn(of bone: Bone, _ pose: Pose) -> simd_quatf {
        guard let parent = bone.parent else { return pose[bone] * neutral[bone.rawValue].inverse }
        return neutral[parent.rawValue] * pose[bone] * neutral[bone.rawValue].inverse
    }

    /// The other way round: what the pose has to say for a bone to be turned like this.
    func pose(_ turn: simd_quatf, of bone: Bone) -> simd_quatf {
        guard let parent = bone.parent else { return turn * neutral[bone.rawValue] }
        return neutral[parent.rawValue].inverse * turn * neutral[bone.rawValue]
    }

    /// Three angles, and what they mean depends on the joint. See `angles(of:_:)`.
    typealias Angles = simd_float3

    /// - The back, the neck and the head: bent forward, bent to the left, turned to the left.
    /// - The shoulder blade: forward, up, turned about itself.
    /// - The elbow and the knee: bent, off to the side, turned about the long axis.
    /// - The hand: bent towards the palm, towards the little finger, turned about the long axis.
    /// - The foot and the toes: pulled up, sole turned inwards, pointing outwards.
    func angles(of bone: Bone, _ turn: simd_quatf) -> Angles {
        switch bone {
        case .hips, .spine, .spine1, .spine2, .neck, .head:
            let yaw = Self.twist(turn, .up), lean = (turn * simd_quatf(angle: -yaw, axis: .up)).spin
            return Angles(lean.x, -lean.z, yaw)
        case .leftShoulder, .rightShoulder, .leftForeArm, .rightForeArm, .leftHand, .rightHand:
            let sign: Float = [.leftShoulder, .leftForeArm, .leftHand].contains(bone) ? 1 : -1
            let way = turn.act(simd_float3(sign, 0, 0))
            if bone == .leftHand || bone == .rightHand {
                // The palm goes round with the forearm, and only then the wrist bends. Towards the palm is down when the arm is held out.
                let roll = Self.twist(turn, .init(1, 0, 0)), own = simd_quatf(angle: -roll, axis: .init(1, 0, 0)).act(way)
                return Angles(atan2(-own.y, own.x * sign), asin(min(max(-own.z, -1), 1)), roll)
            }
            let ahead = atan2(way.z, way.x * sign), up = asin(min(max(way.y, -1), 1))
            let swing = simd_quatf(angle: -sign * ahead, axis: .up) * simd_quatf(angle: sign * up, axis: .ahead)
            return Angles(ahead, up, Self.twist(swing.inverse * turn, .init(1, 0, 0)))
        case .leftLeg, .rightLeg:
            let sign: Float = bone == .leftLeg ? 1 : -1, way = turn.act(-.up), bend = atan2(-way.z, -way.y), aside = asin(min(max(way.x, -1), 1))
            let swing = simd_quatf(angle: bend, axis: .init(1, 0, 0)) * simd_quatf(angle: aside, axis: .ahead)
            return Angles(bend, aside * sign, Self.twist(swing.inverse * turn, .up) * sign)
        case .leftFoot, .rightFoot, .leftToe, .rightToe:
            let sign: Float = bone == .leftFoot || bone == .leftToe ? 1 : -1, front = turn.act(.ahead), yaw = atan2(front.x, front.z), pitch = -asin(min(max(front.y, -1), 1))
            let rest = simd_quatf(yaw: yaw, pitch: pitch).inverse * turn, side = rest.act(simd_float3(1, 0, 0))
            return Angles(-pitch, -atan2(side.y, side.x) * sign, yaw * sign)
        case .leftArm, .rightArm, .leftUpLeg, .rightUpLeg:
            return .zero
        }
    }

    /// Where an upper arm points, seen from the chest, or a thigh, seen from the hips, and how far it is turned about itself. Both as on
    /// the left side: x is outwards.
    func direction(of bone: Bone, _ turn: simd_quatf) -> (way: simd_float3, twist: Float) {
        let isArm = bone == .leftArm || bone == .rightArm, isLeft = bone == .leftArm || bone == .leftUpLeg
        let seen = isLeft ? turn : turn.mirrored, rest: simd_float3 = isArm ? simd_float3(1, 0, 0) : -.up, way = seen.act(rest)
        let swing = simd_quatf(from: rest, to: way)
        return (way, Self.twist(swing.inverse * seen, rest))
    }

    /// How far a turn goes about an axis.
    static func twist(_ turn: simd_quatf, _ axis: simd_float3) -> Float {
        let v = turn.vector, along = simd_dot(simd_float3(v.x, v.y, v.z), axis)
        return Ease.wrap(2 * atan2(along, v.w))
    }

    /// The upper arm seen from the chest, with the shoulder blade in between.
    func armInChest(_ side: Side, _ pose: Pose) -> simd_quatf { turn(of: side.shoulder, pose) * turn(of: side.arm, pose) }

    // MARK: How far they go

    private static func degrees(_ x: Float) -> Float { x * .pi / 180 }

    /// How far one joint of the back or the neck leans to each side and turns, in degrees.
    private struct Lean {
        let ahead, back, aside, turn: Float
        /// 1 is exactly as far as it goes.
        func strain(_ a: Angles) -> Float {
            let x = a.x / Anatomy.degrees(a.x > 0 ? ahead : back), z = a.y / Anatomy.degrees(aside)
            return max((x * x + z * z).squareRoot(), abs(a.z) / Anatomy.degrees(turn))
        }
        func limit(_ q: simd_quatf) -> simd_quatf {
            let yaw = Anatomy.twist(q, .up), lean = (q * simd_quatf(angle: -yaw, axis: .up)).spin
            let x = lean.x / Anatomy.degrees(lean.x > 0 ? ahead : back), z = lean.z / Anatomy.degrees(aside), size = (x * x + z * z).squareRoot(), most = Anatomy.degrees(turn)
            guard size > Anatomy.soft || abs(yaw) > most * Anatomy.soft else { return q }
            return simd_quatf(spin: lean * (size > 1e-4 ? Anatomy.ease(size) / size : 1)) * simd_quatf(angle: Anatomy.ease(abs(yaw) / most) * most * (yaw < 0 ? -1 : 1), axis: .up)
        }
    }

    /// Up to this share of the way a joint moves freely. From there on it gets harder and harder, as ligaments do, and nothing jerks.
    private static let soft: Float = 0.88
    /// The share of the limit that is left of a wish. Never more than 1.
    private static func ease(_ x: Float) -> Float { x <= soft ? x : soft + (1 - soft) * tanh((x - soft) / (1 - soft)) }
    private static func ease(_ x: Float, _ low: Float, _ high: Float) -> Float {
        let low = degrees(low), high = degrees(high), middle: Float = low < 0 && high > 0 ? 0 : (low + high) / 2
        return x >= middle ? middle + (high - middle) * ease((x - middle) / (high - middle)) : middle - (middle - low) * ease((middle - x) / (middle - low))
    }

    // What somebody can do who trains for it. The usual numbers come from the CDC's study of normal joints (Soucie and others, 2011) and
    // NASA's standard 3001, table E.3-1. Together the back leans 105 degrees forward, 50 back and 50 to the side, and turns 50.
    private static let back: [(bone: Bone, limit: Lean, share: Float)] = [
        (.spine, Lean(ahead: 48, back: 24, aside: 22, turn: 15), 0.42), (.spine1, Lean(ahead: 32, back: 15, aside: 16, turn: 18), 0.31), (.spine2, Lean(ahead: 27, back: 13, aside: 14, turn: 19), 0.27),
    ]
    /// 65 forward, 65 back, 42 to the side, and 78 to look over the shoulder.
    private static let neck: [(bone: Bone, limit: Lean, share: Float)] = [(.neck, Lean(ahead: 30, back: 30, aside: 20, turn: 36), 0.46), (.head, Lean(ahead: 36, back: 36, aside: 23, turn: 44), 0.54)]

    /// Around which way a limb points most freely, and how far from there it still goes: an outline of places on a ball.
    private struct Cone {
        let centre: simd_float3
        private let side: simd_float3, top: simd_float3
        private let table: [Float]

        /// `edge` are directions it just about reaches, in order round the outside.
        init(_ centre: simd_float3, _ edge: [simd_float3]) {
            self.centre = simd_normalize(centre)
            side = simd_normalize(simd_cross(.up, self.centre))
            top = simd_cross(self.centre, side)
            var known: [(Float, Float)] = []
            for way in edge.map(simd_normalize) { known.append((atan2(simd_dot(way, top), simd_dot(way, side)), acos(min(max(simd_dot(way, self.centre), -1), 1)))) }
            known.sort { $0.0 < $1.0 }
            let all = known.map { ($0.0 - 2 * .pi, $0.1) } + known + known.map { ($0.0 + 2 * .pi, $0.1) }
            table = (0..<72).map { n in
                let at = -Float.pi + 2 * .pi * Float(n) / 72, k = all.firstIndex { $0.0 > at } ?? 1, (a, b) = (all[k - 1], all[k]), t = (at - a.0) / max(b.0 - a.0, 1e-4)
                return a.1 + (b.1 - a.1) * Ease.soft(t)
            }
        }

        private func most(_ way: simd_float3) -> Float {
            let at = (atan2(simd_dot(way, top), simd_dot(way, side)) + .pi) / (2 * .pi) * 72, n = Int(at) % 72, t = at - at.rounded(.down)
            return table[n] + (table[(n + 1) % 72] - table[n]) * t
        }
        func strain(_ way: simd_float3) -> Float { acos(min(max(simd_dot(way, centre), -1), 1)) / most(way) }
        /// The nearest it gets.
        func limit(_ way: simd_float3) -> simd_float3 {
            let angle = acos(min(max(simd_dot(way, centre), -1), 1)), most = most(way), share = angle / most
            guard share > Anatomy.soft else { return way }
            let out = (way - centre * simd_dot(way, centre)).unit(or: top), goal = Anatomy.ease(share) * most
            return centre * cos(goal) + out * sin(goal)
        }
    }

    /// Seen from the chest, as on the left side: x is outwards. The arm goes all the way up and a good way across, but behind the back
    /// only down low.
    private static let arm = Cone(simd_float3(0.62, -0.12, 0.78), [
        (0, 1, -0.17), (0.45, 0.88, -0.35), (0.8, 0.45, -0.52), (0.77, 0.06, -0.64), (0.52, -0.27, -0.81), (0.1, -0.38, -0.92), (-0.3, -0.68, -0.67), (-0.42, -0.9, -0.1), (-0.66, -0.72, 0.28), (-0.78, -0.3, 0.56), (-0.8, 0.15, 0.58),
        (-0.66, 0.6, 0.44), (-0.34, 0.92, 0.16),
    ].map { simd_float3($0.0, $0.1, $0.2) })
    /// Seen from the hips. A trained kicker gets the thigh up to the chest and close to a right angle out to the side. A hip alone goes
    /// back about 20 degrees, but the pelvis tilts along with it, and this skeleton has no joint for that.
    private static let thigh = Cone(simd_float3(0.36, -0.52, 0.78), [
        (0, 0.76, 0.65), (0.5, 0.72, 0.48), (0.86, 0.42, 0.28), (0.99, 0.08, 0.0), (0.86, -0.36, -0.36), (0.42, -0.75, -0.51), (0, -0.82, -0.57), (-0.3, -0.84, -0.45), (-0.48, -0.88, 0.02), (-0.6, -0.55, 0.58), (-0.52, 0, 0.85), (-0.3, 0.5, 0.81),
    ].map { simd_float3($0.0, $0.1, $0.2) })

    /// Which way the forearm folds when nothing turns the upper arm: forward when it hangs or is held out to the side, up when it points
    /// ahead, and towards the head when it is raised.
    private static func naturalFold(_ way: simd_float3) -> simd_float3 {
        let ahead = max(way.z, 0), high = max(way.y, 0)
        let wish = simd_float3(-0.16 - 0.55 * high, ahead + 0.2 * (1 - ahead) * (1 - high), (1 - ahead) * (1 - 1.6 * high))
        return (wish - way * simd_dot(wish, way)).unit(or: .up)
    }

    /// The angle from one direction to another as seen along `way`.
    private static func angle(from a: simd_float3, to b: simd_float3, about way: simd_float3) -> Float { atan2(simd_dot(simd_cross(a, b), way), simd_dot(a, b)) }

    /// How far the bone above a hinge has to turn so that the one below bends the way it can. `off` is the angle between the two planes.
    /// A joint that is nearly straight has no plane yet, and a few degrees of `play` are in every joint.
    private static func hinge(_ off: Float, bend: Float, play: Float) -> Float {
        let free = asin(min(sin(degrees(play)) / max(sin(min(bend, .pi / 2)), 1e-3), 1))
        return (off - min(max(off, -free), free)) * Ease.ramp(bend, 0.1, 0.3)
    }

    // MARK: Making a pose human

    /// How much of its way every kind of joint uses. Above 1 is more than it can.
    struct Strain: Sendable {
        var back: Float = 0, neck: Float = 0, arm: Float = 0, armTurn: Float = 0, elbow: Float = 0, elbowAside: Float = 0, forearm: Float = 0, wrist: Float = 0
        var thigh: Float = 0, thighTurn: Float = 0, knee: Float = 0, kneeAside: Float = 0, shinTurn: Float = 0, ankle: Float = 0, toes: Float = 0
        var worst: Float { all.reduce(0) { max($0, $1.1) } }
        var all: [(String, Float)] {
            [("back", back), ("neck", neck), ("arm", arm), ("arm turned", armTurn), ("elbow", elbow), ("elbow aside", elbowAside), ("forearm turned", forearm), ("wrist", wrist), ("thigh", thigh), ("thigh turned", thighTurn),
             ("knee", knee), ("knee aside", kneeAside), ("shin turned", shinTurn), ("ankle", ankle), ("toes", toes)]
        }
    }

    /// Gives a pose back the way a human body can take it. What is within reach stays as it is, and hands and feet stay where they are as
    /// long as that is possible. Only what no joint can do is taken back. Returns how much was asked of every joint.
    @discardableResult
    func settle(_ pose: inout Pose) -> Strain {
        var strain = Strain()
        // A turn that is not quite a turn any more would get worse each time.
        for i in 0..<Bone.count { pose[i] = simd_normalize(pose[i]) }
        helpHips(&pose)
        strain.back = share(&pose, Self.back)
        strain.neck = share(&pose, Self.neck)
        for side in Side.allCases {
            settleArm(side, &pose, &strain)
            settleLeg(side, &pose, &strain)
        }
        return strain
    }

    /// The pelvis helps a hip that has come to its end: it tilts along, and the back makes up for it. A kicker who gets the leg higher than
    /// a hip allows does it like this, and so does somebody who leans back on one leg.
    func helpHips(_ pose: inout Pose) {
        for side in Side.allCases {
            let isLeft = side == .left, thigh = turn(of: side.upLeg, pose), way = (isLeft ? thigh : thigh.mirrored).act(-.up), least = Self.thigh.limit(way)
            guard simd_distance_squared(least, way) > 1e-7 else { continue }
            let help = simd_quatf(spin: simd_quatf(from: way, to: least).spin.limited(to: Self.degrees(25))), tilt = isLeft ? help : help.mirrored
            pose[.hips] = self.pose(turn(of: .hips, pose) * tilt.inverse, of: .hips)
            for bone in [Bone.spine, .leftUpLeg, .rightUpLeg] { pose[bone] = self.pose(tilt * turn(of: bone, pose), of: bone) }
        }
    }

    /// How much is asked of the joints that decide where the elbow or the knee is. Up to 1 is fine.
    func strain(arm side: Side, _ pose: Pose) -> Float {
        var strain = Strain(), arm = arm(side, pose)
        arm.limit(&strain)
        return max(strain.arm, strain.armTurn, strain.elbow)
    }
    func strain(leg side: Side, _ pose: Pose) -> Float {
        var strain = Strain(), leg = leg(side, pose)
        leg.limit(&strain)
        return max(strain.thigh, strain.thighTurn, strain.knee)
    }

    /// Only this leg, or only this arm.
    func settle(leg side: Side, _ pose: inout Pose) {
        var strain = Strain()
        settleLeg(side, &pose, &strain)
    }
    func settle(arm side: Side, _ pose: inout Pose) {
        var strain = Strain()
        settleArm(side, &pose, &strain)
    }

    func settled(_ clip: MotionClip) -> MotionClip {
        MotionClip(frames: clip.frames.map { frame in
            var pose = frame
            settle(&pose)
            return pose
        })
    }

    /// Nobody bends the back in a single place. What is too much for one joint goes to the others, and only what is too much for all of
    /// them is lost.
    private func share(_ pose: inout Pose, _ row: [(bone: Bone, limit: Lean, share: Float)]) -> Float {
        let turns = row.map { turn(of: $0.bone, pose) }, strain = zip(row, turns).map { $0.limit.strain(angles(of: .spine, $1)) }.max() ?? 0
        guard strain > Self.soft else { return strain }
        let whole = turns.reduce(simd_quatf.still) { $0 * $1 }.spin
        // The same bend spread over all of them the way vertebrae do it.
        let even = row.map { simd_quatf(spin: whole * $0.share) }, least = zip(row, even).map { $0.limit.strain(angles(of: .spine, $1)) }.max() ?? 0
        let much = least >= Self.soft ? 1 : min((strain - Self.soft) / max(strain - least, 1e-3), 1)
        for (n, one) in row.enumerated() { pose[one.bone] = self.pose(one.limit.limit(turns[n].toward(even[n], much)), of: one.bone) }
        return strain
    }

    private func settleArm(_ side: Side, _ pose: inout Pose, _ strain: inout Strain) {
        var arm = arm(side, pose)
        arm.limit(&strain)
        set(side, arm, &pose)
    }

    private func settleLeg(_ side: Side, _ pose: inout Pose, _ strain: inout Strain) {
        var leg = leg(side, pose)
        leg.limit(&strain)
        set(side, leg, &pose)
    }

    // MARK: An arm and a leg in the angles of their joints

    /// An arm the way a doctor describes it, as on the left side.
    struct Arm: Sendable {
        /// The shoulder blade: forward, up, and turned about itself.
        var blade: simd_float3
        /// Where the upper arm points, seen from the chest.
        var way: simd_float3
        /// How far it is turned about itself, counted from the way the forearm would fold by itself.
        var roll: Float
        var bend: Float
        var aside: Float
        /// How far the hand is turned. The forearm does most of it, and a wrist cannot.
        var turn: Float
        /// Towards the palm and towards the little finger.
        var wrist: simd_float2

        fileprivate mutating func limit(_ strain: inout Strain) {
            strain.arm = max(strain.arm, Anatomy.arm.strain(way))
            let least = Anatomy.arm.limit(way)
            if simd_distance_squared(least, way) > 1e-9 {
                // The whole arm comes back in one piece. How far it is turned means something else in another direction.
                let fold = simd_quatf(from: way, to: least).act(simd_quatf(angle: roll, axis: way).act(Anatomy.naturalFold(way)))
                way = least
                roll = Anatomy.angle(from: Anatomy.naturalFold(way), to: fold, about: way)
            }
            strain.armTurn = max(strain.armTurn, abs(roll) / Anatomy.degrees(105))
            roll = Anatomy.ease(roll, -105, 105)
            // The elbow bends up to where the muscles meet, and not backwards.
            strain.elbow = max(strain.elbow, bend / Anatomy.degrees(150))
            bend = bend > -0.02 ? Anatomy.ease(bend, 0, 150) : max(bend, -0.05)
            strain.elbowAside = max(strain.elbowAside, abs(aside) / Anatomy.degrees(9))
            aside = Anatomy.ease(aside, -9, 9)
            strain.forearm = max(strain.forearm, abs(turn) / Anatomy.degrees(88))
            turn = Anatomy.ease(turn, -86, 88)
            // The wrist goes in an oval: nobody can bend it all the way in two directions at once.
            let low: Float = wrist.x > 0 ? 74 : 80, wide: Float = wrist.y > 0 ? 38 : 24, size = simd_length(simd_float2(wrist.x / Anatomy.degrees(low), wrist.y / Anatomy.degrees(wide)))
            strain.wrist = max(strain.wrist, size)
            if size > Anatomy.soft { wrist *= Anatomy.ease(size) / size }
        }

        /// What has to be added to another arm to get this one.
        func away(from other: Arm) -> SIMD16<Float> {
            let swing = simd_quatf(from: other.way, to: way).spin
            return SIMD16(blade.x - other.blade.x, blade.y - other.blade.y, blade.z - other.blade.z, swing.x, swing.y, swing.z, roll - other.roll, bend - other.bend, aside - other.aside, turn - other.turn, wrist.x - other.wrist.x, wrist.y - other.wrist.y, 0, 0, 0, 0)
        }
        func adding(_ x: SIMD16<Float>) -> Arm {
            Arm(blade: blade + simd_float3(x[0], x[1], x[2]), way: simd_quatf(spin: simd_float3(x[3], x[4], x[5])).act(way), roll: roll + x[6], bend: bend + x[7], aside: aside + x[8], turn: turn + x[9], wrist: wrist + simd_float2(x[10], x[11]))
        }
    }

    /// A leg the same way.
    struct Leg: Sendable {
        /// Where the thigh points, seen from the hips, and how far it is turned outwards.
        var way: simd_float3
        var roll: Float
        /// The knee: bent, off to the side, and the shin turned against the thigh.
        var bend: Float
        var aside: Float
        var turn: Float
        /// Pulled up, sole inwards, pointing outwards.
        var foot: simd_float3
        var toe: simd_float3

        fileprivate mutating func limit(_ strain: inout Strain) {
            strain.thigh = max(strain.thigh, Anatomy.thigh.strain(way))
            let least = Anatomy.thigh.limit(way)
            if simd_distance_squared(least, way) > 1e-9 {
                let whole = simd_quatf(from: way, to: least) * simd_quatf(from: -.up, to: way) * simd_quatf(angle: roll, axis: .up)
                way = least
                roll = Anatomy.twist(simd_quatf(from: -.up, to: way).inverse * whole, .up)
            }
            // Toes out is easy, toes in is not.
            strain.thighTurn = max(strain.thighTurn, roll / Anatomy.degrees(78), -roll / Anatomy.degrees(45))
            roll = Anatomy.ease(roll, -45, 78)
            // Straight, or folded until the heel meets the thigh. Only a bent knee lets the shin turn a little.
            strain.knee = max(strain.knee, bend / Anatomy.degrees(152))
            bend = bend > -0.02 ? Anatomy.ease(bend, 0, 152) : max(bend, -0.05)
            strain.kneeAside = max(strain.kneeAside, abs(aside) / Anatomy.degrees(6))
            aside = Anatomy.ease(aside, -6, 6)
            let loose = 13 + 27 * Ease.ramp(bend, 0.15, 1.2), before = turn
            strain.shinTurn = max(strain.shinTurn, abs(turn) / Anatomy.degrees(loose))
            turn = Anatomy.ease(turn, -loose, loose)
            // What the shin cannot turn, the foot does as far as it goes.
            foot.z += before - turn
            strain.ankle = max(strain.ankle, max(foot.x / Anatomy.degrees(38), -foot.x / Anatomy.degrees(58), foot.y / Anatomy.degrees(36)), max(-foot.y / Anatomy.degrees(24), abs(foot.z) / Anatomy.degrees(34)))
            foot = simd_float3(Anatomy.ease(foot.x, -58, 38), Anatomy.ease(foot.y, -24, 36), Anatomy.ease(foot.z, -32, 36))
            strain.toes = max(strain.toes, toe.x / Anatomy.degrees(78), -toe.x / Anatomy.degrees(40))
            toe = simd_float3(Anatomy.ease(toe.x, -40, 78), Anatomy.ease(toe.y, -10, 10), Anatomy.ease(toe.z, -10, 10))
        }

        func away(from other: Leg) -> SIMD16<Float> {
            let swing = simd_quatf(from: other.way, to: way).spin, f = foot - other.foot, t = toe - other.toe
            return SIMD16(swing.x, swing.y, swing.z, roll - other.roll, bend - other.bend, aside - other.aside, turn - other.turn, f.x, f.y, f.z, t.x, t.y, t.z, 0, 0, 0)
        }
        func adding(_ x: SIMD16<Float>) -> Leg {
            Leg(way: simd_quatf(spin: simd_float3(x[0], x[1], x[2])).act(way), roll: roll + x[3], bend: bend + x[4], aside: aside + x[5], turn: turn + x[6], foot: foot + simd_float3(x[7], x[8], x[9]), toe: toe + simd_float3(x[10], x[11], x[12]))
        }
    }

    /// Takes an arm out of a pose. What the shoulder blade cannot do, the arm already does instead, and the upper arm is turned so that the
    /// elbow bends like a hinge. Neither moves a joint.
    func arm(_ side: Side, _ pose: Pose) -> Arm {
        let isLeft = side == .left, out = simd_float3(1, 0, 0)
        /// Everything as on the left side.
        func seen(_ q: simd_quatf) -> simd_quatf { isLeft ? q : q.mirrored }
        let blade = seen(turn(of: side.shoulder, pose)), a = angles(of: .leftShoulder, blade)
        let moved = simd_float3(Self.ease(a.x, -28, 38), Self.ease(a.y, -14, 55), Self.ease(a.z, -25, 25))
        var whole = blade * seen(turn(of: side.arm, pose)), fore = seen(turn(of: side.foreArm, pose))
        let fall = fore.act(out), off = Self.hinge(atan2(-fall.y, fall.z), bend: acos(min(max(fall.x, -1), 1)), play: 6)
        if abs(off) > 1e-4 {
            let roll = simd_quatf(angle: off, axis: out)
            whole = whole * roll
            fore = roll.inverse * fore
        }
        let way = simd_normalize(whole.act(out)), e = angles(of: .leftForeArm, fore), h = angles(of: .leftHand, seen(turn(of: side.hand, pose)))
        return Arm(blade: moved, way: way, roll: Self.angle(from: Self.naturalFold(way), to: whole.act(.ahead), about: way), bend: e.x, aside: e.y, turn: e.z + h.z, wrist: simd_float2(h.x, h.y))
    }

    func set(_ side: Side, _ arm: Arm, _ pose: inout Pose) {
        let isLeft = side == .left, out = simd_float3(1, 0, 0)
        let blade = simd_quatf(angle: -arm.blade.x, axis: .up) * simd_quatf(angle: arm.blade.y, axis: .ahead) * simd_quatf(angle: arm.blade.z, axis: out)
        let fold = simd_quatf(angle: arm.roll, axis: arm.way).act(Self.naturalFold(arm.way)), whole = simd_quatf(simd_float3x3(columns: (arm.way, simd_cross(fold, arm.way), fold)))
        let fore = simd_quatf(angle: -arm.bend, axis: .up) * simd_quatf(angle: arm.aside, axis: .ahead) * simd_quatf(angle: arm.turn * Self.forearmShare, axis: out)
        let hand = simd_quatf(angle: arm.turn * (1 - Self.forearmShare), axis: out) * simd_quatf(angle: -arm.wrist.x, axis: .ahead) * simd_quatf(angle: arm.wrist.y, axis: .up)
        for (bone, turn) in [(side.shoulder, blade), (side.arm, blade.inverse * whole), (side.foreArm, fore), (side.hand, hand)] { pose[bone] = simd_normalize(self.pose(isLeft ? turn : turn.mirrored, of: bone)) }
    }

    /// How much of the turning of a hand is already done by the bone of the forearm. The rest is left for the last stretch before the wrist.
    static let forearmShare: Float = 0.6

    func leg(_ side: Side, _ pose: Pose) -> Leg {
        let isLeft = side == .left, down = -simd_float3.up
        func seen(_ q: simd_quatf) -> simd_quatf { isLeft ? q : q.mirrored }
        var thigh = seen(turn(of: side.upLeg, pose)), shin = seen(turn(of: side.leg, pose))
        let fall = shin.act(down), off = Self.hinge(atan2(-fall.x, -fall.z), bend: acos(min(max(-fall.y, -1), 1)), play: 4)
        if abs(off) > 1e-4 {
            let roll = simd_quatf(angle: off, axis: .up)
            thigh = thigh * roll
            shin = roll.inverse * shin
        }
        let way = simd_normalize(thigh.act(down)), k = angles(of: .leftLeg, shin)
        return Leg(
            way: way, roll: Self.twist(simd_quatf(from: down, to: way).inverse * thigh, .up), bend: k.x, aside: k.y, turn: k.z,
            foot: angles(of: .leftFoot, seen(turn(of: side.foot, pose))), toe: angles(of: .leftToe, seen(turn(of: side.toe, pose)))
        )
    }

    func set(_ side: Side, _ leg: Leg, _ pose: inout Pose) {
        let isLeft = side == .left
        let thigh = simd_quatf(from: -.up, to: leg.way) * simd_quatf(angle: leg.roll, axis: .up)
        let shin = simd_quatf(angle: leg.bend, axis: .init(1, 0, 0)) * simd_quatf(angle: leg.aside, axis: .ahead) * simd_quatf(angle: leg.turn, axis: .up)
        let foot = simd_quatf(yaw: leg.foot.z, pitch: -leg.foot.x) * simd_quatf(angle: -leg.foot.y, axis: .ahead), toe = simd_quatf(yaw: leg.toe.z, pitch: -leg.toe.x) * simd_quatf(angle: -leg.toe.y, axis: .ahead)
        for (bone, turn) in [(side.upLeg, thigh), (side.leg, shin), (side.foot, foot), (side.toe, toe)] { pose[bone] = simd_normalize(self.pose(isLeft ? turn : turn.mirrored, of: bone)) }
    }
}

/// A limb in the angles of its joints.
nonisolated protocol JointAngles: Sendable {
    /// What has to be added to another one to get this one, in radians.
    func away(from other: Self) -> SIMD16<Float>
    func adding(_ x: SIMD16<Float>) -> Self
}
nonisolated extension Anatomy.Arm: JointAngles {}
nonisolated extension Anatomy.Leg: JointAngles {}

/// A limb that gets going and stops as quickly as a limb can, whatever is asked of it. A punch is well below that, so it is never held up.
/// It matters when something else begins while a hand is behind the back, for one.
nonisolated struct Calm<Limb: JointAngles>: Sendable {
    private var last: Limb?
    private var speed: Float = 0
    /// The most it turns in a sixtieth of a second, and how much more than in the one before. In radians, over all its joints.
    private static var most: Float { 0.62 }
    private static var pull: Float { 0.15 }

    /// Where the limb is now, on its way to `goal`. Nil when it is there.
    mutating func follow(_ goal: Limb, deltaTime dt: Float) -> Limb? {
        guard let last else { self.last = goal; speed = 0; return nil }
        let time = max(dt * 60, 0.05), way = goal.away(from: last), far = way.size, most = min(Self.most, speed + Self.pull * time, (2 * Self.pull * far).squareRoot() + 0.04) * time
        speed = min(far, most) / time
        guard far > most else { self.last = goal; return nil }
        let now = last.adding(way * (most / far))
        self.last = now
        return now
    }

    mutating func reset() { last = nil }
}

nonisolated extension SIMD16<Float> {
    /// How long it is, over everything in it.
    var size: Float { (self * self).sum().squareRoot() }
}
