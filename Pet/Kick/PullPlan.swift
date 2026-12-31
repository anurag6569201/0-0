import CoreGraphics

/// The lunge that throws the hook, underhand and up. Clip seconds and centimetres.
nonisolated enum HookThrow {
    static let start: CGFloat = 2.56
    static let release: CGFloat = 2.93
    /// Both feet are down again, and the arm is still up.
    static let end: CGFloat = 3.06
    static let travel = ClipTravel(start: start, interval: 1.0 / 30, distances: [
        0.0, 5.0, 10.3, 15.6, 20.8, 25.7, 30.7, 35.8, 41.2, 47.3, 54.2, 61.4, 68.6, 76.1, 84.2, 92.8, 100.9, 107.7
    ])
    static var reach: CGFloat { travel.distance(at: end) }
}

/// Works out how to bring down a window that is too high to kick: hook a rope onto its lower edge,
/// stand well beside it with both feet on the ground, and haul until it comes loose. Units are points and y points up.
nonisolated struct PullPlan: Sendable {
    /// 1 when the window is to the right of the pet, -1 when it is to the left.
    let direction: CGFloat
    /// Where the rope catches the window.
    let hook: CGPoint
    /// Where the pet pulls from: beside the window, so it does not come down on its head.
    let standX: CGFloat
    /// Where it starts to throw. The lunge takes it from here to `standX`.
    let readyX: CGFloat

    static func make(window: CGRect, petX: CGFloat, arena: KickPlan.Arena, scale: CGFloat, facing: CGFloat = 0) -> PullPlan {
        let inset = min(34, window.width / 4), margin: CGFloat = 60
        let sides = [CGFloat(1), -1].map { direction -> (plan: PullPlan, cost: CGFloat) in
            let edge = direction > 0 ? window.minX : window.maxX
            // Far enough back to pull at an angle. Straight under the hook, one could only hang on the rope.
            let above = max(window.minY - 125 * scale, 0)
            let least = min(max(above / tan(0.72), 155 * scale), 290 * scale) * 0.85
            let lunge = direction * HookThrow.reach * scale
            // Throw from right here when that is far enough back and not too far.
            let here = (edge - petX - lunge) * direction
            let ideal = edge - direction * min(max(here, least), 340 * scale)
            let ready = min(max(ideal - lunge, arena.minX + margin), arena.maxX - margin), stand = ready + lunge
            let plan = PullPlan(
                direction: direction,
                hook: CGPoint(x: edge + direction * inset, y: window.minY + 3),
                standX: stand, readyX: ready
            )
            // Walk round to the other side rather than stand where the window is going to land.
            let isUnderneath = stand > window.minX - 20 && stand < window.maxX + 20
            return (plan, abs(ready - petX) + abs(stand - ideal) * 6 + (direction * facing < -0.3 ? 220 : 0) + (isUnderneath ? 100_000 : 0))
        }
        return sides[0].cost <= sides[1].cost ? sides[0].plan : sides[1].plan
    }
}
