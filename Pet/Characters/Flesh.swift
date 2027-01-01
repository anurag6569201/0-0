import Foundation
import simd

/// The body of a character as something solid. For every part of it a small grid says how far a place is from the skin and which way is
/// out, and every part of an arm or a leg is a row of balls that are as thick as the limb is there.
///
/// It is measured from the real skin when a character is needed for the first time, so it fits whatever they are wearing. Every part is
/// seen from its joint, along the axes of an upright body with its arms out to the sides.
nonisolated final class Flesh: @unchecked Sendable {
    /// The inside and the outside of one part.
    struct Part: @unchecked Sendable {
        fileprivate let low: simd_float3
        fileprivate let size: SIMD3<Int32>
        /// How far apart the places in the grid are, in centimetres.
        fileprivate let step: Float
        /// Below zero inside. It stays as long as the body does, and that is as long as the app runs.
        fileprivate let values: UnsafeMutablePointer<Float>
        /// A ball that the skin fits into.
        let middle: simd_float3
        let reach: Float

        /// How far a place is outside of the skin, less than zero inside, and the way out. Nil when it is far away.
        func distance(_ place: simd_float3) -> (away: Float, out: simd_float3)? {
            let q = (place - low) / step, whole = q.rounded(.down), x = Int(whole.x), y = Int(whole.y), z = Int(whole.z)
            let w = Int(size.x), h = Int(size.y)
            guard x >= 0, y >= 0, z >= 0, x < w - 1, y < h - 1, z < Int(size.z) - 1 else { return nil }
            let p = values + (z * h + y) * w + x, up = w * h, t = q - whole, s = 1 - t
            // The eight corners round it, those on the left and those on the right.
            let a = simd_float4(p[0], p[w], p[up], p[up + w]), b = simd_float4(p[1], p[w + 1], p[up + 1], p[up + w + 1])
            let across = a * s.x + b * t.x, share = simd_float4(s.y * s.z, t.y * s.z, s.y * t.z, t.y * t.z)
            let low = across.lowHalf * s.z + across.highHalf * t.z, near = across.evenHalf * s.y + across.oddHalf * t.y
            let away = low.x * s.y + low.y * t.y
            let way = simd_float3(simd_dot(b - a, share), low.y - low.x, near.y - near.x), length = simd_length(way)
            return (away, length > 1e-3 ? way / length : .up)
        }
    }

    /// One of the balls a limb is made of.
    struct Ball: Sendable {
        let bone: Bone
        /// How far along its part it is, from 0 to 1.
        let share: Float
        let middle: simd_float3
        /// Along the limb, and the two directions across it that the thickness is counted from.
        fileprivate let along: simd_float3, side: simd_float3, top: simd_float3
        /// How far the skin is from the middle in twelve directions round the limb.
        fileprivate let thick: InlineArray<12, Float>
        /// And at the far end of a hand or a foot.
        fileprivate let tip: Float
        /// The thinnest and the thickest of them.
        let least: Float
        let most: Float

        /// How thick it is towards something, as seen from the part.
        func radius(_ way: simd_float3) -> Float {
            let x = simd_dot(way, side), y = simd_dot(way, top), flat = (x * x + y * y).squareRoot(), end = simd_dot(way, along)
            guard flat > 1e-3 else { return end > 0 ? tip : least }
            let at = (atan2(y, x) + .pi) / (2 * .pi) * 12, n = Int(at) % 12, t = at - at.rounded(.down)
            let round = thick[n] + (thick[(n + 1) % 12] - thick[n]) * t
            return round * flat + (end > 0 ? tip : least) * abs(end)
        }
    }

    /// One for every bone, or nil where no skin hangs on it. Hands are there twice: open, and as fists.
    private let parts: [Part?]
    private let fists: [Part?]
    /// The balls of every limb: left arm, right arm, left leg, right leg, from the trunk outwards.
    private let limbs: [[Ball]]
    private let closed: [[Ball]]

    func part(_ bone: Bone, isFist: Bool) -> Part? { isFist && (bone == .leftHand || bone == .rightHand) ? fists[bone.rawValue] : parts[bone.rawValue] }
    /// 0 and 1 are the arms, 2 and 3 the legs, left first.
    func balls(_ limb: Int, isFist: Bool) -> [Ball] { isFist && limb < 2 ? closed[limb] : limbs[limb] }

    // MARK: One for everybody

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Flesh] = [:]

    /// Takes about a tenth of a second the first time, so it is better asked for in the background.
    static func of(_ figure: Figure, _ rig: Rig) -> Flesh? {
        lock.lock()
        defer { lock.unlock() }
        if let flesh = known[figure.id] { return flesh }
        let flesh = Flesh(figure, rig)
        known[figure.id] = flesh
        return flesh
    }

    // MARK: Measuring

    private init?(_ figure: Figure, _ rig: Rig) {
        guard let model = SkinModel(figure) else { return nil }
        var rest = Pose()
        for bone in Bone.allCases { rest[bone] = bone.parent.map { rig.rest[$0.rawValue].inverse * rig.rest[bone.rawValue] } ?? rig.rest[bone.rawValue] }
        rest.hips = rig.places[0]
        let body = Body(rig, rest), open = model.shown(body, grips: (0, 0)), fist = model.shown(body, grips: (1, 1))
        // Which faces belong to which part. Where two parts meet, a face belongs to both.
        var faces: [[SIMD3<Int32>]] = Array(repeating: [], count: Bone.count)
        for face in model.faces {
            let (a, b, c) = (Int(face.x), Int(face.y), Int(face.z))
            if model.isLoose[a] || model.isLoose[b] || model.isLoose[c] { continue }
            var sums = InlineArray<22, Float>(repeating: 0)
            for n in [a, b, c] { for one in model.shares[n] { sums[one.bone.rawValue] += one.share / 3 } }
            for i in 0..<Bone.count where sums[i] > 0.34 {
                // One lock of hair hangs on a hand by mistake. Nothing is that far from its joint.
                guard max(simd_distance(open[a], rig.places[i]), simd_distance(open[b], rig.places[i]), simd_distance(open[c], rig.places[i])) < (i < Bone.leftShoulder.rawValue ? 70 : Bone.allCases[i].parent == .hips || Bone.allCases[i].name.hasSuffix("Leg") ? 65 : 40) else { continue }
                faces[i].append(face)
            }
        }
        let jobs = Bone.allCases.map { ($0, open) } + [(Bone.leftHand, fist), (.rightHand, fist)]
        let found = Shared<Part>(jobs.count), known = faces
        DispatchQueue.concurrentPerform(iterations: jobs.count) { n in
            let (bone, points) = jobs[n]
            found.values[n] = Self.measure(bone, known[bone.rawValue], points, from: rig.places[bone.rawValue])
        }
        parts = Array(found.values[0..<Bone.count])
        var fists = parts
        (fists[Bone.leftHand.rawValue], fists[Bone.rightHand.rawValue]) = (found.values[Bone.count], found.values[Bone.count + 1])
        self.fists = fists

        func limb(_ bones: [Bone], _ points: [simd_float3]) -> [Ball] {
            bones.flatMap { bone -> [Ball] in
                let next: simd_float3? = switch bone {
                case .leftArm, .rightArm, .leftForeArm, .rightForeArm, .leftUpLeg, .rightUpLeg, .leftLeg, .rightLeg, .leftFoot, .rightFoot: rig.places[bone.rawValue + 1]
                default: nil
                }
                return Self.row(bone, known[bone.rawValue], points, from: rig.places[bone.rawValue], to: next)
            }
        }
        let arms: [[Bone]] = Side.allCases.map { [$0.arm, $0.foreArm, $0.hand] }, legs: [[Bone]] = Side.allCases.map { [$0.upLeg, $0.leg, $0.foot, $0.toe] }
        limbs = arms.map { limb($0, open) } + legs.map { limb($0, open) }
        closed = arms.map { limb($0, fist) }
    }

    private final class Shared<Value>: @unchecked Sendable {
        let values: UnsafeMutableBufferPointer<Value?>
        init(_ count: Int) { values = .allocate(capacity: count); values.initialize(repeating: nil) }
        deinit { values.deinitialize(); values.deallocate() }
    }

    /// Hands and feet are thin, and need a closer look.
    private static func size(of bone: Bone) -> Float {
        switch bone {
        case .leftForeArm, .rightForeArm, .leftHand, .rightHand, .leftFoot, .rightFoot, .leftToe, .rightToe: 1.5
        default: 2
        }
    }

    /// Faces that lie together, so that from far away they count as one.
    private struct Patch {
        let faces: Range<Int>
        let middle: simd_float3
        let area: simd_float3
        let reach: Float
    }

    private static func measure(_ bone: Bone, _ faces: [SIMD3<Int32>], _ points: [simd_float3], from joint: simd_float3) -> Part? {
        guard faces.count > 11 else { return nil }
        var corners = faces.map { (points[Int($0.x)] - joint, points[Int($0.y)] - joint, points[Int($0.z)] - joint) }
        var low = simd_float3(repeating: 1e9), high = -low
        for (a, b, c) in corners { low = simd_min(low, simd_min(a, simd_min(b, c))); high = simd_max(high, simd_max(a, simd_max(b, c))) }
        let middle = (low + high) / 2, reach = corners.reduce(Float(0)) { max($0, simd_distance($1.0, middle), simd_distance($1.1, middle), simd_distance($1.2, middle)) }
        // Room for the middle of a thick limb that lies against it.
        let step: Float = size(of: bone), margin: Float = 11, from = low - margin, size = ((high - low + 2 * margin) / step).rounded(.up) + 1
        let w = Int(size.x), h = Int(size.y), d = Int(size.z), count = w * h * d
        func place(_ x: Int, _ y: Int, _ z: Int) -> simd_float3 { from + simd_float3(Float(x), Float(y), Float(z)) * step }

        // Inside is where the skin goes all the way round. That also works where a part is open towards the next one.
        var patches: [Patch] = []
        func cut(_ range: Range<Int>) {
            let middles = corners[range].map { ($0.0 + $0.1 + $0.2) / 3 }
            if range.count > 40 {
                let low = middles.reduce(middles[0]) { simd_min($0, $1) }, high = middles.reduce(middles[0]) { simd_max($0, $1) }, size = high - low
                let axis = size.x > size.y && size.x > size.z ? 0 : size.y > size.z ? 1 : 2, half = range.lowerBound + range.count / 2
                corners[range].sort { $0.0[axis] + $0.1[axis] + $0.2[axis] < $1.0[axis] + $1.1[axis] + $1.2[axis] }
                cut(range.lowerBound..<half)
                cut(half..<range.upperBound)
                return
            }
            let middle = middles.reduce(.zero, +) / Float(range.count)
            patches.append(Patch(
                faces: range, middle: middle, area: corners[range].reduce(.zero) { $0 + simd_cross($1.1 - $1.0, $1.2 - $1.0) / 2 },
                reach: corners[range].reduce(0) { max($0, simd_distance($1.0, middle), simd_distance($1.1, middle), simd_distance($1.2, middle)) }
            ))
        }
        cut(0..<corners.count)
        func isInside(_ p: simd_float3) -> Bool {
            var sum: Float = 0
            for patch in patches {
                let way = patch.middle - p, far = simd_length(way)
                if far > patch.reach * 2.2 { sum += simd_dot(patch.area, way) / (far * far * far); continue }
                for n in patch.faces {
                    let a = corners[n].0 - p, b = corners[n].1 - p, c = corners[n].2 - p, la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
                    sum += 2 * atan2(simd_dot(a, simd_cross(b, c)), la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb)
                }
            }
            return sum > 2 * .pi
        }
        // Under a sleeve there is an arm. Only what has the open air on one side is the surface.
        let outer = corners.filter { a, b, c in
            let middle = (a + b + c) / 3, way = simd_cross(b - a, c - a).unit(or: .up) * 0.7
            return isInside(middle + way) != isInside(middle - way)
        }
        guard !outer.isEmpty else { return nil }

        // The nearest place on the skin: exactly for everything next to it, and passed on from there.
        let nearest = UnsafeMutablePointer<simd_float3>.allocate(capacity: count), away = UnsafeMutablePointer<Float>.allocate(capacity: count)
        nearest.initialize(repeating: .zero, count: count)
        away.initialize(repeating: 1e9, count: count)
        defer { nearest.deallocate(); away.deallocate() }
        for (a, b, c) in outer {
            let lowest = simd_min(a, simd_min(b, c)), highest = simd_max(a, simd_max(b, c)), i = ((lowest - from) / step - 0.5).rounded(.down), j = ((highest - from) / step + 0.5).rounded(.up)
            for z in max(Int(i.z), 0)...min(Int(j.z), d - 1) { for y in max(Int(i.y), 0)...min(Int(j.y), h - 1) { for x in max(Int(i.x), 0)...min(Int(j.x), w - 1) {
                let p = place(x, y, z), spot = nearestPlace(p, a, b, c), far = simd_distance_squared(p, spot), n = (z * h + y) * w + x
                if far < away[n] { away[n] = far; nearest[n] = spot }
            } } }
        }
        var before: [(Int, Int, Int, Int)] = []
        for z in -1...1 { for y in -1...1 { for x in -1...1 where z < 0 || (z == 0 && (y < 0 || (y == 0 && x < 0))) { before.append((x, y, z, (z * h + y) * w + x)) } } }
        for _ in 0..<2 {
            for sign in [1, -1] {
                for k in 0..<count {
                    let n = sign > 0 ? k : count - 1 - k, x = n % w, y = n / w % h, z = n / (w * h), p = place(x, y, z)
                    for (i, j, l, step) in before {
                        let u = x + i * sign, v = y + j * sign, t = z + l * sign
                        guard u >= 0, v >= 0, t >= 0, u < w, v < h, t < d, away[n + step * sign] < 1e8 else { continue }
                        let spot = nearest[n + step * sign], far = simd_distance_squared(p, spot)
                        if far < away[n] { away[n] = far; nearest[n] = spot }
                    }
                }
            }
        }

        let values = UnsafeMutablePointer<Float>.allocate(capacity: count)
        if step < 2, bone != .leftForeArm, bone != .rightForeArm {
            // A hand is full of gaps between the fingers. Nothing gets in there, so it counts as if it were wrapped up tightly.
            let ways = (0..<180).map { n -> simd_float3 in let y = 1 - (Float(n) + 0.5) / 90, r = (1 - y * y).squareRoot(), a = Float(n) * 2.39996; return simd_float3(cos(a) * r, y, sin(a) * r) }
            let ends = ways.map { way in corners.reduce(-Float.infinity) { max($0, simd_dot($1.0, way), simd_dot($1.1, way), simd_dot($1.2, way)) } }
            for z in 0..<d { for y in 0..<h { for x in 0..<w {
                let p = place(x, y, z), n = (z * h + y) * w + x
                var most = -Float.infinity
                for k in 0..<ways.count { most = max(most, simd_dot(ways[k], p) - ends[k]) }
                values[n] = most
            } } }
            return Part(low: from, size: SIMD3(Int32(w), Int32(h), Int32(d)), step: step, values: values, middle: middle, reach: reach)
        }
        for z in 0..<d { for y in 0..<h { for x in 0..<w {
            let n = (z * h + y) * w + x, p = place(x, y, z), far = away[n].squareRoot()
            let isNear = p.x > low.x && p.y > low.y && p.z > low.z && p.x < high.x && p.y < high.y && p.z < high.z
            values[n] = isNear && isInside(p) ? -far : far
        } } }
        return Part(low: from, size: SIMD3(Int32(w), Int32(h), Int32(d)), step: step, values: values, middle: middle, reach: reach)
    }

    private static func nearestPlace(_ p: simd_float3, _ a: simd_float3, _ b: simd_float3, _ c: simd_float3) -> simd_float3 {
        let ab = b - a, ac = c - a, normal = simd_cross(ab, ac), size = simd_length_squared(normal)
        if size > 1e-8 {
            let w = p - a, v = simd_dot(simd_cross(w, ac), normal) / size, u = simd_dot(simd_cross(ab, w), normal) / size
            if v >= 0, u >= 0, v + u <= 1 { return a + ab * v + ac * u }
        }
        func edge(_ a: simd_float3, _ b: simd_float3) -> simd_float3 { let w = b - a; return a + w * min(max(simd_dot(p - a, w) / max(simd_length_squared(w), 1e-9), 0), 1) }
        let all = [edge(a, b), edge(b, c), edge(c, a)]
        return all.min { simd_distance_squared($0, p) < simd_distance_squared($1, p) } ?? a
    }

    /// Cuts a part of a limb into balls. `next` is the joint at its other end.
    private static func row(_ bone: Bone, _ faces: [SIMD3<Int32>], _ points: [simd_float3], from joint: simd_float3, to next: simd_float3?) -> [Ball] {
        // Places all over the skin, about as far apart everywhere.
        var skin: [simd_float3] = []
        for face in faces {
            let a = points[Int(face.x)] - joint, b = points[Int(face.y)] - joint, c = points[Int(face.z)] - joint
            let n = min(Int((max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)) / 1.2).rounded(.up)), 30)
            for i in 0...n { for j in 0...(n - i) { skin.append(a + (b - a) * (Float(i) / Float(n)) + (c - a) * (Float(j) / Float(n))) } }
        }
        guard skin.count > 20 else { return [] }
        let isLeft = bone == .leftHand, along: simd_float3 = next.map { simd_normalize($0 - joint) } ?? (bone == .leftToe || bone == .rightToe ? .ahead : simd_float3(isLeft ? 1 : -1, 0, 0))
        let side = simd_normalize(simd_cross(abs(along.y) > 0.9 ? .ahead : .up, along)), top = simd_cross(along, side)
        let places = skin.map { simd_dot($0, along) }.sorted(), far = next.map { simd_distance($0, joint) } ?? places[min(places.count * 99 / 100, places.count - 1)]
        let near: Float = next == nil ? max(places[places.count / 100], -2) : 0, length = far - near, count = max(Int((length / 5.2).rounded()), 1)
        return (0..<count).compactMap { n in
            let share = (Float(n) + 0.5) / Float(count), at = near + length * share, half = length / Float(count) * 0.5
            let ring = skin.filter { abs(simd_dot($0, along) - at) < max(half, 2) }
            guard ring.count > 8 else { return nil }
            func across(_ p: simd_float3) -> simd_float2 { simd_float2(simd_dot(p, side), simd_dot(p, top)) }
            // In the middle between the outermost places, whichever way one looks.
            let flat = ring.map(across)
            func ends(_ way: simd_float2) -> (Float, Float) {
                let all = flat.map { simd_dot($0, way) }.sorted()
                return (all[all.count * 3 / 100], all[min(all.count * 97 / 100, all.count - 1)])
            }
            let x = ends(simd_float2(1, 0)), y = ends(simd_float2(0, 1)), middle = simd_float2(x.0 + x.1, y.0 + y.1) / 2
            var thick = InlineArray<12, Float>(repeating: 0), least: Float = 1e9, most: Float = 0
            for k in 0..<12 {
                let angle = Float(k) / 12 * 2 * .pi - .pi, way = simd_float2(cos(angle), sin(angle))
                thick[k] = max(ends(way).1 - simd_dot(middle, way), 0.8)
                (least, most) = (min(least, thick[k]), max(most, thick[k]))
            }
            let isLast = next == nil && n == count - 1
            return Ball(bone: bone, share: share, middle: along * at + side * middle.x + top * middle.y, along: along, side: side, top: top, thick: thick, tip: isLast ? max(far - at, 1) : half, least: least, most: most)
        }
    }
}
