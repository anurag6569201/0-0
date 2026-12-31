import CoreGraphics
import Foundation

/// A window treated as a heavy slab: it spins when hit off centre, and its corners bounce and scrape
/// on the floor and the sides of the screen. Units are points, y points up, angles are
/// counterclockwise radians.
nonisolated struct WindowTumble: Sendable {
    struct Hit: Sendable {
        let point: CGPoint
        let speed: CGFloat
        let isFloor: Bool
    }

    private struct Surface {
        let normal: CGVector
        let offset: CGFloat
        var isFloor: Bool { normal.dy > 0 }
        func depth(of point: CGPoint) -> CGFloat { offset - (point.x * normal.dx + point.y * normal.dy) }
    }

    let size: CGSize
    /// The shape that touches things, around the middle. It starts as the whole window and gets smaller as
    /// pieces break off.
    var outline: [CGPoint]
    var center: CGPoint
    var velocity = CGVector.zero
    var angle: CGFloat = 0
    var spin: CGFloat = 0
    private let surfaces: [Surface]

    private static let bounce: CGFloat = 0.28
    private static let friction: CGFloat = 0.42
    private static let maxSpin: CGFloat = 8

    /// `screen` is the part of the world the window can move in.
    init(frame: CGRect, screen: CGRect) {
        size = frame.size
        outline = [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { CGPoint(x: frame.width / 2 * $0.0, y: frame.height / 2 * $0.1) }
        center = CGPoint(x: frame.midX, y: frame.midY)
        var surfaces = [Surface(normal: CGVector(dx: 0, dy: 1), offset: screen.minY)]
        // A window too big to turn over inside the screen may slide out of the sides instead.
        if hypot(frame.width, frame.height) < screen.width * 0.8 {
            surfaces.append(Surface(normal: CGVector(dx: 1, dy: 0), offset: screen.minX))
            surfaces.append(Surface(normal: CGVector(dx: -1, dy: 0), offset: -screen.maxX))
        }
        self.surfaces = surfaces
    }

    /// How hard the slab resists turning, for a mass of one.
    private var inertia: CGFloat { (size.width * size.width + size.height * size.height) / 12 }

    var corners: [CGPoint] {
        let c = cos(angle), s = sin(angle)
        return outline.map { CGPoint(x: center.x + $0.x * c - $0.y * s, y: center.y + $0.x * s + $0.y * c) }
    }

    /// The same kick moves a big window less than a small one: 4 m/s for a mid-sized one.
    static func kickSpeed(for size: CGSize, scale: CGFloat) -> CGFloat {
        let area = max(size.width * size.height, 1)
        return 400 * scale * min(max(pow(230_000 / area, 0.4), 0.6), 1.5)
    }

    mutating func push(at point: CGPoint, velocityChange push: CGVector) {
        velocity.dx += push.dx
        velocity.dy += push.dy
        let arm = CGPoint(x: point.x - center.x, y: point.y - center.y)
        spin += (arm.x * push.dy - arm.y * push.dx) / inertia
        spin = min(max(spin, -Self.maxSpin), Self.maxSpin)
    }

    /// Moves the slab and returns the hardest hit against each surface it touched.
    mutating func fly(gravity: CGFloat, deltaTime: CGFloat) -> [Hit] {
        var hits: [Hit] = []
        let steps = max(1, Int(ceil(deltaTime * 600)))
        let dt = deltaTime / CGFloat(steps)
        for _ in 0..<steps {
            velocity.dy -= gravity * dt
            let drag = exp(-0.12 * dt)
            velocity.dx *= drag
            velocity.dy *= drag
            spin *= exp(-0.2 * dt)
            center.x += velocity.dx * dt
            center.y += velocity.dy * dt
            angle += spin * dt
            for surface in surfaces {
                guard let hit = collide(with: surface) else { continue }
                if let index = hits.firstIndex(where: { $0.isFloor == hit.isFloor }) {
                    if hit.speed > hits[index].speed { hits[index] = hit }
                } else {
                    hits.append(hit)
                }
            }
        }
        return hits
    }

    private mutating func collide(with surface: Surface) -> Hit? {
        let touching = corners.filter { surface.depth(of: $0) > 0 }
        guard let deepest = touching.map(surface.depth).max() else { return nil }
        let n = surface.normal, t = CGVector(dx: -n.dy, dy: n.dx)
        var hardest: Hit?
        for corner in touching {
            let arm = CGPoint(x: corner.x - center.x, y: corner.y - center.y)
            func speed(along axis: CGVector) -> CGFloat {
                (velocity.dx - spin * arm.y) * axis.dx + (velocity.dy + spin * arm.x) * axis.dy
            }
            func apply(_ impulse: CGFloat, along axis: CGVector) {
                velocity.dx += axis.dx * impulse
                velocity.dy += axis.dy * impulse
                spin += (arm.x * axis.dy - arm.y * axis.dx) * impulse / inertia
            }
            func give(along axis: CGVector) -> CGFloat {
                let turn = arm.x * axis.dy - arm.y * axis.dx
                return 1 + turn * turn / inertia
            }
            let approach = -speed(along: n)
            guard approach > 0 else { continue }
            if approach > (hardest?.speed ?? 0) { hardest = Hit(point: corner, speed: approach, isFloor: surface.isFloor) }
            // Slow contacts do not bounce, so the slab can come to rest.
            let normal = (1 + (approach > 110 ? Self.bounce : 0)) * approach / give(along: n)
            apply(normal, along: n)
            let grip = -speed(along: t) / give(along: t)
            apply(min(max(grip, -Self.friction * normal), Self.friction * normal), along: t)
        }
        center.x += n.dx * deepest
        center.y += n.dy * deepest
        return hardest
    }

    /// True when it hardly moves and has two points to rest on. A slab balancing on one corner is
    /// about to fall over, however slowly it moves.
    var isResting: Bool {
        guard energyPerMass < 600 else { return false }
        let supports = corners.map { corner in surfaces.filter { $0.depth(of: corner) > -3 }.count }.reduce(0, +)
        return supports >= 2
    }

    /// True once no part of the window is between the two screen edges.
    func hasLeft(minX: CGFloat, maxX: CGFloat) -> Bool {
        let xs = corners.map(\.x)
        return xs.max()! < minX || xs.min()! > maxX
    }

    var energyPerMass: CGFloat {
        (velocity.dx * velocity.dx + velocity.dy * velocity.dy + inertia * spin * spin) / 2
    }
}
