import simd

/// A value that changes over time, given at a few moments. It passes through all of them without overshooting, and rests
/// where two of them are equal.
nonisolated struct Track: Sendable {
    private let times: [Float]
    private let values: [simd_float3]
    private let slopes: [simd_float3]

    static let none = Track([(Float, simd_float3)]())

    init(_ keys: [(Float, simd_float3)]) {
        times = keys.map(\.0)
        values = keys.map(\.1)
        var slopes = Array(repeating: simd_float3.zero, count: keys.count)
        if keys.count > 2 {
            for i in 1..<(keys.count - 1) {
                let before = (values[i] - values[i - 1]) / max(times[i] - times[i - 1], 1e-4), after = (values[i + 1] - values[i]) / max(times[i + 1] - times[i], 1e-4)
                for axis in 0..<3 where before[axis] * after[axis] > 0 {
                    // The gentler side counts for more, which keeps the curve between its points.
                    slopes[i][axis] = 2 * before[axis] * after[axis] / (before[axis] + after[axis])
                }
            }
        }
        self.slopes = slopes
    }

    init(_ keys: [(Float, Float)]) { self.init(keys.map { ($0.0, simd_float3($0.1, 0, 0)) }) }

    func at(_ time: Float) -> simd_float3 {
        guard let first = times.first, let last = times.last else { return .zero }
        if time <= first { return values[0] }
        if time >= last { return values[values.count - 1] }
        var i = 0
        while time > times[i + 1] { i += 1 }
        let length = times[i + 1] - times[i], t = (time - times[i]) / max(length, 1e-4), s = 1 - t
        let a = values[i] * ((1 + 2 * t) * s * s), b = values[i + 1] * (t * t * (3 - 2 * t))
        return a + b + slopes[i] * (length * t * s * s) - slopes[i + 1] * (length * t * t * s)
    }

    func number(_ time: Float) -> Float { at(time).x }
}
