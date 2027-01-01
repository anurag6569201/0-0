import simd

/// What somebody draws before a round: one line, in centimetres, x to the right and y up. It becomes a solid thing, and the
/// hand holds it where the line starts.
///
/// Nothing here tries to guess what it is meant to be. Its shape and its weight decide what it is good for.
nonisolated struct Drawing: Codable, Hashable, Sendable {
    /// Everybody gets as much ink, and as much time.
    static let ink: Float = 210
    static let seconds: Float = 10
    /// Half the thickness of the line.
    static let radius: Float = 2.1
    /// What a centimetre of it weighs, in kilograms.
    private static let density: Float = 0.0165
    /// Centimetres from one point of the finished thing to the next.
    private static let step: Float = 4

    /// Drawn on the stage itself, measured from the middle of the floor. It appears exactly there.
    var isOnStage = false
    private(set) var points: [simd_float2] = []
    private(set) var length: Float = 0

    var inkLeft: Float { max(Self.ink - length, 0) }
    /// Shorter than this it is only a dot.
    var isUsable: Bool { length > 16 }

    /// Whether somebody could have drawn this by the rules. For what comes from another Mac.
    var isFair: Bool {
        guard points.count < 400, points.allSatisfy({ abs($0.x) < 1200 && abs($0.y) < 1200 }) else { return false }
        let real = zip(points, points.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
        return abs(real - length) < 1 && length < Self.ink + 1
    }

    /// Goes on with the line, as far as the ink reaches.
    mutating func add(_ point: simd_float2) {
        guard let last = points.last else { points = [point]; return }
        let way = point - last, far = simd_length(way)
        guard far > 1.2, inkLeft > 0.5 else { return }
        let share = min(inkLeft / far, 1)
        points.append(last + way * share)
        length += far * share
    }

    init(_ points: [simd_float2] = [], isOnStage: Bool = false) {
        self.isOnStage = isOnStage
        for point in points { add(point) }
    }

    // MARK: As a thing

    /// Points at equal distances along the line.
    var samples: [simd_float2] {
        guard points.count > 1 else { return points }
        let count = max(Int((length / Self.step).rounded()), 2)
        var result = [points[0]], walked: Float = 0, next = length / Float(count), index = 1
        while index < points.count, result.count < count {
            let piece = simd_distance(points[index - 1], points[index])
            if walked + piece >= next - 1e-3 {
                result.append(simd_mix(points[index - 1], points[index], simd_float2(repeating: piece > 0 ? (next - walked) / piece : 0)))
                next += length / Float(count)
            } else {
                walked += piece
                index += 1
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    /// The solid form of a part of the line, and where its middle is in the drawing.
    static func shape(of line: [simd_float2]) -> (shape: Thing.Shape, middle: simd_float2) {
        let middle = line.reduce(.zero, +) / Float(max(line.count, 1)), seen = line.map { $0 - middle }, count = Float(max(line.count, 1))
        let square = seen.reduce(simd_float2.zero) { $0 + $1 * $1 } / count, thick = radius * radius / 2
        let length = zip(line, line.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }, grip = seen.first ?? .zero
        // It hangs from the hand by its weight. A line that comes back to where it began has to be held by its edge.
        let balance = simd_length(grip), along = balance > 2 ? -grip / balance : simd_normalize((seen.dropFirst().first ?? simd_float2(0, 1)) - grip + simd_float2(0, 1e-3))
        let reach = seen.map { simd_dot($0 - grip, along) }.max() ?? 0
        // What is inside a closed line stops as much as the line itself.
        var area: Float = 0
        for i in seen.indices { let a = seen[i], b = seen[(i + 1) % seen.count]; area += a.x * b.y - a.y * b.x }
        let gap = simd_distance(seen.first ?? .zero, seen.last ?? .zero), closed = max(1 - gap / max(length * 0.25, 1), 0)
        let stride = max(line.count / 14, 1), corners = seen.indices.filter { $0 % stride == 0 || $0 == seen.count - 1 }.map { simd_float3(seen[$0].x, seen[$0].y, 0) }
        return (Thing.Shape(
            points: corners, radius: radius, mass: max(length * density, 0.25), inertia: simd_float3(square.y + thick, square.x + thick, square.x + square.y + thick) + simd_float3(repeating: 1),
            grip: simd_float3(grip.x, grip.y, 0), along: simd_float3(along.x, along.y, 0), face: .ahead, reach: max(reach, 8), balance: balance, cover: length * radius * 2 + abs(area) / 2 * closed
        ), middle)
    }

    // MARK: For the computer

    /// Something a person could have drawn in ten seconds, wobbles included.
    static func sketch(_ dice: inout Dice) -> Drawing {
        func wobble(_ line: [simd_float2], _ much: Float) -> Drawing {
            var drawing = Drawing(), off = simd_float2.zero
            for point in line {
                off = off * 0.8 + simd_float2(dice.number(-much, much), dice.number(-much, much))
                drawing.add(point + off)
            }
            return drawing
        }
        func straight(_ a: simd_float2, _ b: simd_float2) -> [simd_float2] { (0...24).map { simd_mix(a, b, simd_float2(repeating: Float($0) / 24)) } }
        func round(_ middle: simd_float2, _ wide: Float, _ tall: Float, turns: Float, from: Float) -> [simd_float2] {
            (0...Int(36 * abs(turns))).map { let a = from + (turns < 0 ? -1 : 1) * Float($0) / 36 * 2 * .pi; return middle + simd_float2(cos(a) * wide, sin(a) * tall) }
        }
        switch dice.count(0, 4) {
        case 0: return wobble(straight(simd_float2(-70, -30), simd_float2(74, 34)), 0.9)
        case 1:
            // A handle with a heavy end.
            let end = simd_float2(dice.number(-8, 8), 58)
            return wobble(straight(simd_float2(0, -24), end) + round(end + simd_float2(0, 10), 12, 9, turns: 1.9, from: -.pi / 2), 0.7)
        case 2: return wobble(round(simd_float2(0, 32), dice.number(24, 31), 34, turns: 1, from: -.pi / 2), 0.7)
        case 3: return wobble(straight(simd_float2(0, -30), simd_float2(5, 40)), 0.6)
        default: return wobble(straight(simd_float2(0, -40), simd_float2(2, 52)) + round(simd_float2(20, 52), 18, 20, turns: -0.55, from: .pi), 0.7)
        }
    }
}
