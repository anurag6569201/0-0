import simd

/// The timing of a recorded way of going down.
///
/// The fall itself takes as long as falling takes, because everybody has seen things fall and knows how that looks. Only what comes before it
/// and after it, staggering and coming to rest, is a little quicker than it was.
nonisolated struct Fall: Sendable {
    /// Where the recording is after every sixtieth of a second, and how high the hips are then.
    private let moments: [Float]
    private let heights: [Float]
    /// When nothing holds the body any more, as a number in those lists.
    private let begins: Int
    /// Seconds until the body is on the floor, and until it lies still.
    let lands: Float
    let length: Float
    private static let rate: Float = 60, rush: Float = 1.3

    /// `from`, `lands` and `to` are moments of the recording, and `place` says how high the hips and the lowest part of the body are in a pose.
    init(_ clip: MotionClip, from: Float, lands: Float, to: Float, place: (Pose) -> (hips: Float, lowest: Float)) {
        let times = Array(stride(from: from, through: max(lands, from), by: 1 / Self.rate)), places = times.map { place(clip.pose(at: $0)) }, top = places.map(\.hips).max() ?? 0
        // From when the feet leave the floor, or else from when the hips start to sink.
        let begin = times[min(places.lastIndex { $0.hips >= top * 0.94 } ?? 0, places.firstIndex { $0.lowest > 3 } ?? .max)]
        var moments = [from]
        while moments.last! < to, moments.count < 1000 {
            let now = moments.last!, isFalling = Ease.ramp(now, begin - 0.12, begin) * (1 - Ease.ramp(now, lands, lands + 0.12))
            moments.append(min(now + (Self.rush + (1 - Self.rush) * isFalling) / Self.rate, to))
        }
        self.moments = moments
        heights = moments.map { place(clip.pose(at: $0)).hips }
        begins = moments.firstIndex { $0 >= begin } ?? 0
        self.lands = Float(moments.firstIndex { $0 >= lands } ?? moments.count - 1) / Self.rate
        length = Float(moments.count - 1) / Self.rate
    }

    /// The moment of the recording that is shown after so many seconds.
    func moment(at time: Float) -> Float {
        let place = min(max(time * Self.rate, 0), Float(moments.count - 1)), index = Int(place)
        return index + 1 < moments.count ? moments[index] + (moments[index + 1] - moments[index]) * (place - Float(index)) : moments[index]
    }

    /// Somebody who was hit in the middle of a jump joins it on the way.
    struct Flight: Sendable {
        /// Where in the recorded fall that is, in seconds.
        let from: Float
        /// Seconds until the hips are down, and how much quicker the recording goes until then.
        let lasts: Float
        let pace: Float
        /// How far the recorded fall has come after so many seconds.
        func time(after time: Float) -> Float { from + min(time, lasts) * pace + max(time - lasts, 0) }
    }

    /// `height` is how high the hips are, and `speed` how quickly they go up. Nil when the floor is too near to fall any other way than from
    /// standing.
    func joined(at height: Float, speed: Float, gravity: Float) -> Flight? {
        let low = heights[min(Int(lands * Self.rate), heights.count - 1)], under = speed * speed + 2 * gravity * (height - low)
        guard under > 0 else { return nil }
        let lasts = (speed + under.squareRoot()) / gravity
        guard lasts > 0.26, let top = heights.indices.max(by: { heights[$0] < heights[$1] }) else { return nil }
        // As high and as quick as it is now, but before the body tips over.
        func off(_ k: Int) -> Float {
            let rise = (heights[min(k + 1, heights.count - 1)] - heights[max(k - 1, 0)]) * Self.rate / 2, far = (heights[k] - height) / 10, quick = (rise - speed) / 120
            return far * far + quick * quick
        }
        let from = Float((min(begins, top)...min(top + 4, heights.count - 1)).min { off($0) < off($1) }!) / Self.rate
        return Flight(from: from, lasts: lasts, pace: min(max((lands - from) / lasts, 0.7), 1.4))
    }
}
