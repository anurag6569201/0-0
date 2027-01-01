import simd

/// Something solid that can be held, swung, thrown and dropped: an app's tile, or whatever somebody has drawn.
///
/// Places are on screen: centimetres from the middle of the arena, x to the right, y up, z towards the viewer.
nonisolated struct Thing: Sendable {
    enum Kind: Equatable, Sendable {
        /// The tile of the app in one of a fighter's slots.
        case tile(owner: Int, slot: Int)
        /// What a fighter drew before the round, or a piece of it.
        case drawing(owner: Int, line: [simd_float2], isPiece: Bool)
    }

    /// What it is made of: the points it touches things with, seen from its middle, and how hard it is to move and to turn.
    struct Shape: Sendable {
        let points: [simd_float3]
        /// How thick it is around its points.
        let radius: Float
        /// In kilograms.
        let mass: Float
        /// How hard it is to turn about each axis, for a mass of one.
        let inertia: simd_float3
        /// Where a hand holds it, and which way it then points away from the hand.
        let grip: simd_float3
        let along: simd_float3
        /// Which way the flat side looks.
        let face: simd_float3
        /// How far its furthest point is from the hand.
        let reach: Float
        /// From the hand to the middle of its weight.
        let balance: Float
        /// How much it covers when it is held up, in square centimetres.
        let cover: Float

        /// A rounded square tile, held by its lower edge.
        static func tile(side: Float) -> Shape {
            let half = side / 2, thick: Float = side * 0.075, points = [(-1, -1), (1, -1), (1, 1), (-1, 1)].flatMap { x, y in [-thick, thick].map { simd_float3(Float(x) * half * 0.9, Float(y) * half * 0.9, $0) } }
            let flat = side * side / 12
            return Shape(
                points: points, radius: 1, mass: 3.2, inertia: simd_float3(flat, flat, flat * 2), grip: simd_float3(0, -half * 0.94, 0), along: .up, face: .ahead,
                reach: side * 0.94, balance: half * 0.94, cover: side * side
            )
        }
    }

    let id: Int
    let kind: Kind
    let shape: Shape
    var place: simd_float3
    var turn: simd_quatf
    var velocity = simd_float3.zero
    /// Radians a second about each axis of the screen.
    var spin = simd_float3.zero
    /// How many more blows it stands.
    var strength: Int
    /// Who is holding it.
    var holder: Int?
    /// Who threw it, until it has hit something.
    var thrower: Int?
    /// Thrown with everything there is.
    var isHeavy = false
    private(set) var isStill = false
    /// Seconds since it was let go.
    private(set) var age: Float = 0
    private var owed: Float = 0

    init(id: Int, kind: Kind, shape: Shape, place: simd_float3, turn: simd_quatf = .still, strength: Int) {
        (self.id, self.kind, self.shape, self.place, self.turn, self.strength) = (id, kind, shape, place, turn, strength)
    }

    /// Lets go of it.
    mutating func release(velocity: simd_float3, spin: simd_float3, thrower: Int? = nil) {
        holder = nil
        (self.velocity, self.spin, self.thrower) = (velocity, spin, thrower)
        isStill = false
        isHeavy = false
        age = 0
    }

    func point(_ local: simd_float3) -> simd_float3 { place + turn.act(local) }

    /// Falls, bounces and comes to rest. Returns how hard it hit the floor.
    mutating func fly(half: Float, deltaTime: Float) -> Float {
        guard holder == nil, !isStill else { return 0 }
        age += deltaTime
        let dt: Float = 1.0 / 240
        owed += deltaTime
        var hardest: Float = 0
        while owed >= dt {
            owed -= dt
            velocity.y -= 981 * dt
            place += velocity * dt
            let pace = simd_length(spin)
            if pace > 1e-3 { turn = simd_normalize(simd_quatf(angle: pace * dt, axis: spin / pace) * turn) }
            spin *= exp(-0.5 * dt)
            hardest = max(hardest, collide(.up, offset: 0))
            hardest = max(hardest, collide(simd_float3(1, 0, 0), offset: -half))
            hardest = max(hardest, collide(simd_float3(-1, 0, 0), offset: -half))
            // Nothing rolls off towards the viewer.
            place.z += (min(max(place.z, -74), 46) - place.z) * 0.1
            // What has done its work tumbles down behind the two of them, where nobody stands.
            if thrower == nil, place.y < 130 { velocity.z += ((Self.lane - place.z) * 90 - velocity.z * 17) * dt }
        }
        if simd_length(velocity) < 9, simd_length(spin) < 0.35, lowest < 1.5, abs(place.z - Self.lane) < 6 {
            isStill = true
            (velocity, spin) = (.zero, .zero)
        }
        return hardest
    }

    /// How far behind the fighters loose things lie. Their feet are up to 46 centimetres from the middle.
    private static let lane: Float = -64

    private var lowest: Float {
        var low = Float.greatestFiniteMagnitude
        for point in shape.points { low = min(low, self.point(point).y - shape.radius) }
        return low
    }

    private func resist(_ torque: simd_float3) -> simd_float3 { turn.act(turn.inverse.act(torque) / shape.inertia) }

    /// Bounces off a flat surface. Returns the speed of the hardest touch.
    private mutating func collide(_ normal: simd_float3, offset: Float) -> Float {
        var deepest: Float = 0, hardest: Float = 0
        for local in shape.points {
            let arm = turn.act(local), depth = offset - simd_dot(place + arm, normal) + shape.radius
            guard depth > 0 else { continue }
            deepest = max(deepest, depth)
            let at = arm - normal * shape.radius, speed = velocity + simd_cross(spin, at), into = -simd_dot(speed, normal)
            guard into > 0 else { continue }
            hardest = max(hardest, into)
            let turned = simd_cross(at, normal), give = 1 + simd_dot(turned, resist(turned)), push = (1 + (into > 70 ? 0.24 : 0)) * into / give
            velocity += normal * push
            spin += resist(turned * push)
            let slide = speed + normal * into, pace = simd_length(slide)
            guard pace > 0.5 else { continue }
            let way = slide / pace, drag = simd_cross(at, way), hold = min(pace / (1 + simd_dot(drag, resist(drag))), push * 0.5)
            velocity -= way * hold
            spin -= resist(drag * hold)
        }
        if deepest > 0 {
            place += normal * deepest
            if normal.y > 0.5 { spin *= 0.985 }
        }
        return hardest
    }
}
