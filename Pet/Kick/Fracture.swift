import CoreGraphics
import Foundation

/// A flat, convex piece of glass. Points are measured from the middle of the window with y up, and run
/// counterclockwise.
nonisolated struct GlassPiece: Sendable {
    var outline: [CGPoint]
    /// How far it has been knocked out of place, in points and radians.
    var shift = CGVector.zero
    var turn: CGFloat = 0
    /// Which way it leans, as the x and y of its normal. This is what makes pieces catch the light differently.
    var lean = CGVector.zero
    /// How firmly it still sits in the window, from 0 to 1.
    var grip: CGFloat = 1
    /// False for a window without a scratch.
    var isCracked = false

    var area: CGFloat {
        var sum: CGFloat = 0
        for (a, b) in zip(outline, outline.dropFirst() + outline.prefix(1)) { sum += a.x * b.y - b.x * a.y }
        return sum / 2
    }

    var center: CGPoint {
        let n = CGFloat(max(outline.count, 1))
        return CGPoint(x: outline.reduce(0) { $0 + $1.x } / n, y: outline.reduce(0) { $0 + $1.y } / n)
    }

    /// The part on the side of a line that `normal` points away from.
    func cut(through point: CGPoint, normal: CGVector) -> GlassPiece {
        func side(_ p: CGPoint) -> CGFloat { (p.x - point.x) * normal.dx + (p.y - point.y) * normal.dy }
        var result: [CGPoint] = []
        for (a, b) in zip(outline, outline.dropFirst() + outline.prefix(1)) {
            let da = side(a), db = side(b)
            if da <= 0 { result.append(a) }
            if da < 0 && db > 0 || da > 0 && db < 0 {
                let t = da / (da - db)
                result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        var piece = self
        piece.outline = result
        return piece
    }

    func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        zip(outline, outline.dropFirst() + outline.prefix(1)).allSatisfy { a, b in
            let dx = b.x - a.x, dy = b.y - a.y
            return (dx * (point.y - a.y) - dy * (point.x - a.x)) / max(hypot(dx, dy), 0.001) >= -tolerance
        }
    }

    func isTouching(_ other: GlassPiece) -> Bool {
        func middles(_ piece: GlassPiece) -> [CGPoint] {
            zip(piece.outline, piece.outline.dropFirst() + piece.outline.prefix(1)).map { CGPoint(x: ($0.x + $1.x) / 2, y: ($0.y + $1.y) / 2) }
        }
        return middles(self).contains { other.contains($0, tolerance: 0.8) } || middles(other).contains { contains($0, tolerance: 0.8) }
    }
}

/// Breaks glass the way glass breaks: cracks run away from the point that was hit, shorter ones join them, and
/// the pieces are small near that point and large further away.
nonisolated enum Fracture {
    struct Impact: Sendable {
        /// Measured from the middle of the window.
        let point: CGPoint
        /// Everything this close is knocked out at once.
        let hole: CGFloat
        /// How far the damage goes.
        let reach: CGFloat
    }

    /// The outline of everything that is left, without its dents.
    static func hull(of pieces: [GlassPiece]) -> [CGPoint] {
        let points = pieces.flatMap(\.outline).sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard points.count > 2 else { return points }
        func half(_ points: [CGPoint]) -> [CGPoint] {
            var result: [CGPoint] = []
            for point in points {
                while result.count > 1 {
                    let a = result[result.count - 2], b = result[result.count - 1]
                    if (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x) > 0.5 { break }
                    result.removeLast()
                }
                result.append(point)
            }
            return Array(result.dropLast())
        }
        return half(points) + half(points.reversed())
    }

    static func pane(size: CGSize) -> GlassPiece {
        let w = size.width / 2, h = size.height / 2
        return GlassPiece(outline: [CGPoint(x: -w, y: -h), CGPoint(x: w, y: -h), CGPoint(x: w, y: h), CGPoint(x: -w, y: h)])
    }

    /// Returns what is still in the window, and what has come loose.
    static func shatter(
        _ pieces: [GlassPiece], by impact: Impact, using generator: inout some RandomNumberGenerator
    ) -> (left: [GlassPiece], loose: [GlassPiece]) {
        let seeds = pattern(around: impact, using: &generator)
        var left: [GlassPiece] = [], loose: [GlassPiece] = []
        for piece in pieces {
            // Pieces further away keep the cracks they have.
            let isNear = piece.contains(impact.point, tolerance: impact.reach)
            for cell in isNear ? cut(piece, at: seeds) : [piece] {
                guard isNear else { left.append(cell); continue }
                var cell = cell
                let area = cell.area, center = cell.center
                guard area > 9 else { continue }
                let dx = center.x - impact.point.x, dy = center.y - impact.point.y, distance = max(hypot(dx, dy), 0.1)
                let near = max(1 - distance / impact.reach, 0)
                func random(_ range: ClosedRange<CGFloat>) -> CGFloat { .random(in: range, using: &generator) }

                let give = near * near
                cell.isCracked = true
                cell.shift.dx += dx / distance * give * random(0.6...3.4)
                cell.shift.dy += dy / distance * give * random(0.6...3.4) - give * random(0...1.2)
                cell.turn += give * random(-0.045...0.045)
                let tilt = random(0...(2 * .pi)), amount = 0.02 + near * random(0.03...0.22)
                cell.lean.dx += cos(tilt) * amount
                cell.lean.dy += sin(tilt) * amount
                cell.grip = min(cell.grip, (0.25 + 0.75 * min((distance - impact.hole) / (impact.reach * 0.7), 1)) * random(0.75...1))

                let edge = max(distance - sqrt(area) * 0.4, 0)
                let chance = pow(max(1 - (edge - impact.hole) / (impact.reach * 0.42), 0), 2) * 0.62
                let falls = edge < impact.hole * 0.75 || (area < impact.hole * impact.hole * 3.5 && random(0...1) < chance)
                if falls { loose.append(cell) } else { left.append(cell) }
            }
        }
        dropUnsupported(&left, into: &loose)
        return (left, loose)
    }

    /// Drops the pieces near `point` that hardly held on.
    static func shake(_ pieces: [GlassPiece], at point: CGPoint, reach: CGFloat, force: CGFloat) -> (left: [GlassPiece], loose: [GlassPiece]) {
        var left: [GlassPiece] = [], loose: [GlassPiece] = []
        for piece in pieces {
            let center = piece.center, near = max(1 - hypot(center.x - point.x, center.y - point.y) / reach, 0)
            if piece.isCracked, piece.grip < force * near { loose.append(piece) } else { left.append(piece) }
        }
        dropUnsupported(&left, into: &loose)
        return (left, loose)
    }

    /// The middles of the cells the glass breaks into, on rings around the impact.
    private static func pattern(around impact: Impact, using generator: inout some RandomNumberGenerator) -> [CGPoint] {
        var seeds = [CGPoint(x: impact.point.x, y: impact.point.y)]
        var radius = impact.hole * 0.62, ring = 0
        while radius < impact.reach {
            // Fewer cracks reach the far side, so the pieces there are long and large.
            let count = [7, 10, 12, 11, 9, 8][min(ring, 5)]
            let start = CGFloat.random(in: 0...1, using: &generator)
            for index in 0..<count where ring < 2 || CGFloat.random(in: 0...1, using: &generator) > 0.14 {
                let angle = (CGFloat(index) + start + .random(in: -0.3...0.3, using: &generator)) / CGFloat(count) * 2 * .pi
                let distance = radius * .random(in: 0.84...1.2, using: &generator)
                seeds.append(CGPoint(x: impact.point.x + cos(angle) * distance, y: impact.point.y + sin(angle) * distance))
            }
            radius *= 1.62
            ring += 1
        }
        return seeds
    }

    /// Divides a piece among the seeds: every part goes to the seed that is nearest to it.
    private static func cut(_ piece: GlassPiece, at seeds: [CGPoint]) -> [GlassPiece] {
        seeds.compactMap { seed in
            var cell = piece
            for other in seeds where other != seed {
                let normal = CGVector(dx: other.x - seed.x, dy: other.y - seed.y)
                cell = cell.cut(through: CGPoint(x: (seed.x + other.x) / 2, y: (seed.y + other.y) / 2), normal: normal)
                if cell.outline.count < 3 { return nil }
            }
            return cell
        }
    }

    /// Nothing can hang in the air: only what is still joined to the largest part stays.
    private static func dropUnsupported(_ pieces: inout [GlassPiece], into loose: inout [GlassPiece]) {
        guard pieces.count > 1 else { return }
        var group = Array(repeating: -1, count: pieces.count), areas: [CGFloat] = []
        for start in pieces.indices where group[start] < 0 {
            let id = areas.count
            var queue = [start], area: CGFloat = 0
            group[start] = id
            while let next = queue.popLast() {
                area += pieces[next].area
                for other in pieces.indices where group[other] < 0 && pieces[next].isTouching(pieces[other]) {
                    group[other] = id
                    queue.append(other)
                }
            }
            areas.append(area)
        }
        guard areas.count > 1, let largest = areas.indices.max(by: { areas[$0] < areas[$1] }) else { return }
        loose += zip(pieces, group).filter { $1 != largest }.map(\.0)
        pieces = zip(pieces, group).filter { $1 == largest }.map(\.0)
    }
}
