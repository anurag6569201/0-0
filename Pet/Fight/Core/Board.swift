import simd

/// A page of stiff card, as tall as a person. It stands on its lower edge until somebody runs into it. Then it tips over, leans
/// on whoever is in the way, and ends up flat on the floor.
nonisolated struct Board: Sendable {
    let id: Int
    /// What it came down with, and which of the pages it is.
    let drop: Int
    let index: Int
    /// The middle of the lower edge, on screen.
    private(set) var foot: simd_float3
    /// Where its front looks, as an angle around the vertical.
    private(set) var heading: Float
    /// How far it has tipped to its front, or to its back if this is below zero. It lies flat at a right angle.
    private(set) var tilt: Float = 0
    private(set) var age: Float = 0
    /// Seconds on the floor.
    private(set) var rest: Float = 0
    /// Set for the one step in which it hits the floor, with how hard.
    private(set) var slap: Float?
    private var speed: Float = 0
    /// Nothing holds it up any more.
    private var isLoose = false
    /// On which side either body is: 1 in front, -1 behind, and 0 while it is not near. A body is never on both.
    private var sides: simd_float2 = .zero

    static let width: Float = 108
    static let height: Float = 184
    private static let flat: Float = .pi / 2
    /// Nobody can push it faster than this.
    private static let fastest: Float = 9

    var front: simd_float3 { simd_float3(sin(heading), 0, cos(heading)) }
    private var along: simd_float3 { simd_float3(cos(heading), 0, -sin(heading)) }
    var isFlat: Bool { abs(tilt) >= Self.flat - 0.01 }

    /// The three pages round the one who is in a meeting: one behind, and one on either side.
    static func pages(round x: Float, drop: Int, newID: () -> Int) -> [Board] {
        [(Float(0), Float(-44), Float(0)), (-58, -6, 1.02), (58, -6, -1.02)].enumerated().map { index, spot in
            Board(id: newID(), drop: drop, index: index, foot: simd_float3(x + spot.0, Arena.Drop.height, spot.1), heading: spot.2)
        }
    }

    private init(id: Int, drop: Int, index: Int, foot: simd_float3, heading: Float) {
        (self.id, self.drop, self.index, self.foot, self.heading) = (id, drop, index, foot, heading)
    }

    /// Lets go of it. It falls away from `middle`.
    mutating func letGo(from middle: Float) {
        guard !isLoose else { return }
        isLoose = true
        if abs(tilt) < 0.1 { speed += simd_dot(front, simd_float3(middle, 0, 0) - simd_float3(foot.x, 0, foot.z)) > 0 ? -0.7 : 0.7 }
    }

    /// `above` is how high it still is, while it comes down.
    mutating func move(above: Float, past bodies: [Hull], deltaTime dt: Float) {
        age += dt
        slap = nil
        foot.y = above
        if isFlat, foot.y <= 0 { rest += dt }
        // Gravity only gets hold of it once it has left the upright, and the air slows something this big down.
        if isLoose || abs(tilt) > 0.03 { speed += 8 * sin(tilt) * dt } else { speed *= 0.7 }
        speed -= speed * abs(speed) * 0.16 * dt
        let last = tilt
        var next = tilt + speed * dt, least = -Self.flat, most = Self.flat, slide: (back: Float, ahead: Float) = (0, 0)
        let normal = front, edge = along
        for (i, body) in bodies.enumerated() {
            var isNear = false
            for rod in body.rods {
                for share in [Float(0), 0.5, 1] {
                    let place = simd_mix(rod.a, rod.b, simd_float3(repeating: share)) - foot, reach = rod.radius + 0.7
                    let ahead = simd_dot(place, normal), up = place.y, far = (ahead * ahead + up * up).squareRoot()
                    let climb = ahead * sin(tilt) + up * cos(tilt)
                    guard abs(simd_dot(place, edge)) < Self.width / 2 + reach * 0.3, climb > -reach * 0.5, climb < Self.height + reach * 0.3 else { continue }
                    isNear = true
                    if sides[i] == 0 {
                        // The trunk decides.
                        let middle = (body.rods[0].a + body.rods[1].b) / 2 - foot
                        sides[i] = simd_dot(middle, normal) * cos(tilt) - middle.y * sin(tilt) >= 0 ? 1 : -1
                    }
                    let side = sides[i]
                    // Down here it slides along the floor, and further up it tips.
                    if up < 46, abs(tilt) < 1 {
                        let push = (ahead * cos(tilt) - up * sin(tilt) - side * reach) / cos(tilt)
                        if push * side < 0 { if push < 0 { slide.back = min(slide.back, push) } else { slide.ahead = max(slide.ahead, push) } }
                    } else if far > reach {
                        let angle = atan2(ahead, up), room = asin(min(reach / far, 1))
                        if side > 0 { most = min(most, angle - room) } else { least = max(least, angle + room) }
                    }
                }
            }
            if !isNear { sides[i] = 0 }
        }
        if least > most {
            // Squeezed from both sides it gives way like a door: round to the back, and out from between them.
            next = (least + most) / 2
            isLoose = true
            heading -= min(max(heading, -7 * dt), 7 * dt)
            foot.z += min(max(-46 - foot.z, -420 * dt), 420 * dt)
        } else { next = min(max(next, least), most) }
        next = last + min(max(next - last, -Self.fastest * dt), Self.fastest * dt)
        if next != last + speed * dt {
            speed = (next - last) / dt
            if abs(speed) > 0.2 { isLoose = true }
        }
        foot += normal * min(max(slide.back + slide.ahead, -500 * dt), 500 * dt)
        tilt = next
        if isFlat {
            tilt = tilt < 0 ? -Self.flat : Self.flat
            if abs(speed) > 0.6, abs(last) < Self.flat - 0.01 { slap = abs(speed) }
            speed = 0
        }
    }

    /// Between this moment and the next.
    func mixed(with next: Board, _ share: Float) -> (foot: simd_float3, heading: Float, tilt: Float) {
        (simd_mix(foot, next.foot, simd_float3(repeating: share)), heading + (next.heading - heading) * share, tilt + (next.tilt - tilt) * share)
    }
}
