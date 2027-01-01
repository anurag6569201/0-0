import simd

/// The joints that move in a fight. The fingers follow from the shape of the hand, see `HandShape`.
///
/// A parent always comes before its children, so one pass through the list is enough to pose a body.
nonisolated enum Bone: Int, CaseIterable, Sendable {
    case hips, spine, spine1, spine2, neck, head
    case leftShoulder, leftArm, leftForeArm, leftHand
    case rightShoulder, rightArm, rightForeArm, rightHand
    case leftUpLeg, leftLeg, leftFoot, leftToe
    case rightUpLeg, rightLeg, rightFoot, rightToe

    static let count = 22

    var parent: Bone? { Self.parents[rawValue] }
    /// The same joint on the other side of the body.
    var opposite: Bone { Self.opposites[rawValue] }
    /// What Mixamo calls it, without the prefix.
    var name: String { Self.names[rawValue] }

    private static let parents: [Bone?] = [
        nil, .hips, .spine, .spine1, .spine2, .neck,
        .spine2, .leftShoulder, .leftArm, .leftForeArm,
        .spine2, .rightShoulder, .rightArm, .rightForeArm,
        .hips, .leftUpLeg, .leftLeg, .leftFoot,
        .hips, .rightUpLeg, .rightLeg, .rightFoot,
    ]
    private static let opposites: [Bone] = [
        .hips, .spine, .spine1, .spine2, .neck, .head,
        .rightShoulder, .rightArm, .rightForeArm, .rightHand,
        .leftShoulder, .leftArm, .leftForeArm, .leftHand,
        .rightUpLeg, .rightLeg, .rightFoot, .rightToe,
        .leftUpLeg, .leftLeg, .leftFoot, .leftToe,
    ]
    private static let names = [
        "Hips", "Spine", "Spine1", "Spine2", "Neck", "Head",
        "LeftShoulder", "LeftArm", "LeftForeArm", "LeftHand",
        "RightShoulder", "RightArm", "RightForeArm", "RightHand",
        "LeftUpLeg", "LeftLeg", "LeftFoot", "LeftToeBase",
        "RightUpLeg", "RightLeg", "RightFoot", "RightToeBase",
    ]
}

nonisolated enum Side: Int, CaseIterable, Codable, Sendable {
    case left, right

    var other: Side { self == .left ? .right : .left }
    /// Left is where x is positive, for a body that faces along z.
    var sign: Float { self == .left ? 1 : -1 }

    var upLeg: Bone { self == .left ? .leftUpLeg : .rightUpLeg }
    var leg: Bone { self == .left ? .leftLeg : .rightLeg }
    var foot: Bone { self == .left ? .leftFoot : .rightFoot }
    var toe: Bone { self == .left ? .leftToe : .rightToe }
    var shoulder: Bone { self == .left ? .leftShoulder : .rightShoulder }
    var arm: Bone { self == .left ? .leftArm : .rightArm }
    var foreArm: Bone { self == .left ? .leftForeArm : .rightForeArm }
    var hand: Bone { self == .left ? .leftHand : .rightHand }
}
