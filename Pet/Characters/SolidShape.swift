import SceneKit
import simd

/// How much room a body takes up, in centimetres and in the pose it was modelled in. `Tools/characters/solid.py` measures it.
nonisolated struct SolidShape: Decodable, Sendable {
    /// The outline of the trunk and the head.
    struct Trunk: Decodable, Sendable {
        /// Heights of the knee, the hip joint, the three joints of the back, the neck, the head and the top of it.
        let marks: [Float]
        /// For every level, how far forward the middle is, and how far out the surface is in every direction.
        let axis: [Float]
        let table: [Float]

        private static let steps: Float = 4
        private var sectors: Int { table.count / axis.count }

        func level(at height: Float) -> Float {
            guard height > marks[0] else { return (height - marks[0]) / (marks[1] - marks[0]) }
            for i in 1..<marks.count where height <= marks[i] { return Float(i - 1) + (height - marks[i - 1]) / max(marks[i] - marks[i - 1], 0.01) }
            return Float(marks.count - 1) + (height - marks[marks.count - 1]) / 20
        }

        /// How far a point is outside the surface, below zero inside, and the way out. Nil where there is no trunk.
        func distance(_ p: simd_float3) -> (away: Float, out: simd_float3)? {
            let level = level(at: p.y)
            // The legs have shapes of their own.
            guard level > 1, level < Float(marks.count) - 0.6 else { return nil }
            let row = min(max(level * Self.steps, 0), Float(axis.count) - 1.001), i = Int(row), down = row - Float(i), n = sectors
            let z = p.z - (axis[i] + (axis[i + 1] - axis[i]) * down), far = hypot(p.x, z)
            let turn = (atan2(z, p.x) + .pi) / (2 * .pi) * Float(n) - 0.5, whole = turn.rounded(.down), t = turn - whole
            let j = (Int(whole) % n + n) % n, k = (j + 1) % n
            func at(_ i: Int) -> Float { table[i * n + j] * (1 - t) + table[i * n + k] * t }
            // Rounds off at the top of the head, and begins gently at the hips.
            let fade = min(max((Float(marks.count) - 0.6 - level) / 0.6, 0), 1) * min((level - 1) / 0.4, 1)
            let out = far > 0.3 ? simd_float3(p.x / far, 0, z / far) : simd_float3(0, 0, 1)
            return (far - (at(i) * (1 - down) + at(i + 1) * down) * fade, out)
        }
    }

    let shape: Trunk
    /// Half the thickness at both ends of every part of an arm and a leg.
    let limbs: [String: [Float]]

    init?(_ figure: Figure) {
        let id = figure.hasOwnBody ? figure.id : Figure.jackie.id
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("\(PetConfig.assetsDirectory)/characters/\(id)/solid.json"),
              let data = try? Data(contentsOf: file), let known = try? JSONDecoder().decode(SolidShape.self, from: data),
              ["Arm", "ForeArm", "Hand", "UpLeg", "Leg", "Foot"].allSatisfy({ known.limbs[$0]?.count == 2 }) else { return nil }
        self = known
    }

    func radius(_ part: String, _ t: Float) -> Float {
        guard let ends = limbs[part] else { return 0 }
        return ends[0] + (ends[1] - ends[0]) * min(max(t, 0), 1)
    }
}
