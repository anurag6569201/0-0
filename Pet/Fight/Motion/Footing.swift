import simd

/// Keeps the feet where they are put down.
///
/// In the stance a foot stays on its spot until the body has moved too far away from it. Then it takes a step, one foot at
/// a time. In a recorded movement the recording lifts the feet, and a foot that is down does not slide.
///
/// Places are on the floor of the arena, as seen by the fighter: z is towards the opponent.
nonisolated struct Footing: Sendable {
    struct Goal: Sendable {
        /// The ball of the foot, with its height above the floor.
        var ball: simd_float3
        var yaw: Float
        var heel: Float
    }

    struct Foot: Sendable {
        fileprivate struct Step: Sendable {
            var from: Goal
            let length: Float
            let height: Float
            /// Comes down from a kick that was cut short.
            var isFall = false
            var time: Float = 0
            /// Where it is going to come down. Nobody changes that in the last moment.
            var target: simd_float3?

            mutating func aim(at want: simd_float3, _ t: Float, deltaTime dt: Float) -> simd_float3 {
                let last = target ?? want, next = last + (want - last).limited(to: (1 - t) * 800 * dt)
                target = next
                return next
            }
        }
        /// Where it is now.
        var now: Goal
        fileprivate var step: Step?
        fileprivate var isHeld = true
        /// What is left of being held, once the foot is free again.
        fileprivate var leftover = simd_float3.zero
        fileprivate var leftoverYaw: Float = 0
        var isDown: Bool { isHeld }
        #if DEBUG
        var summary: String { step.map { "step \($0.time) of \($0.length) to \($0.target?.z ?? 0)" } ?? (isHeld ? "held" : "free \(leftover.z)") }
        #endif
        /// 1 for a foot that was high up in the air when something else began, and 0 when it is down again. Until then the leg comes down
        /// by itself, the way its joints go.
        var falling: Float { step.map { $0.isFall ? 1 - Ease.ramp($0.time / $0.length, 0.3, 0.95) : 0 } ?? 0 }
    }

    private(set) var left: Foot
    private(set) var right: Foot
    /// Set for a moment when a foot comes down, with how hard it did.
    private(set) var landed: (side: Side, force: Float)?
    /// How the body moves over the floor, without the small shoves.
    private var drift = simd_float3.zero

    init(left: Goal, right: Goal) {
        self.left = Foot(now: left)
        self.right = Foot(now: right)
    }

    subscript(side: Side) -> Foot {
        get { side == .left ? left : right }
        set { if side == .left { left = newValue } else { right = newValue } }
    }

    /// How far the middle between the feet is from where the stance wants it.
    func lag(behind goals: (left: Goal, right: Goal)) -> simd_float3 {
        ((left.now.ball - goals.left.ball) + (right.now.ball - goals.right.ball)).flat / 2
    }

    /// How far behind the hips the ball of a foot can be. A hip does not stretch any further back than this.
    private static let trail: Float = 52
    /// And nobody reaches further back than this, whatever a recording of longer legs says.
    private static let most: Float = 58
    /// The same to the front, where the knee can stretch.
    private static let lead: Float = 74

    /// A foot in the air comes along with the leg it hangs on. `want` is where it is going, which is always fine.
    private static func along(_ ball: simd_float3, hips: simd_float3, want: simd_float3, size: Float) -> simd_float3 {
        simd_float3(ball.x, ball.y, min(max(ball.z, min(hips.z - trail * size, want.z), hips.z - most * size), max(hips.z + lead * size, want.z)))
    }

    /// Stands, and steps when it has to. `velocity` is how the body moves over the floor, and `hips` is where they are.
    mutating func stand(_ goals: (left: Goal, right: Goal), hips: simd_float3, velocity: simd_float3, size: Float, deltaTime dt: Float) {
        landed = nil
        drift += (velocity.flat - drift) * (1 - exp(-dt / 0.05))
        let speed = simd_length(drift)
        func goal(_ side: Side) -> Goal { side == .left ? goals.left : goals.right }
        for side in Side.allCases {
            var foot = self[side], want = goal(side)
            if !foot.isHeld, foot.step == nil {
                // It is still in the air from whatever came before.
                let height = max(foot.now.ball.y, 0)
                foot.step = Foot.Step(from: foot.now, length: min(0.12 + height * 0.004, 0.24), height: 0, isFall: height > 8 * size)
            }
            if var step = foot.step {
                step.time += dt
                let t = min(step.time / step.length, 1), eased = Ease.soft(t), rest = max(step.length - step.time, 0)
                want.ball = step.aim(at: want.ball + drift * (rest + min(speed / 1400, 0.1)), t, deltaTime: dt)
                foot.now.ball = Self.along(simd_mix(step.from.ball, want.ball, simd_float3(repeating: eased)), hips: hips, want: want.ball, size: size)
                foot.now.ball.y = step.from.ball.y * (1 - eased) + sin(t * .pi) * step.height + goal(side).ball.y * eased
                foot.now.yaw = step.from.yaw + Ease.wrap(want.yaw - step.from.yaw) * eased
                foot.now.heel = step.from.heel * (1 - eased) + want.heel * eased + sin(t * .pi) * 0.22
                foot.step = t >= 1 ? nil : step
                foot.isHeld = t >= 1
                if t >= 1 { landed = (side, min(0.15 + step.height / 30 + speed / 900, 1)) }
            } else {
                // It turns on the ball and lifts the heel where it stands.
                let settle = 1 - exp(-26 * dt)
                foot.now.heel += (want.heel - foot.now.heel) * settle
                foot.now.ball.y += (want.ball.y - foot.now.ball.y) * settle
                let turn = Ease.wrap(want.yaw - foot.now.yaw)
                if want.heel > 0.3 { foot.now.yaw += turn * settle }
            }
            self[side] = foot
        }

        // One foot at a time. At speed the second one may leave just before the first one is down.
        func isFree(_ side: Side) -> Bool { self[side].step == nil }
        func isNearlyDown(_ side: Side) -> Bool { self[side].step.map { $0.time / $0.length > 0.72 && speed > 90 } ?? true }
        func begin(_ side: Side) {
            let far = simd_length((goal(side).ball - self[side].now.ball).flat) + speed * 0.2
            self[side].step = Foot.Step(from: self[side].now, length: min(max(0.145 + far * 0.0011, 0.15), 0.25), height: min(2.4 + far * 0.085, 8.5) * size)
            self[side].isHeld = false
        }
        // As soon as the leg is at its end, the foot has to let go, whatever the other one does.
        for side in Side.allCases where isFree(side) && hips.z - self[side].now.ball.z + drift.z * 0.03 > Self.trail * size { begin(side) }
        var best: (side: Side, need: Float)?
        for side in Side.allCases where isFree(side) && isNearlyDown(side.other) {
            let error = goal(side).ball - self[side].now.ball, turn = abs(Ease.wrap(goal(side).yaw - self[side].now.yaw))
            // On the move, the foot that is further behind goes first.
            let behind = speed > 30 ? max(simd_dot(error, drift / speed), 0) * 0.35 : 0
            let need = (simd_length(error.flat) + behind) / (speed > 30 ? 11 : 7.5) / size + turn / 0.5
            if need > 1, need > best?.need ?? 0 { best = (side, need) }
        }
        // Left far behind, a foot cannot wait for the other one.
        if best == nil {
            for side in Side.allCases where isFree(side) && simd_length((goal(side).ball - self[side].now.ball).flat) > 34 * size { best = (side, 2) }
        }
        if let best { begin(best.side) }
    }

    /// Goes along with a recording. `contacts` says which feet are on the floor in it.
    ///
    /// `isFirm` is for somebody who pushes off or leans from where they stand: the feet stay there, also when it is not where the recording has them.
    /// With `isOneByOne` they go there one after the other.
    mutating func follow(_ goals: (left: Goal, right: Goal), hips: simd_float3, contacts: (left: Bool, right: Bool), isFirm: Bool = false, isOneByOne: Bool = false, size: Float, deltaTime dt: Float) {
        landed = nil
        for side in Side.allCases {
            var foot = self[side]
            var want = side == .left ? goals.left : goals.right
            // Between two recordings a foot can be wanted below the floor.
            want.ball.y = max(want.ball.y, 0)
            let isDown = side == .left ? contacts.left : contacts.right, before = foot.now.ball
            func letGo() {
                foot.isHeld = false
                foot.step = nil
                foot.leftover = foot.now.ball - want.ball
                foot.leftoverYaw = Ease.wrap(foot.now.yaw - want.yaw)
            }
            // And nobody stands on a foot that is further back than the leg goes.
            if foot.isHeld, foot.step == nil, isDown, simd_length((want.ball - foot.now.ball).flat) > (isFirm ? 60 : 13) * size && !(isOneByOne && !self[side.other].isHeld)
                || abs(Self.along(foot.now.ball, hips: hips, want: want.ball, size: size).z - foot.now.ball.z) > 0.5 {
                // It stands somewhere else in the recording. Nobody slides there.
                foot.step = Foot.Step(from: foot.now, length: 0.13, height: 4.5 * size)
                foot.isHeld = false
            }
            if let step = foot.step, !isDown || step.length > 0.2 { _ = step; letGo() }
            if var step = foot.step {
                step.time += dt
                let t = min(step.time / step.length, 1), eased = Ease.soft(t)
                foot.now.ball = Self.along(simd_mix(step.from.ball, step.aim(at: want.ball, t, deltaTime: dt), simd_float3(repeating: eased)), hips: hips, want: want.ball, size: size)
                foot.now.ball.y += sin(t * .pi) * step.height
                foot.now.yaw = step.from.yaw + Ease.wrap(want.yaw - step.from.yaw) * eased
                foot.now.heel = step.from.heel + (want.heel - step.from.heel) * eased
                foot.step = t >= 1 ? nil : step
                foot.isHeld = t >= 1
                if t >= 1 { landed = (side, 0.35) }
            } else if foot.isHeld, isDown {
                foot.now.yaw += Ease.wrap(want.yaw - foot.now.yaw) * (1 - exp(-16 * dt))
                foot.now.heel += (want.heel - foot.now.heel) * (1 - exp(-30 * dt))
                foot.now.ball.y += (max(want.ball.y, 0) * 0.5 - foot.now.ball.y) * (1 - exp(-30 * dt))
            } else {
                if foot.isHeld { letGo() }
                let fade = exp(-dt / 0.06)
                // No foot is quicker than this. Only somebody who is suddenly somewhere else takes the feet along at once.
                foot.leftover -= (foot.leftover * (1 - fade)).limited(to: simd_length(foot.leftover) > 90 * size ? .infinity : 6 * size * max(dt * 60, 0.05))
                foot.leftoverYaw *= fade
                foot.now = Goal(ball: Self.along(want.ball + foot.leftover, hips: hips, want: want.ball, size: size), yaw: want.yaw + foot.leftoverYaw, heel: want.heel)
                foot.now.ball.y = max(foot.now.ball.y, 0)
                if isDown, foot.now.ball.y < 4 {
                    foot.isHeld = true
                    landed = (side, min(max((before.y - foot.now.ball.y) / max(dt, 1e-4) / 260, 0.25), 1))
                }
            }
            self[side] = foot
        }
    }

    /// The feet go wherever the body does, as in a fall.
    mutating func release(_ goals: (left: Goal, right: Goal)) {
        landed = nil
        for side in Side.allCases {
            self[side] = Foot(now: side == .left ? goals.left : goals.right, step: nil, isHeld: false)
        }
    }

    /// This foot is somewhere else now, off the floor.
    mutating func put(_ side: Side, at goal: Goal) { self[side] = Foot(now: goal, step: nil, isHeld: false) }

    /// Puts both feet down where they are wanted.
    mutating func reset(_ goals: (left: Goal, right: Goal)) { self = Footing(left: goals.left, right: goals.right) }

    /// Moves the spots along, when the whole fight is moved.
    mutating func shift(by way: simd_float3) {
        for side in Side.allCases {
            self[side].now.ball += way
            self[side].step?.from.ball += way
            self[side].step?.target? += way
        }
    }
}
