import simd

/// Keeps bodies solid: arms, legs and whatever is in a hand stay out of one's own body and out of the other one's.
///
/// It works on a finished picture, after everything that decides the fight, so nothing depends on it and two Macs cannot disagree about it.
/// Where nothing overlaps it changes nothing. Where something does, the joints of the limb give way by as little as it takes, no further
/// than joints go, and a foot that carries somebody stays where it stands. What it has moved goes back gently once there is room again.
nonisolated final class SolidBodies {
    /// One body the way it is going to be drawn.
    struct Shown: Sendable {
        /// With left and right already swapped for somebody who faces left.
        var pose: Pose
        var place: simd_float3
        var turn: simd_quatf
        /// Whether the hands are closed, left and right.
        var fists = (left: true, right: true)
        /// Where the ends of firm limbs belong, if that is not where `pose` has them.
        var anchor: Pose?
        /// For both arms and both legs, how much their end has to stay where it is: 1 for a foot on the floor, 0 for one in the air.
        var firm = SIMD4<Float>(repeating: 0)
        /// How easily each of them gives way: little for a leg that kicks, a lot for the arms of somebody who falls.
        var ease = SIMD4<Float>(repeating: 1)
        /// A limb that is meant to get somewhere else than the pose takes it.
        var strike: Strike?
        var held: Held?
        /// Which side of the other one it is on: above zero is nearer to the viewer. Zero when there is nobody else.
        var side: Float = 0
    }

    /// Part of a body, and where it should be.
    struct Strike: Sendable {
        let bone: Bone
        /// As seen from the joint, in the axes of an upright body.
        let spot: simd_float3
        /// How far it still has to go on the stage.
        let way: simd_float3
        /// Stretched out far enough to meet the other one. Then it stops there.
        let isOut: Bool
        /// How much it goes by what it does now, and not by where it was in the last picture.
        let hold: Float
    }

    /// Something in a hand, which goes wherever the hand goes.
    struct Held: Sendable {
        let hand: Bone
        /// Places on its surface, seen from its middle, and how thick it is round them.
        let points: [simd_float3]
        let radius: Float
        /// Where it is on the stage, and how it is turned.
        var place: simd_float3
        var turn: simd_quatf
    }

    private final class Figure {
        let flesh: Flesh
        let rig: Rig
        let size: Float
        var places = [simd_float3](repeating: .zero, count: Bone.count), turns = [simd_quatf](repeating: .still, count: Bone.count)
        /// From the axes of an upright body to the stage, for every part.
        var frames = [simd_float3x3](repeating: matrix_identity_float3x3, count: Bone.count)
        /// What was changed in the last picture, joint by joint.
        var changes = [simd_quatf](repeating: .still, count: Bone.count)
        /// Where the pose alone has the ends of the limbs, and how they are turned there.
        var ends = [(place: simd_float3, turn: simd_quatf, tip: simd_quatf)](repeating: (.zero, .still, .still), count: 4)
        /// How deep the balls of each limb are in other parts of the same body when it just stands there. Cloth may do that.
        var slack: [Int: Float] = [:]
        var moved = SIMD4<Int32>(repeating: 0)
        /// The same as an axis whose length is the angle, and how quickly that changes. Only for `isGentle`.
        var glides = [(value: simd_float3, speed: simd_float3)](repeating: (.zero, .zero), count: Bone.count)
        /// Where the ends of the limbs were shown in the last picture, seen from where the pose had them.
        var offsets = [simd_float3](repeating: .zero, count: 4), shifts = [simd_float3](repeating: .zero, count: 4)
        /// Where the pose alone had them in the last picture, and how far they have gone since.
        var before = [simd_float3](repeating: .zero, count: 4), paces = SIMD4<Float>.zero
        var firm = SIMD4<Float>.zero, ease = SIMD4<Float>(repeating: 1)
        /// What is in a hand, seen from that hand: the points it touches things with, its middle and how it is turned.
        var held: (hand: Int, points: [simd_float3], radius: Float, place: simd_float3, turn: simd_quatf)?
        /// Where a limb that strikes should get to.
        var goal: simd_float3?
        /// Which way each ball got out of each thing in the last pictures, so that it keeps to that side.
        var ways: [Int: (way: simd_float3, age: Int)] = [:]
        /// How long each limb has been far away from where its pose has it, and so has to find a way round. From 0 to 1.
        var stuck = SIMD4<Float>(repeating: 0)
        private let upright: [simd_quatf]

        init(_ flesh: Flesh, _ rig: Rig, size: Float) {
            (self.flesh, self.rig, self.size) = (flesh, rig, size)
            upright = rig.rest.map(\.inverse)
        }

        func turnFrames(from first: Int, to last: Int) { for i in first...last { frames[i] = simd_float3x3(turns[i] * upright[i]) } }

        func pose(_ pose: Pose, _ place: simd_float3, _ turn: simd_quatf) {
            places[0] = place + turn.act(pose.hips) * size
            turns[0] = turn * pose[0]
            for i in 1..<Bone.count {
                let parent = SolidBodies.parents[i]
                places[i] = places[parent] + turns[parent].act(rig.offsets[i]) * size
                turns[i] = turns[parent] * pose[i]
            }
        }

        /// A place on a part, given along the axes of an upright body.
        func spot(_ bone: Int, _ q: simd_float3) -> simd_float3 { places[bone] + frames[bone] * q * size }

        /// Turns a joint and everything that hangs on it.
        func turn(_ joint: Int, by turn: simd_quatf) {
            let middle = places[joint], all = SolidBodies.hanging[joint], matrix = simd_float3x3(turn)
            for i in all {
                places[i] = middle + matrix * (places[i] - middle)
                turns[i] = turn * turns[i]
                frames[i] = matrix * frames[i]
            }
        }
    }

    // MARK: Which joints move what

    fileprivate static let parents: [Int] = Bone.allCases.map { $0.parent?.rawValue ?? 0 }
    /// For every joint, itself and all that hangs on it.
    fileprivate static let hanging: [[Int]] = Bone.allCases.map { bone in
        Bone.allCases.filter { other in var at: Bone? = other; while let now = at { if now == bone { return true }; at = now.parent }; return false }.map(\.rawValue)
    }
    /// The first joint of every limb: of the arms it is the one after the shoulder blade.
    private static let roots = [Bone.leftArm.rawValue, Bone.rightArm.rawValue, Bone.leftUpLeg.rawValue, Bone.rightUpLeg.rawValue]

    private enum Kind { case ball, elbow, knee }
    /// A joint that can give way for something further out, and how easily.
    private struct Joint { let bone: Int; let kind: Kind; let ease: Float }
    private static let joints: [[Joint]] = Bone.allCases.map { bone in
        var all: [Joint] = [], at: Bone? = bone
        while let now = at {
            switch now {
            case .leftHand, .rightHand: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.9))
            case .leftForeArm, .rightForeArm: all.append(Joint(bone: now.rawValue, kind: .elbow, ease: 1))
            case .leftArm, .rightArm: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 1))
            case .leftShoulder, .rightShoulder: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.05))
            case .leftToe, .rightToe, .leftFoot, .rightFoot: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.5))
            case .leftLeg, .rightLeg: all.append(Joint(bone: now.rawValue, kind: .knee, ease: 0.6))
            case .leftUpLeg, .rightUpLeg: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.5))
            default: break
            }
            at = now.parent
        }
        return all
    }
    /// The same for the back and the neck, which only give way to somebody else.
    private static let trunk: [[Joint]] = Bone.allCases.map { bone in
        var all: [Joint] = [], at: Bone? = bone
        while let now = at {
            switch now {
            case .head: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.5))
            case .neck: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.3))
            case .spine, .spine1, .spine2: all.append(Joint(bone: now.rawValue, kind: .ball, ease: 0.035))
            default: break
            }
            at = now.parent
        }
        return all
    }
    static func limb(of bone: Int) -> Int? {
        switch bone { case 7...9: 0; case 11...13: 1; case 14...17: 2; case 18...21: 3; default: nil }
    }

    // MARK: Every picture

    private let figures: [Figure]
    private let anatomy: Anatomy
    /// Gives way without a jolt at either end, for somebody who is looked at closely. Nobody yanks an arm away harder than they can.
    var isGentle = false
    /// How often it goes through everything that overlaps.
    var rounds = 7
    #if DEBUG
    /// What met what in the last picture, for tests: the limb, what it met, how deep it was the first time, and which way it went.
    var story: [String]?
    #endif

    /// `sizes` are for a stage that does not measure in centimetres of the real bodies.
    init(_ bodies: [(Flesh, Rig)], anatomy: Anatomy, sizes: [Float]? = nil) {
        figures = bodies.enumerated().map { Figure($1.0, $1.1, size: sizes?[$0] ?? $1.1.size) }
        self.anatomy = anatomy
        for figure in figures { measureSlack(figure) }
    }

    /// Forgets what it did, for when somebody is suddenly somewhere else.
    func reset() {
        for figure in figures {
            for i in 0..<Bone.count { (figure.changes[i], figure.glides[i]) = (.still, (.zero, .zero)) }
            for limb in 0..<4 { (figure.offsets[limb], figure.shifts[limb]) = (.zero, .zero) }
            figure.ways.removeAll()
            figure.stuck = .zero
        }
    }

    /// Something of one limb that may meet a part of the same body or of the other one.
    private struct Pair { let body: Int, limb: Int, ball: Int; let other: Int, part: Int; let slack: Float }

    /// `deltaTime` are the seconds since the last picture. Without them it starts afresh.
    func settle(_ shown: inout [Shown], deltaTime: Float?) {
        let keep = deltaTime.map { exp(-$0 * 13) } ?? 0
        for (b, figure) in figures.enumerated() where b < shown.count {
            let one = shown[b]
            (figure.firm, figure.ease) = (one.firm, one.ease)
            figure.pose(one.anchor ?? one.pose, one.place, one.turn)
            for limb in 0..<4 {
                let end = Self.roots[limb] + 2
                // A foot that has come down beside where it was meant to stays there until it is lifted again.
                // The pet's feet have a place of their own, on a window or on its edge, and go there at once.
                var last = keep > 0 ? figure.offsets[limb] : .zero
                if isGentle { last *= simd_float3(1, 0, 1) * exp(-(deltaTime ?? 1) * 30) }
                let far = simd_length(last), most = max(14, far - 250 * (deltaTime ?? 1))
                figure.ends[limb] = (figure.places[end] + (far > most ? last * (most / far) : last), figure.turns[end], limb > 1 ? figure.turns[end + 1] : .still)
                figure.offsets[limb] = figure.places[end]
                figure.paces[limb] = keep > 0 ? simd_distance(figure.places[end], figure.before[limb]) : 0
                figure.before[limb] = figure.places[end]
                let time = deltaTime ?? 1
                figure.stuck[limb] = min(max(figure.stuck[limb] + (far > 24 ? 9 : -6) * time, 0), 1)
            }
            figure.turnFrames(from: 0, to: Bone.count - 1)
            figure.held = one.held.map { held in
                let hand = held.hand.rawValue, back = figure.turns[hand].inverse, place = back.act(held.place - figure.places[hand]), turn = back * held.turn
                return (hand, held.points.map { place + turn.act($0) }, held.radius, place, turn)
            }
            figure.goal = one.strike.map { figure.spot($0.bone.rawValue, $0.spot) + $0.way }
            var start = one.pose
            if keep > 0 {
                let striking = one.strike.flatMap { Self.limb(of: $0.bone.rawValue) }
                for i in 1..<Bone.count {
                    let share = striking != nil && Self.limb(of: i) == striking ? keep * (1 - (one.strike?.hold ?? 0)) : keep
                    start[i] = simd_normalize(start[i] * simd_quatf.still.toward(figure.changes[i], share))
                }
            }
            figure.pose(start, one.place, one.turn)
            figure.turnFrames(from: 0, to: Bone.count - 1)
            figure.moved = .zero
            for (key, one) in figure.ways { figure.ways[key] = one.age > 3 ? nil : (one.way, one.age + 1) }
            for limb in 0..<4 where figure.firm[limb] > 0.001 { pin(figure, limb) }
        }
        for (b, figure) in figures.enumerated() where b < shown.count {
            if let strike = shown[b].strike, let goal = figure.goal { land(b, strike, goal, shown) }
            // What is on the wrong side of a body slips off it to the side, towards the viewer or away from it.
            for limb in 0..<4 where figure.stuck[limb] > 0.01 && figure.firm[limb] < 0.5 {
                let end = Bone.allCases[Self.roots[limb] + 2], side = shown[b].side
                // Alone, a limb gets round its own body on the side it belongs to.
                let way = side == 0 ? figure.frames[0].columns.0 * (limb % 2 == 0 ? 1 : -1) : simd_float3(0, 0, side < 0 ? -1 : 1)
                reach(figure, end, .zero, figure.places[end.rawValue] + way * (9 * figure.stuck[limb]))
            }
        }

        var pairs = look(shown)
        let isHolding = figures.contains { $0.held != nil }
        if !pairs.isEmpty || isHolding {
            for round in 0..<rounds {
                if round == 3 { pairs = look(shown) }
                var isClear = true
                for pair in pairs where part(pair, shown) { isClear = false }
                if isHolding { for b in figures.indices where b < shown.count && clear(b, shown) { isClear = false } }
                for (b, figure) in figures.enumerated() where b < shown.count {
                    for limb in 0..<4 where figure.moved[limb] != 0 {
                        if round % 2 == 1 || isClear { limit(figure, limb) }
                        if figure.firm[limb] > 0.001 { pin(figure, limb) }
                    }
                }
                if isClear { break }
            }
        }

        for (b, figure) in figures.enumerated() where b < shown.count {
            let before = shown[b].pose, last = figure.changes
            for i in 1..<Bone.count {
                let now = simd_normalize(figure.turns[Self.parents[i]].inverse * figure.turns[i])
                shown[b].pose[i] = now
                figure.changes[i] = simd_normalize(before[i].inverse * now)
            }
            // No limb gets out of the way faster than one can. A picture with a little overlap is better than a jump.
            var isLate = false
            if isGentle {
                isLate = glide(figure, before, &shown[b], keep > 0 ? deltaTime ?? 0 : nil)
            } else if keep > 0 {
                for limb in 0..<4 {
                    let most = 11 * max((deltaTime ?? 0) * 60, 0.2) + figure.paces[limb] * 0.6
                    let end = Self.roots[limb] + 2, now = figure.places[end] - figure.offsets[limb], step = simd_distance(now, figure.shifts[limb])
                    guard step > most else { continue }
                    isLate = true
                    for i in (limb < 2 ? end - 3 : end - 2)...(limb < 2 ? end : end + 1) {
                        figure.changes[i] = last[i].toward(figure.changes[i], most / step)
                        shown[b].pose[i] = simd_normalize(before[i] * figure.changes[i])
                    }
                }
            }
            if isLate { figure.pose(shown[b].pose, shown[b].place, shown[b].turn) }
            if let held = figure.held {
                shown[b].held?.place = figure.places[held.hand] + figure.turns[held.hand].act(held.place)
                shown[b].held?.turn = simd_normalize(figure.turns[held.hand] * held.turn)
            }
            for limb in 0..<4 {
                figure.shifts[limb] = figure.places[Self.roots[limb] + 2] - figure.offsets[limb]
                figure.offsets[limb] = figure.shifts[limb]
            }
        }
    }

    /// Lets the changes follow what they should be like a well damped spring, out of the way quickly and back slowly.
    private func glide(_ figure: Figure, _ before: Pose, _ shown: inout Shown, _ deltaTime: Float?) -> Bool {
        guard let dt = deltaTime else {
            for i in 1..<Bone.count { figure.glides[i] = (figure.changes[i].spin, .zero) }
            return false
        }
        for limb in 0..<4 {
            let end = Self.roots[limb] + 2, joints = (limb < 2 ? end - 3 : end - 2)...(limb < 2 ? end : end + 1)
            let goals = joints.map { figure.changes[$0].spin }, now = joints.map { figure.glides[$0].value }
            // All joints of a limb go at one pace, or the hand would leave its way.
            let grows = (goals.map(simd_length_squared).reduce(0, +)).squareRoot() - (now.map(simd_length_squared).reduce(0, +)).squareRoot()
            let stiffness = 26 + 54 * min(max(grows / 0.06 + 0.5, 0), 1), fade = exp(-stiffness * dt)
            var steps = zip(joints, goals).map { i, goal -> simd_float3 in
                let (value, speed) = figure.glides[i], pull = speed + (value - goal) * stiffness
                return (speed - pull * (stiffness * dt)) * fade - speed
            }
            let size = (steps.map(simd_length_squared).reduce(0, +)).squareRoot(), most = 95 * dt
            if size > most { steps = steps.map { $0 * (most / size) } }
            for (k, i) in joints.enumerated() {
                let (value, speed) = figure.glides[i], next = speed + steps[k]
                // Exactly where the spring would be, unless it was held back.
                let place = size > most ? value + next * dt : goals[k] + (value - goals[k] + (speed + (value - goals[k]) * stiffness) * dt) * fade
                figure.glides[i] = (place, next)
                figure.changes[i] = simd_quatf(spin: place)
                shown.pose[i] = simd_normalize(before[i] * figure.changes[i])
            }
        }
        // What has to stay where it is stays there.
        figure.pose(shown.pose, shown.place, shown.turn)
        figure.turnFrames(from: 0, to: Bone.count - 1)
        for limb in 0..<4 where figure.firm[limb] > 0.001 {
            pin(figure, limb)
            let end = Self.roots[limb] + 2
            for i in (end - 2)...(limb < 2 ? end : end + 1) { shown.pose[i] = simd_normalize(figure.turns[Self.parents[i]].inverse * figure.turns[i]) }
        }
        return true
    }

    // MARK: What overlaps

    /// Everything that is near enough to meet.
    private func look(_ shown: [Shown]) -> [Pair] {
        var pairs: [Pair] = []
        for (b, figure) in figures.enumerated() where b < shown.count {
            for limb in [2, 3, 0, 1] {
                let balls = figure.flesh.balls(limb, isFist: limb == 0 ? shown[b].fists.left : shown[b].fists.right)
                for (k, ball) in balls.enumerated() {
                    let bone = ball.bone.rawValue, middle = figure.spot(bone, ball.middle), room = ball.most * figure.size + 5, isUpper = bone == Self.roots[limb]
                    for (o, other) in figures.enumerated() where o < shown.count {
                        for part in 0..<Bone.count {
                            if o == b, !Self.canMeet(limb, bone, ball.share, isUpper, part) { continue }
                            // The root of a limb cannot give way, so the other one's limb has to get out of it, and not the other way round.
                            if o != b, isUpper, ball.share < 0.4 { continue }
                            guard let flesh = other.flesh.part(Bone.allCases[part], isFist: part == 9 ? shown[o].fists.left : shown[o].fists.right) else { continue }
                            guard simd_distance_squared(middle, other.spot(part, flesh.middle)) < (flesh.reach * other.size + room) * (flesh.reach * other.size + room) else { continue }
                            pairs.append(Pair(body: b, limb: limb, ball: k, other: o, part: part, slack: part == Bone.head.rawValue ? -0.5 : o == b ? figure.slack[limb * 1000 + k * 30 + part] ?? 0.4 : 0.3))
                        }
                    }
                }
            }
        }
        return pairs
    }

    /// Whether a part of a limb can meet another part of the same body. What grows out of each other always touches.
    private static func canMeet(_ limb: Int, _ bone: Int, _ share: Float, _ isUpper: Bool, _ part: Int) -> Bool {
        if limb < 2 {
            let own = limb == 0 ? 6...9 : 10...13
            if own.contains(part) { return false }
            // The upper half of an arm lies against the chest.
            return !isUpper || share > 0.55
        }
        // Arms go round legs, so they look out for themselves.
        if part >= 6, part <= 13 { return false }
        let own = limb == 2 ? 14...17 : 18...21
        if own.contains(part) { return false }
        if isUpper { return part == 0 ? false : share > 0.45 }
        return true
    }

    private func measureSlack(_ figure: Figure) {
        var rest = Pose()
        for bone in Bone.allCases { rest[bone] = bone.parent.map { figure.rig.rest[$0.rawValue].inverse * figure.rig.rest[bone.rawValue] } ?? figure.rig.rest[bone.rawValue] }
        rest.hips = figure.rig.places[0]
        figure.pose(rest, .zero, .still)
        figure.turnFrames(from: 0, to: Bone.count - 1)
        for limb in 2..<4 {
            for (k, ball) in figure.flesh.balls(limb, isFist: true).enumerated() {
                for part in 0..<Bone.count where Self.canMeet(limb, ball.bone.rawValue, ball.share, ball.bone.rawValue == Self.roots[limb], part) {
                    guard let flesh = figure.flesh.part(Bone.allCases[part], isFist: true), let found = depth(figure, ball, figure, part, flesh), found.depth > -1 else { continue }
                    figure.slack[limb * 1000 + k * 30 + part] = max(found.depth + 0.6, 0.4)
                }
            }
        }
    }

    /// How deep a ball is in a part, where its middle is, and the way out.
    private func depth(_ figure: Figure, _ ball: Flesh.Ball, _ other: Figure, _ part: Int, _ flesh: Flesh.Part) -> (depth: Float, middle: simd_float3, out: simd_float3)? {
        let bone = ball.bone.rawValue, middle = figure.spot(bone, ball.middle), seen = (middle - other.places[part]) * other.frames[part] / other.size
        guard let (away, out) = flesh.distance(seen), away * other.size < ball.most * figure.size else { return nil }
        let way = other.frames[part] * out
        // Wide cloth gives way, a limb does not. A flat hand is no cloth.
        let round = ball.radius(-way * figure.frames[bone]), thick = bone == 9 || bone == 13 ? round : min(round, ball.least * 1.4)
        return (thick * figure.size - away * other.size, middle, way)
    }

    /// Gets a ball out of a part. False when it is not in there.
    private func part(_ pair: Pair, _ shown: [Shown]) -> Bool {
        let figure = figures[pair.body], other = figures[pair.other]
        let ball = figure.flesh.balls(pair.limb, isFist: pair.limb == 0 ? shown[pair.body].fists.left : shown[pair.body].fists.right)[pair.ball]
        guard let flesh = other.flesh.part(Bone.allCases[pair.part], isFist: pair.part == 9 ? shown[pair.other].fists.left : shown[pair.other].fists.right),
              case (let deep, let middle, var out)? = depth(figure, ball, other, pair.part, flesh), deep > pair.slack else { return false }
        // Deep inside either side may be nearer, and then it keeps to the one it came from.
        let key = (pair.limb * 40 + pair.ball) * 10 + pair.other * 5 + (Self.limb(of: pair.part).map { $0 + 1 } ?? 0), thick = ball.least * figure.size
        if let last = figure.ways[key], deep > thick * 0.5 {
            let hold = min((deep - thick * 0.5) / thick, 1) * 1.6
            out = (out + last.way * hold).unit(or: last.way)
        }
        if pair.part <= Bone.spine2.rawValue {
            // The nearest way out of a chest may be up over the shoulder. An arm goes to the front or to the side instead.
            let sure = Ease.ramp(deep / thick, 0.25, 0.9)
            if sure > 0 {
                let axis = other.frames[pair.part].columns.1, front = other.frames[pair.part].columns.2, from = middle - other.places[pair.part], flat = out - axis * simd_dot(out, axis)
                let off = (from - axis * simd_dot(from, axis)).unit(or: front) + (pair.other == pair.body ? front * 0.7 : .zero)
                out = (out * (1 - sure) + (flat + off.unit(or: front) * 0.6).unit(or: front) * sure).unit(or: out)
            }
        }
        if figure.ways[key]?.age != 0 { figure.ways[key] = (out, 0) }
        #if DEBUG
        if story != nil, story!.count < 14 { story!.append("\(pair.body):\(ball.bone) \(String(format: "%.1f", ball.share)) in \(pair.other):\(Bone.allCases[pair.part]) \(String(format: "%.1f out %.1f %.1f %.1f", deep, out.x, out.y, out.z))") }
        #endif
        let bone = ball.bone.rawValue, contact = middle - out * (ball.least * figure.size), otherLimb = Self.limb(of: pair.part)
        let give = ease(figure, bone, pair.limb, middle, out), back = otherLimb == nil && pair.other == pair.body ? 0 : ease(other, pair.part, otherLimb, contact, out)
        let all = give + back
        guard all > 20 else { return false }
        let push = (deep - pair.slack + 0.1) / (all + 15)
        if give > 0 { move(figure, bone, pair.limb, middle, out * push) }
        if back > 0 { move(other, pair.part, otherLimb, contact, out * -push) }
        return true
    }

    /// Gets what somebody holds out of their own body and out of the other one's. False when it is not in there.
    private func clear(_ b: Int, _ shown: [Shown]) -> Bool {
        let figure = figures[b]
        guard let held = figure.held, let limb = Self.limb(of: held.hand) else { return false }
        var found = false
        for (o, other) in figures.enumerated() where o < shown.count {
            for part in 0..<Bone.count where o != b || !Self.carries(held.hand, part) {
                guard let flesh = other.flesh.part(Bone.allCases[part], isFist: part == 9 ? shown[o].fists.left : shown[o].fists.right) else { continue }
                // The deepest place of it in this part.
                var best: (deep: Float, place: simd_float3, out: simd_float3) = (0.5, .zero, .zero)
                let middle = other.spot(part, flesh.middle), reach = flesh.reach * other.size + 3
                for point in held.points {
                    let place = figure.places[held.hand] + figure.turns[held.hand].act(point)
                    guard simd_distance_squared(place, middle) < reach * reach, let (away, out) = flesh.distance((place - other.places[part]) * other.frames[part] / other.size) else { continue }
                    let deep = held.radius - away * other.size
                    if deep > best.deep { best = (deep, place, other.frames[part] * out) }
                }
                guard best.deep > 0.5 else { continue }
                let otherLimb = Self.limb(of: part), give = ease(figure, held.hand, limb, best.place, best.out), back = otherLimb == nil && o == b ? 0 : ease(other, part, otherLimb, best.place, best.out)
                guard give + back > 20 else { continue }
                let push = (best.deep - 0.4) / (give + back + 15)
                if give > 0 { move(figure, held.hand, limb, best.place, best.out * push) }
                if back > 0 { move(other, part, otherLimb, best.place, best.out * -push) }
                found = true
            }
        }
        return found
    }
    /// The arm that holds something is not in its way.
    private static func carries(_ hand: Int, _ part: Int) -> Bool { part <= hand && part >= hand - 3 }

    // MARK: Giving way

    /// How far something moves along `way` when all joints before it turn as they can.
    private func ease(_ figure: Figure, _ bone: Int, _ limb: Int?, _ spot: simd_float3, _ way: simd_float3) -> Float {
        if let limb, figure.firm[limb] > 0.98 {
            // Only the knee or the elbow can go round. What stands on the floor stays there.
            guard bone < Self.roots[limb] + 2 else { return 0 }
            let pull = swivel(figure, limb, spot, way)
            return abs(pull) > 7 ? pull * pull * 0.5 : 0
        }
        var sum: Float = 0
        for joint in limb == nil ? Self.trunk[bone] : Self.joints[bone] {
            let pull = simd_cross(spot - figure.places[joint.bone], way)
            switch joint.kind {
            case .ball: sum += simd_length_squared(pull) * joint.ease
            case .elbow, .knee: let along = simd_dot(pull, hinge(figure, joint)); sum += along * along * joint.ease
            }
        }
        if let limb, Self.canSwivel(bone, limb) { let pull = swivel(figure, limb, spot, way); sum = sum * Self.stiffly + pull * pull * Self.round }
        return sum * (limb.map { figure.ease[$0] } ?? 1)
    }

    /// An arm makes room by taking the elbow round while the hand stays where it is, and only then the hand goes as well. That way a guard
    /// stays up.
    private static func canSwivel(_ bone: Int, _ limb: Int) -> Bool { limb < 2 && bone < roots[limb] + 2 }
    private static let round: Float = 2.5, stiffly: Float = 0.3

    private func move(_ figure: Figure, _ bone: Int, _ limb: Int?, _ spot: simd_float3, _ push: simd_float3) {
        var push = push, moved: simd_float3?
        if let limb {
            figure.moved[limb] = 1
            if figure.firm[limb] > 0.98 {
                // The foot and the hip stay, and the knee goes round.
                let root = Self.roots[limb], angle = min(max(swivel(figure, limb, spot, push) * 0.5, -0.12), 0.12), end = figure.turns[root + 2], tip = figure.turns[min(root + 3, Bone.count - 1)]
                figure.turn(root, by: simd_quatf(angle: angle, axis: (figure.places[root + 2] - figure.places[root]).unit(or: .up)))
                keepEnd(figure, limb, end, tip)
                return
            }
            push *= figure.ease[limb]
            if Self.canSwivel(bone, limb) {
                let root = Self.roots[limb], angle = min(max(swivel(figure, limb, spot, push) * Self.round, -0.2), 0.2), end = figure.turns[root + 2]
                let axis = (figure.places[root + 2] - figure.places[root]).unit(or: .up), about = simd_quatf(angle: angle, axis: axis), middle = figure.places[root]
                figure.turn(root, by: about)
                keepEnd(figure, limb, end, .still)
                moved = middle + about.act(spot - middle)
                push *= Self.stiffly
            }
        }
        var spot = moved ?? spot
        // From the trunk outwards, so that every joint turns about where it is by then.
        for joint in (limb == nil ? Self.trunk[bone] : Self.joints[bone]).reversed() {
            let middle = figure.places[joint.bone], pull = simd_cross(spot - middle, push)
            let turn: simd_float3 = switch joint.kind {
            case .ball: pull * joint.ease
            case .elbow, .knee: { let axis = hinge(figure, joint); return axis * simd_dot(pull, axis) * joint.ease }()
            }
            let angle = simd_length(turn)
            guard angle > 1e-5 else { continue }
            let about = simd_quatf(angle: min(angle, 0.3), axis: turn / angle)
            figure.turn(joint.bone, by: about)
            spot = middle + about.act(spot - middle)
        }
    }

    /// The axis an elbow or a knee bends about.
    private func hinge(_ figure: Figure, _ joint: Joint) -> simd_float3 { joint.kind == .knee ? figure.frames[joint.bone - 1].columns.0 : figure.frames[joint.bone - 1].columns.1 }

    private func swivel(_ figure: Figure, _ limb: Int, _ spot: simd_float3, _ way: simd_float3) -> Float {
        let root = Self.roots[limb], a = figure.places[root]
        return simd_dot(simd_cross(spot - a, way), (figure.places[root + 2] - a).unit(or: .up))
    }

    private func keepEnd(_ figure: Figure, _ limb: Int, _ end: simd_quatf, _ tip: simd_quatf) {
        let at = Self.roots[limb] + 2
        figure.turn(at, by: simd_normalize(end * figure.turns[at].inverse))
        if limb > 1 { figure.turn(at + 1, by: simd_normalize(tip * figure.turns[at + 1].inverse)) }
    }

    /// Takes the end of a limb back to where the pose has it, as much as it has to stay there.
    private func pin(_ figure: Figure, _ limb: Int) {
        let firm = figure.firm[limb], root = Self.roots[limb], a = figure.places[root], b = figure.places[root + 1], c = figure.places[root + 2], want = figure.ends[limb]
        let goal = c + (want.place - c) * firm
        if simd_distance_squared(goal, c) > 1e-4 {
            let (joint, end) = BodyPlan.bend(from: a, to: goal, simd_distance(a, b), simd_distance(b, c), pole: b - a)
            figure.turn(root, by: simd_quatf(from: (b - a).unit(or: .up), to: (joint - a).unit(or: .up)))
            let now = (figure.places[root + 2] - figure.places[root + 1]).unit(or: .up)
            figure.turn(root + 1, by: simd_quatf(from: now, to: (end - joint).unit(or: now)))
        }
        keepEnd(figure, limb, figure.turns[root + 2].toward(want.turn, firm), limb > 1 ? figure.turns[root + 3].toward(want.tip, firm) : .still)
    }

    /// Brings a blow to where it should land, and no further than to the skin of the other one. What is left of its way goes into the knee or
    /// the elbow, as it does when somebody is nearer than one thought.
    private func land(_ b: Int, _ strike: Strike, _ goal: simd_float3, _ shown: [Shown]) {
        let figure = figures[b]
        guard let limb = Self.limb(of: strike.bone.rawValue), figure.firm[limb] < 0.5 else { return }
        let root = Self.roots[limb], end = root + 2
        // An elbow and a knee hit with the joint itself, and the two halves of a limb cannot get any shorter.
        guard strike.bone.rawValue >= end || strike.bone.rawValue == root + 1, let other = figures.indices.first(where: { $0 != b && $0 < shown.count }) else { reach(figure, strike.bone, strike.spot, goal); return }
        let a = figure.places[root], spot = figure.spot(strike.bone.rawValue, strike.spot), upper = simd_distance(a, figure.places[root + 1]), lower = simd_distance(figure.places[root + 1], figure.places[end])
        let pole = figure.places[root + 1] - a, tip = figure.places[end] - spot, whole = goal + tip - a, far = simd_length(whole), along = whole / max(far, 1e-3)
        var share: Float = 1
        if strike.isOut {
            let balls = figure.flesh.balls(limb, isFist: limb == 0 ? shown[b].fists.left : shown[b].fists.right).filter { $0.bone.rawValue >= end || ($0.bone.rawValue == root + 1 && $0.share > 0.45) }
            /// Whether the lower end of the limb is free when it is only this long.
            func isFree(_ share: Float) -> Bool {
                let (joint, tip) = BodyPlan.bend(from: a, to: a + whole * share, upper, lower, pole: pole)
                for ball in balls {
                    let middle = ball.bone.rawValue >= end ? figure.spot(ball.bone.rawValue, ball.middle) - figure.places[end] + tip : joint + (tip - joint) * ball.share
                    if isInside(middle, ball.least * figure.size * 0.85, -along, other, shown) { return false }
                }
                return true
            }
            if !isFree(1) {
                var low: Float = 0.42, high: Float = 1
                for _ in 0..<6 { let middle = (low + high) / 2; if isFree(middle) { low = middle } else { high = middle } }
                share = low
            }
        }
        // Without a jolt: it is held up for as long as something is in the way, and let go gently.
        let (joint, place) = BodyPlan.bend(from: a, to: a + whole * share, upper, lower, pole: pole), turn = figure.turns[end], toe = limb > 1 ? figure.turns[end + 1] : .still
        figure.turn(root, by: simd_quatf(from: pole.unit(or: .up), to: (joint - a).unit(or: .up)))
        let now = (figure.places[end] - figure.places[root + 1]).unit(or: .up)
        figure.turn(root + 1, by: simd_quatf(from: now, to: (place - joint).unit(or: now)))
        keepEnd(figure, limb, turn, toe)
    }

    /// Whether a ball is in the trunk, the head or a leg of somebody. Arms are pushed aside instead.
    private func isInside(_ middle: simd_float3, _ radius: Float, _ back: simd_float3, _ o: Int, _ shown: [Shown]) -> Bool {
        let other = figures[o]
        for part in 0..<Bone.count where !(7...9).contains(part) && !(11...13).contains(part) {
            guard let flesh = other.flesh.part(Bone.allCases[part], isFist: true) else { continue }
            let reach = flesh.reach * other.size + radius
            guard simd_distance_squared(middle, other.spot(part, flesh.middle)) < reach * reach, let (away, _) = flesh.distance((middle - other.places[part]) * other.frames[part] / other.size) else { continue }
            if away * other.size < radius - 1 { return true }
        }
        return false
    }

    /// A limb that is meant to land somewhere gets there, with the back helping an arm.
    private func reach(_ figure: Figure, _ bone: Bone, _ place: simd_float3, _ goal: simd_float3) {
        guard let limb = Self.limb(of: bone.rawValue) else { return }
        for _ in 0..<4 {
            let spot = figure.spot(bone.rawValue, place), left = goal - spot, far = simd_length(left)
            guard far > 0.2 else { break }
            let give = ease(figure, bone.rawValue, limb, spot, left / far) / figure.ease[limb]
            guard give > 50 else { break }
            move(figure, bone.rawValue, limb, spot, left / (give + 20) / figure.ease[limb])
        }
    }

    /// No joint goes further than joints go.
    private func limit(_ figure: Figure, _ limb: Int) {
        let root = Self.roots[limb], first = limb < 2 ? root - 1 : root, last = limb < 2 ? root + 2 : root + 3
        var pose = Pose()
        for i in first...last { pose[i] = figure.turns[Self.parents[i]].inverse * figure.turns[i] }
        if limb < 2 { anatomy.settle(arm: limb == 0 ? .left : .right, &pose) } else { anatomy.settle(leg: limb == 2 ? .left : .right, &pose) }
        for i in first...last {
            let parent = Self.parents[i]
            figure.places[i] = figure.places[parent] + figure.turns[parent].act(figure.rig.offsets[i]) * figure.size
            figure.turns[i] = simd_normalize(figure.turns[parent] * pose[i])
        }
        figure.turnFrames(from: first, to: last)
    }
}
