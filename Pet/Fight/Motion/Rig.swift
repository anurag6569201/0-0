import simd

/// The measurements of one character: where its joints are, how thick it is, and where its soles are.
nonisolated struct Rig: Sendable {
    /// From each joint to the next, as seen from the joint before it.
    let offsets: [simd_float3]
    /// How every joint is turned when the character stands with its arms out to the sides.
    let rest: [simd_quatf]
    /// And where it is then.
    let places: [simd_float3]
    /// Places on the body, as seen from a joint.
    struct Point: Sendable {
        let bone: Bone
        let place: simd_float3
    }
    /// The heel and the toe of the left foot, then of the right one, where they touch the floor.
    let soles: [Point]
    let crown: Point
    /// The middle of the fist, left and right.
    let fists: [Point]
    let shape: SolidShape
    /// How big the character is next to the first one.
    let size: Float

    let hipHeight: Float
    let legLength: Float
    let armLength: Float

    init(offsets: [simd_float3], rest: [simd_quatf], places: [simd_float3], toeTips: [simd_float3], crown: simd_float3, knuckles: [simd_float3], shape: SolidShape, size: Float) {
        self.offsets = offsets
        self.rest = rest
        self.places = places
        self.shape = shape
        self.size = size
        func below(_ bone: Bone, _ place: simd_float3) -> Point {
            Point(bone: bone, place: rest[bone.rawValue].inverse.act(simd_float3(place.x, 0, place.z) - places[bone.rawValue]))
        }
        soles = Side.allCases.flatMap { side in [below(side.foot, places[side.foot.rawValue]), below(side.toe, toeTips[side.rawValue])] }
        self.crown = Point(bone: .head, place: crown)
        fists = Side.allCases.map { Point(bone: $0.hand, place: knuckles[$0.rawValue]) }
        hipHeight = places[Bone.hips.rawValue].y
        func length(_ bones: [Bone]) -> Float { bones.reduce(0) { $0 + simd_length(offsets[$1.rawValue]) } }
        legLength = length([.leftLeg, .leftFoot])
        armLength = length([.leftForeArm, .leftHand])
    }

    /// The same pose with left and right swapped.
    func mirrored(_ pose: Pose) -> Pose {
        let body = Body(self, pose)
        var turns = InlineArray<22, simd_quatf>(repeating: .still), result = Pose()
        for bone in Bone.allCases {
            let other = bone.opposite
            turns[bone.rawValue] = (body.turn(other) * rest[other.rawValue].inverse).mirrored * rest[bone.rawValue]
        }
        for bone in Bone.allCases {
            result[bone] = bone.parent.map { turns[$0.rawValue].inverse * turns[bone.rawValue] } ?? turns[bone.rawValue]
        }
        result.hips = pose.hips.mirrored
        return result
    }

    /// Half the thickness of a part of an arm or a leg, `t` of the way along it.
    func radius(of bone: Bone, _ t: Float) -> Float {
        switch bone {
        case .leftArm, .rightArm: shape.radius("Arm", t)
        case .leftForeArm, .rightForeArm: shape.radius("ForeArm", t)
        case .leftHand, .rightHand: shape.radius("Hand", t)
        case .leftUpLeg, .rightUpLeg: shape.radius("UpLeg", t)
        case .leftLeg, .rightLeg: shape.radius("Leg", t)
        default: shape.radius("Foot", t)
        }
    }
}

/// Where every joint of a body is in a pose, for a body that stands at the origin and faces along z.
nonisolated struct Body: Sendable {
    private var places: InlineArray<22, simd_float3>
    private var turns: InlineArray<22, simd_quatf>

    init(_ rig: Rig, _ pose: Pose) {
        places = InlineArray(repeating: .zero)
        turns = InlineArray(repeating: .still)
        places[0] = pose.hips
        turns[0] = pose[0]
        update(rig, pose, from: 1)
    }

    /// Works out every joint from `first` on again.
    mutating func update(_ rig: Rig, _ pose: Pose, from first: Int) {
        for i in first..<Bone.count {
            let parent = Self.parents[i]
            places[i] = places[parent] + turns[parent].act(rig.offsets[i])
            turns[i] = turns[parent] * pose[i]
        }
    }
    private static let parents: [Int] = Bone.allCases.map { $0.parent?.rawValue ?? 0 }

    func place(_ bone: Bone) -> simd_float3 { places[bone.rawValue] }
    func turn(_ bone: Bone) -> simd_quatf { turns[bone.rawValue] }
    func place(_ point: Rig.Point) -> simd_float3 { places[point.bone.rawValue] + turns[point.bone.rawValue].act(point.place) }
}
