import simd

/// A recorded passage that goes on for as long as it has to, such as standing ready or walking.
///
/// It is kept as plans. That way someone of another size does it in their own proportions, and a guard or a limp can be
/// added on top.
nonisolated struct Loop: Sendable {
    typealias Contacts = (left: Bool, right: Bool)

    private let plans: [BodyPlan]
    private let contacts: [Contacts]
    /// Seconds for one round.
    let length: Float
    /// How far one round goes, at the first character's size.
    let travel: simd_float3

    /// `spread` is how much of the recorded way over the floor is kept, sideways and ahead. Everything on the floor is
    /// drawn together by the same amount, so a foot that stands still keeps standing still.
    init?(_ passage: Passage, in library: MotionLibrary) {
        guard let recording = library.recording(for: passage) else { return nil }
        let rig = library.rig, rate = MotionClip.rate, clip = recording.clip, to = min(passage.to ?? clip.duration, clip.duration)
        let count = Int(((to - passage.from) * rate).rounded())
        guard count > 1 else { return nil }
        // A round that is closed comes back to where it began, so its last frame is the first one again.
        var times = (0..<(passage.isBackAndForth ? count + 1 : count)).map { passage.from + Float($0) / rate }
        if passage.isBackAndForth { times += times.dropFirst().dropLast().reversed() }
        var poses = times.map { clip.pose(at: $0) }, contacts = times.map { recording.contact(at: $0) }, end = passage.isBackAndForth ? poses[0].hips : clip.pose(at: to).hips
        if passage.isHalf {
            let first = poses[0].hips, half = end
            poses += poses.map { pose in
                var other = rig.mirrored(pose)
                other.hips = simd_float3(half.x - (pose.hips.x - first.x), pose.hips.y, half.z + pose.hips.z - first.z)
                return other
            }
            contacts += contacts.map { (left: $0.right, right: $0.left) }
            end = simd_float3(first.x, half.y, 2 * half.z - first.z)
        }
        let spread = simd_float3(passage.spread.x, 1, passage.spread.y)
        var plans = poses.map { BodyPlan($0, rig: rig) }
        let start = poses[0].hips.flat * spread, whole = (end - poses[0].hips).flat * spread
        travel = whole
        length = Float(poses.count) / rate

        // Everything as seen from a root that moves along evenly, with the body above it on average.
        func root(_ i: Int) -> simd_float3 { start + whole * (Float(i) / Float(poses.count)) }
        let offsets = poses.indices.map { poses[$0].hips.flat * spread - root($0) }, middle = offsets.reduce(.zero, +) / Float(offsets.count)
        for side in Side.allCases {
            // What is lost in breadth by drawing the floor together is given back as one fixed step to the side.
            let usual = plans.reduce(simd_float3.zero) { $0 + $1[foot: side].place.flat } / Float(plans.count), back = (usual - usual * spread).flat
            for i in plans.indices {
                let foot = plans[i][foot: side].place, place = (foot.flat + poses[i].hips.flat) * spread + back - root(i) - middle
                plans[i][foot: side].place = simd_float3(place.x, foot.y, place.z)
            }
        }
        for i in plans.indices { plans[i].hips += offsets[i] - middle }
        self.plans = plans
        self.contacts = contacts
    }

    private func place(_ time: Float) -> (index: Int, next: Int, share: Float) {
        let rounds = time / length, position = (rounds - rounds.rounded(.down)) * Float(plans.count), index = min(Int(position), plans.count - 1)
        return (index, (index + 1) % plans.count, position - Float(index))
    }

    func plan(at time: Float) -> BodyPlan {
        let (index, next, share) = place(time)
        return plans[index].mixed(with: plans[next], share)
    }

    func contact(at time: Float) -> Contacts { contacts[place(time).index] }

    /// The moment in a round that looks most like this plan, to get into it without a detour.
    func moment(like plan: BodyPlan) -> Float {
        func unlike(_ other: BodyPlan) -> Float {
            var sum = simd_length_squared(other.chest - plan.chest) * 900 + simd_length_squared(other.pelvis - plan.pelvis) * 600 + (other.hips.y - plan.hips.y) * (other.hips.y - plan.hips.y)
            for side in Side.allCases {
                sum += simd_length_squared((other[foot: side].place - other.hips.flat) - (plan[foot: side].place - plan.hips.flat)) * 1.2
                sum += simd_length_squared(other[hand: side].place - plan[hand: side].place) * 0.5
            }
            return sum
        }
        let best = plans.indices.min { unlike(plans[$0]) < unlike(plans[$1]) } ?? 0
        return Float(best) / Float(plans.count) * length
    }
}
