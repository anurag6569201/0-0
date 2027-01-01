import simd

/// A body as a handful of rounded rods: simple enough to compare two of them in every step.
nonisolated struct Hull: Sendable {
    enum Part: Sendable, Equatable {
        case trunk, head, thigh(Side), shin(Side), foot(Side), upperArm(Side), foreArm(Side)
        var isArm: Bool {
            switch self {
            case .upperArm, .foreArm: true
            default: false
            }
        }
        /// The leg it belongs to, if any.
        var leg: Side? {
            switch self {
            case .thigh(let side), .shin(let side), .foot(let side): side
            default: nil
            }
        }
    }

    struct Rod: Sendable {
        let part: Part
        let a: simd_float3
        let b: simd_float3
        let radius: Float
        func nearest(to place: simd_float3) -> simd_float3 {
            let way = b - a
            return a + way * min(max(simd_dot(place - a, way) / max(simd_length_squared(way), 1e-4), 0), 1)
        }
    }

    let rods: [Rod]

    /// `seen` turns a place on the body into one that both bodies share.
    init(_ body: Body, _ rig: Rig, chest: Float, belly: Float, seen: (simd_float3) -> simd_float3) {
        let size = rig.size
        func rod(_ part: Part, _ a: simd_float3, _ b: simd_float3, _ radius: Float) -> Rod { Rod(part: part, a: seen(a), b: seen(b), radius: radius * size) }
        // The spine runs along the back, so the middle of the trunk is a little in front of it.
        let low = body.turn(.spine).act(simd_float3(0, 0, belly * 0.28)), high = body.turn(.spine2).act(simd_float3(0, 0, chest * 0.3))
        var all = [
            rod(.trunk, body.place(.hips) + low * 0.6, body.place(.spine1) + low, belly * 0.86), rod(.trunk, body.place(.spine1) + low, body.place(.spine2) + high, chest * 0.84),
            rod(.head, body.place(.head), simd_mix(body.place(.head), body.place(rig.crown), simd_float3(repeating: 0.55)), 8.8),
        ]
        for side in Side.allCases {
            let hip = body.place(side.upLeg), knee = body.place(side.leg), ankle = body.place(side.foot), shoulder = body.place(side.arm), elbow = body.place(side.foreArm), hand = body.place(rig.fists[side.rawValue])
            all.append(rod(.thigh(side), hip, knee, rig.radius(of: side.upLeg, 0.5) * 0.92))
            all.append(rod(.shin(side), knee, ankle, rig.radius(of: side.leg, 0.4) * 0.92))
            all.append(rod(.foot(side), ankle, body.place(side.toe), 4.2))
            all.append(rod(.upperArm(side), shoulder, elbow, rig.radius(of: side.arm, 0.5) * 0.92))
            all.append(rod(.foreArm(side), elbow, hand, rig.radius(of: side.foreArm, 0.4) * 0.92))
        }
        rods = all
    }

    /// How high the lowest part of a body is. Feet are measured by their soles, and everything else by how thick it is.
    static func lowest(of body: Body, _ rig: Rig, chest: Float, belly: Float) -> Float {
        Hull(body, rig, chest: chest, belly: belly) { $0 }.rods.reduce(rig.soles.reduce(Float.infinity) { min($0, body.place($1).y) }) { low, rod in
            if case .foot = rod.part { low } else { min(low, min(rod.a.y, rod.b.y) - rod.radius / rig.size * 0.9) }
        }
    }

    /// The nearest places of two lines, as shares of their lengths, and how far apart they are. It does not matter which one is first.
    private static func nearest(_ p: simd_float3, _ u: simd_float3, _ q: simd_float3, _ v: simd_float3) -> (s: Float, t: Float, far: Float) {
        let w = p - q, a = max(simd_dot(u, u), 1e-4), b = simd_dot(u, v), c = max(simd_dot(v, v), 1e-4), d = simd_dot(u, w), e = simd_dot(v, w), f = a * c - b * b
        func clamp(_ x: Float) -> Float { min(max(x, 0), 1) }
        var best: (s: Float, t: Float, far: Float) = (0, 0, .infinity)
        func look(_ s: Float, _ t: Float) { let far = simd_length(w + u * s - v * t); if far < best.far { best = (s, t, far) } }
        if f > 1e-3 * a * c { look(clamp((b * e - c * d) / f), clamp((a * e - b * d) / f)) }
        // From every end to the other line.
        look(0, clamp(e / c))
        look(1, clamp((e + b) / c))
        look(clamp(-d / a), 0)
        look(clamp((b - d) / a), 1)
        return best
    }

    /// Where two rods are nearest to each other as the viewer sees them: how near to the viewer each one is there, and how far apart
    /// they look.
    static func nearestOnScreen(_ one: Rod, _ two: Rod) -> (Float, Float, far: Float)? {
        func flat(_ place: simd_float3) -> simd_float3 { simd_float3(place.x, place.y, 0) }
        let (s, t, far) = nearest(flat(one.a), flat(one.b - one.a), flat(two.a), flat(two.b - two.a))
        return (one.a.z + (one.b.z - one.a.z) * s, two.a.z + (two.b.z - two.a.z) * t, far)
    }

    /// How deep two rods are in each other, and the way out for the first one.
    static func overlap(_ one: Rod, _ two: Rod) -> (depth: Float, out: simd_float3)? {
        let u = one.b - one.a, v = two.b - two.a, (s, t, far) = nearest(one.a, u, two.a, v), depth = one.radius + two.radius - far
        guard depth > 0 else { return nil }
        return (depth, far > 0.01 ? (one.a + u * s - two.a - v * t) / far : simd_float3(0, 0, -1))
    }
}
