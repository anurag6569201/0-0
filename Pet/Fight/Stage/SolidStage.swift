import simd

/// Makes the two fighters solid in every picture, just before it is drawn: on the desktop, in the replay, in films and in clips.
///
/// The fight itself knows them only as a few rounded rods in one line, because both sides have to be equal and two Macs have to agree.
/// Here it is the real bodies, as far apart to the side as they are drawn. So this is also where a blow reaches over to the other one.
nonisolated final class SolidStage {
    /// Everything that is drawn: the fighters, and what they hold, by fighter.
    struct Scene: Sendable {
        var pictures: [FighterPicture]
        var held: [Int: (place: simd_float3, turn: simd_quatf)] = [:]
    }

    private let solid: SolidBodies
    private let rigs: [Rig]
    /// How far apart to the side they were drawn last.
    private var apart: Float?

    /// Measures the bodies if nobody has done that yet, which takes a moment.
    init?(_ figures: [(Figure, Rig)], anatomy: Anatomy? = .shared) {
        guard let anatomy else { return nil }
        let bodies = figures.compactMap { figure, rig in Flesh.of(figure, rig).map { ($0, rig) } }
        guard bodies.count == figures.count else { return nil }
        solid = SolidBodies(bodies, anatomy: anatomy)
        rigs = figures.map(\.1)
    }

    func reset() {
        solid.reset()
        apart = nil
    }
    #if DEBUG
    var story: [String]? { get { solid.story } set { solid.story = newValue } }
    #endif

    /// The same pictures with nothing inside anything else. `things` are the ones that somebody holds, without the depth their holder is
    /// drawn at. `deltaTime` are the seconds since the last picture, as the fight counts them.
    func settle(_ pictures: [FighterPicture], things: [Thing] = [], deltaTime: Float?) -> Scene {
        guard pictures.count == rigs.count else { return Scene(pictures: pictures) }
        let pictures = passing(pictures, deltaTime: deltaTime)
        var shown = pictures.indices.map { i in self.shown(pictures[i], rigs[i], across: (pictures.count > 1 ? pictures[1 - i].depth : 0) - pictures[i].depth) }
        for thing in things {
            guard let i = thing.holder, shown.indices.contains(i) else { continue }
            shown[i].held = SolidBodies.Held(
                hand: pictures[i].facing > 0 ? .rightHand : .leftHand, points: Self.surface(of: thing), radius: thing.shape.radius, place: thing.place + simd_float3(0, 0, pictures[i].depth), turn: thing.turn
            )
        }
        solid.settle(&shown, deltaTime: deltaTime)
        var scene = Scene(pictures: pictures)
        for i in pictures.indices {
            scene.pictures[i].pose = pictures[i].facing > 0 ? shown[i].pose : rigs[i].mirrored(shown[i].pose)
            if let held = shown[i].held { scene.held[i] = (held.place, held.turn) }
        }
        return scene
    }

    /// What somebody holds, part of the way from one step of the match to the next.
    static func held(_ arena: Arena, before: Arena, share: Float) -> [Thing] {
        arena.things.filter { $0.holder != nil }.map { thing in
            guard let last = before.things.first(where: { $0.id == thing.id }) else { return thing }
            var now = thing
            now.place = simd_mix(last.place, thing.place, simd_float3(repeating: share))
            now.turn = last.turn.toward(thing.turn, share)
            return now
        }
    }

    /// Places all over a thing that something can touch.
    private static func surface(of thing: Thing) -> [simd_float3] {
        if case .drawing = thing.kind { return thing.shape.points }
        // The corners of a tile, and more places in between.
        let points = thing.shape.points, low = points.reduce(points[0]) { simd_min($0, $1) }, high = points.reduce(points[0]) { simd_max($0, $1) }
        return (0..<5).flatMap { i in (0..<5).flatMap { j in [low.z, high.z].map { simd_float3(low.x + (high.x - low.x) * Float(i) / 4, low.y + (high.y - low.y) * Float(j) / 4, $0) } } }
    }

    // MARK: Past each other

    /// How far apart to the side they still are when a blow lands. The arm or the leg does the rest.
    private static let inLine: Float = 9

    /// For a blow they come into one line, so that it meets the middle of the other one, and heads and trunks go past each other. All of
    /// that is towards the viewer or away, so from the front nobody notices.
    private func passing(_ pictures: [FighterPicture], deltaTime: Float?) -> [FighterPicture] {
        guard pictures.count == 2 else { return pictures }
        var pictures = pictures
        let usual = abs(pictures[0].depth - pictures[1].depth), share = pictures.reduce(0) { max($0, $1.strike?.share ?? 0) }
        guard usual > 0.1 else { return pictures }
        let balls = pictures.indices.map { self.balls(pictures[$0], rigs[$0]) }
        var goal = usual > Self.inLine ? usual + (Self.inLine - usual) * share : usual
        for a in balls[0] { for b in balls[1] {
            let room = a.radius + b.radius, far = simd_length_squared(simd_float2(a.middle.x - b.middle.x, a.middle.y - b.middle.y)), side = a.middle.z - b.middle.z
            guard far < room * room else { continue }
            // Their middles may be off to one side already.
            goal = max(goal, (room * room - far).squareRoot() - side * (pictures[0].depth > pictures[1].depth ? 1 : -1))
        } }
        let most = 260 * (deltaTime ?? 1), last = apart ?? goal, now = last + min(max(goal - last, -most), most)
        apart = now
        for i in 0..<2 { pictures[i].depth *= now / usual }
        return pictures
    }

    /// The head, the chest and the hips as balls on the stage, without the depth.
    private func balls(_ picture: FighterPicture, _ rig: Rig) -> [(middle: simd_float3, radius: Float)] {
        let pose = picture.facing > 0 ? picture.pose : rig.mirrored(picture.pose), body = Body(rig, pose), turn = simd_quatf(angle: picture.facing * (.pi / 2 + picture.yaw), axis: .up), size = rig.size
        func stage(_ place: simd_float3) -> simd_float3 { picture.place + turn.act(place) * size }
        func front(_ bone: Bone, _ far: Float) -> simd_float3 { body.place(bone) + (body.turn(bone) * rig.rest[bone.rawValue].inverse).act(.ahead) * far }
        return [
            (stage(simd_mix(body.place(.head), body.place(rig.crown), simd_float3(repeating: 0.45))), 10.5 * size), (stage(front(.spine2, 3)), 14 * size), (stage(front(.spine, 2)), 12.5 * size), (stage(body.place(.hips)), 13 * size),
        ]
    }

    // MARK: One of them

    private func shown(_ picture: FighterPicture, _ rig: Rig, across: Float) -> SolidBodies.Shown {
        let isRight = picture.facing > 0, pose = isRight ? picture.pose : rig.mirrored(picture.pose), body = Body(rig, pose)
        var one = SolidBodies.Shown(pose: pose, place: picture.place + simd_float3(0, 0, picture.depth), turn: simd_quatf(angle: picture.facing * (.pi / 2 + picture.yaw), axis: .up))
        one.fists = isRight ? (picture.grips.left > 0.5, picture.grips.right > 0.5) : (picture.grips.right > 0.5, picture.grips.left > 0.5)
        if !picture.isDown { for side in Side.allCases { one.firm[2 + side.rawValue] = 1 - Ease.ramp(body.place(side.toe).y - rig.ballHeight(side), 1.5, 6) } }
        one.side = -across
        if picture.isLimp { one.ease = SIMD4(repeating: 2.5) }
        if let strike = picture.strike, strike.share > 0.001 || strike.isOut {
            /// The same limb on the body that is drawn.
            func seen(_ side: Side) -> Side { isRight ? side : side.other }
            func spot(_ bone: Bone, _ next: Bone, _ share: Float) -> (Bone, simd_float3) { (bone, rig.rest[bone.rawValue].act(rig.offsets[next.rawValue]) * share) }
            let (bone, spot): (Bone, simd_float3) = switch strike.limb {
            case .fist(let side): (seen(side).hand, rig.rest[seen(side).hand.rawValue].act(rig.fists[seen(side).rawValue].place))
            case .bothFists, .tool: (seen(.right).hand, rig.rest[seen(.right).hand.rawValue].act(rig.fists[seen(.right).rawValue].place))
            case .elbow(let side): spot(seen(side).arm, seen(side).foreArm, 1)
            case .foot(let side): spot(seen(side).foot, seen(side).toe, 0.5)
            case .shin(let side): spot(seen(side).leg, seen(side).foot, 0.72)
            case .knee(let side): spot(seen(side).upLeg, seen(side).leg, 1)
            }
            // Who hits is firm, and what gets in the way gives way.
            if let limb = SolidBodies.limb(of: bone.rawValue) { one.ease[limb] *= 1 - 0.8 * strike.share }
            one.strike = SolidBodies.Strike(bone: bone, spot: spot, way: simd_float3(0, 0, across * strike.share), isOut: strike.isOut, hold: strike.isOut ? 1 : strike.share)
        }
        return one
    }
}
