import CoreGraphics
import Foundation

/// A rope made of short links. It sags, swings, pulls tight, and lies down on the floor. Units are points
/// and y points up.
nonisolated struct RopeChain: Sendable {
    private(set) var points: [CGPoint]
    private var last: [CGPoint]
    /// Along the rope, whatever shape it is in.
    var length: CGFloat

    init(from start: CGPoint, to end: CGPoint, length: CGFloat, links: Int = 24) {
        points = (0...links).map { index in
            let t = CGFloat(index) / CGFloat(links)
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
        last = points
        self.length = length
    }

    /// Moves on by one frame. An end that is nil is loose.
    mutating func update(start: CGPoint?, end: CGPoint?, gravity: CGFloat, floor: CGFloat, deltaTime: CGFloat) {
        let steps = 4, dt = deltaTime / CGFloat(steps), links = points.count - 1
        guard dt > 0 else { return }
        let from = (points[0], points[links])
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            for index in points.indices {
                let point = points[index]
                // The air slows a thin rope down, and the floor much more.
                let isDown = point.y <= floor + 0.5, keep = exp(-(isDown ? 22 : 1.1) * dt)
                points[index].x += (point.x - last[index].x) * keep
                points[index].y += (point.y - last[index].y) * keep - gravity * dt * dt
                last[index] = point
            }
            func pin() {
                if let start { points[0] = CGPoint(x: from.0.x + (start.x - from.0.x) * t, y: from.0.y + (start.y - from.0.y) * t) }
                if let end { points[links] = CGPoint(x: from.1.x + (end.x - from.1.x) * t, y: from.1.y + (end.y - from.1.y) * t) }
            }
            let link = length / CGFloat(links)
            for _ in 0..<26 {
                pin()
                for index in 0..<links {
                    let a = points[index], b = points[index + 1]
                    let dx = b.x - a.x, dy = b.y - a.y, distance = max(hypot(dx, dy), 0.0001)
                    // A rope can be pushed together, but not stretched.
                    guard distance > link else { continue }
                    let isFirstHeld = index == 0 && start != nil, isLastHeld = index + 1 == links && end != nil
                    let share: CGFloat = isFirstHeld == isLastHeld ? 0.5 : isFirstHeld ? 0 : 1
                    let move = (distance - link) / distance
                    points[index].x += dx * move * share
                    points[index].y += dy * move * share
                    points[index + 1].x -= dx * move * (1 - share)
                    points[index + 1].y -= dy * move * (1 - share)
                }
                for index in points.indices where points[index].y < floor { points[index].y = floor }
            }
            pin()
        }
    }
}

/// How to throw something so that it is at `target` after `duration` seconds, with nothing but gravity acting on it.
nonisolated struct Throw: Sendable {
    let start: CGPoint
    let velocity: CGVector
    let duration: CGFloat
    private let gravity: CGFloat

    init(from start: CGPoint, to target: CGPoint, gravity: CGFloat) {
        self.start = start
        self.gravity = gravity
        // It arrives while it is still rising a little, so it bites instead of dropping past.
        let height = max(target.y - start.y, 40)
        duration = min(max(sqrt(2 * height / gravity) * 0.86, 0.28), 0.9)
        velocity = CGVector(
            dx: (target.x - start.x) / duration, dy: (target.y - start.y) / duration + gravity * duration / 2
        )
    }

    func position(at time: CGFloat) -> CGPoint {
        CGPoint(x: start.x + velocity.dx * time, y: start.y + velocity.dy * time - gravity * time * time / 2)
    }
}
