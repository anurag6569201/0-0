import CoreGraphics
import Foundation

/// Vertical motion in model centimetres and seconds. Convert to screen points once, at the boundary.
nonisolated enum BodyPhysics {
    static let gravity: CGFloat = 981

    static func fallTime(height: CGFloat, scale: CGFloat) -> CGFloat {
        sqrt(2 * max(height, 0) / (gravity * max(scale, 0.05)))
    }

    /// Distance travelled during one frame, with an optional terminal speed.
    static func fallStep(speed: CGFloat, deltaTime: CGFloat, scale: CGFloat, terminalSpeed: CGFloat) -> (distance: CGFloat, speed: CGFloat) {
        let dt = max(deltaTime, 0)
        let acceleration = gravity * max(scale, 0.05)
        let initial = min(speed, terminalSpeed)
        let accelerating = min(dt, max((terminalSpeed - initial) / acceleration, 0))
        let distance = initial * accelerating + acceleration * accelerating * accelerating / 2
            + terminalSpeed * (dt - accelerating)
        return (distance, min(initial + acceleration * dt, terminalSpeed))
    }
}

/// How a person gets from one place to another: walking, jogging or running, whichever suits the speed.
/// Everything is in centimetres and seconds.
nonisolated enum Gait: Equatable, Sendable {
    case walk, jog, run

    var clipID: String {
        switch self {
        case .walk: "normal_walking"
        case .jog: "slow_run"
        case .run: "fast_run"
        }
    }

    /// Seconds for one step with each foot.
    var cycle: CGFloat {
        switch self {
        case .walk: 0.9667
        case .jog: 0.8667
        case .run: 0.6333
        }
    }

    /// How fast the ground passes under the standing foot in the clip.
    var clipSpeed: CGFloat {
        switch self {
        case .walk: 144
        case .jog: 327
        case .run: 508
        }
    }

    /// Where in the cycle the left foot reaches furthest forward, from 0 to 1. Strides are counted from there.
    var leftFootForward: CGFloat {
        switch self {
        case .walk: 0.207
        case .jog: 0.231
        case .run: 0.211
        }
    }

    /// A slower clip also slows down gravity, which makes a runner float like on the moon. So the tempo hardly
    /// changes with the speed. The steps get shorter or longer instead, as they do for people.
    func tempo(at speed: CGFloat) -> CGFloat {
        let share = max(speed, 1) / clipSpeed
        switch self {
        case .walk: return min(max(pow(share, 0.5), 0.7), 1.3)
        case .jog: return min(max(1.06 * pow(share, 0.2), 1), 1.16)
        case .run: return min(max(1.02 * pow(share, 0.25), 0.97), 1.1)
        }
    }

    /// Length of the steps compared with the clip, so that the standing foot never slides.
    func stepLength(at speed: CGFloat) -> CGFloat {
        speed / (clipSpeed * tempo(at: speed))
    }
}

/// How someone speeds up and slows down.
nonisolated struct Pace: Sendable {
    let acceleration: CGFloat
    let braking: CGFloat
    /// When there is no room for more, for example to turn round.
    let hardBraking: CGFloat
    /// The speeds at which walking turns into jogging, and jogging into running.
    let jogsFrom: CGFloat
    let runsFrom: CGFloat

    static let relaxed = Pace(acceleration: 300, braking: 270, hardBraking: 620, jogsFrom: 205, runsFrom: 400)
    /// On top of a window, where one step too many means falling off.
    static let careful = Pace(acceleration: 260, braking: 270, hardBraking: 1300, jogsFrom: 205, runsFrom: 400)
    /// For the run-up to a kick.
    static let eager = Pace(acceleration: 450, braking: 460, hardBraking: 750, jogsFrom: 105, runsFrom: 400)

    /// The speed after `deltaTime`, when there is `distance` left and it has to be down to `endSpeed` by then.
    func speed(after deltaTime: CGFloat, from speed: CGFloat, top: CGFloat, distance: CGFloat, endSpeed: CGFloat) -> CGFloat {
        let allowed = min(top, sqrt(endSpeed * endSpeed + 2 * braking * max(distance, 0)))
        if speed <= allowed { return min(speed + acceleration * deltaTime, allowed) }
        return max(speed - hardBraking * deltaTime, allowed)
    }

    /// People keep doing what they do until it no longer suits the speed, so they do not switch back and forth.
    func gait(at speed: CGFloat, now: Gait?) -> Gait {
        let jogs = now == nil || now == .walk ? jogsFrom : jogsFrom * 0.8
        let runs = now == .run ? runsFrom * 0.86 : runsFrom
        return speed >= runs ? .run : speed >= jogs ? .jog : .walk
    }

    /// How many strides it still takes to get there.
    func strides(distance: CGFloat, from speed: CGFloat, top: CGFloat, endSpeed: CGFloat, gait start: Gait?) -> CGFloat {
        let step: CGFloat = 1.0 / 60
        var left = distance, now = speed, strides: CGFloat = 0, gait = start
        for _ in 0..<900 where left > 0 {
            now = self.speed(after: step, from: now, top: top, distance: left, endSpeed: endSpeed)
            left -= max(now, 1) * step
            let next = self.gait(at: now, now: gait)
            strides += next.tempo(at: now) / next.cycle * step
            gait = next
        }
        return strides
    }
}

/// Times the steps so that the right foot is in front at the end of a run-up. Strides run from 0 to 1 and start
/// with the left foot furthest forward.
nonisolated enum Footwork {
    /// Setting off with one foot or with the other: just after it leaves the ground.
    static let rightFootFirst: CGFloat = 0.1
    static let leftFootFirst: CGFloat = 0.6

    /// Which foot to set off with, to be at `goal` after `coming` strides.
    static func start(goal: CGFloat, coming: CGFloat) -> CGFloat {
        abs(difference(goal - coming, rightFootFirst)) <= abs(difference(goal - coming, leftFootFirst)) ? rightFootFirst : leftFootFirst
    }

    /// How much quicker or slower to step. More than this would show.
    static func correction(stride: CGFloat, goal: CGFloat, coming: CGFloat) -> CGFloat {
        guard coming > 0.03 else { return 1 }
        return min(max(1 + difference(goal - coming, stride) / coming, 0.8), 1.22)
    }

    /// The shortest way round from one point in the stride to another.
    static func difference(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let off = (a - b).truncatingRemainder(dividingBy: 1)
        return off > 0.5 ? off - 1 : off < -0.5 ? off + 1 : off
    }
}
