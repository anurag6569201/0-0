import simd

/// Everything about a character that stays the same during a fight, worked out once.
nonisolated final class FighterKit: Sendable {
    /// Where a blow ends up when nothing is in its way.
    struct Reach: Sendable {
        /// What hits, measured from the point under the hips at that moment.
        let spot: simd_float3
        /// How far the movement itself carries the body until then.
        let travel: Float
        /// A turn that brings it in line with the opponent.
        let turn: Float
        /// Which way it is going when it lands.
        let way: simd_float3
    }

    let figure: Figure
    let rig: Rig
    let stance: Stance
    let style: Style
    let library: MotionLibrary
    /// Hips in recordings are at the height of the first character's.
    let hipShare: Float
    /// How far the chest and the belly stick out in front of the spine.
    let chestDepth: Float
    let bellyDepth: Float
    nonisolated(unsafe) private(set) var reaches: [Blow.ID: Reach] = [:]

    /// Something recorded that is done once.
    struct Part: Sendable {
        let recording: Recording
        let from: Float
        let to: Float
        /// When whatever it is for happens, as a share of the whole.
        var moment: Float = 0.5
        /// How much of the way over the floor is kept, sideways and ahead.
        var spread = simd_float2(1, 1)
        /// The same with left and right swapped, where that is needed.
        var mirrored: Recording?
        /// For a way of going down.
        var fall: Fall?
        /// For a jump: when the feet leave the floor, and when they are back.
        var flight: (leaves: Float, lands: Float)?
    }
    /// Every blow, the way this fighter does it.
    let blows: [Blow.ID: Blow]
    let loops: [MotionSet.Gait: Loop]
    let hasOwnSteps: Bool
    let parts: [MotionSet.Action: Part]
    /// Ducked as low as it goes.
    let duck: BodyPlan?
    /// With the arms up.
    let cover: BodyPlan?

    init?(_ figure: Figure, library: MotionLibrary) {
        guard let rig = MotionLoader.rig(for: figure) else { return nil }
        self.figure = figure
        self.rig = rig
        self.library = library
        stance = Stance.of(figure)
        style = Style.of(figure.id)
        hipShare = rig.hipHeight / 95.9
        let set = MotionSet.of(figure)
        hasOwnSteps = set.hasOwnSteps
        loops = set.gaits.compactMapValues { Loop($0, in: library) }
        func plan(_ still: MotionSet.Still?) -> BodyPlan? { still.flatMap { still in library[still.name].map { BodyPlan($0.clip.pose(at: still.time), rig: library.rig) } } }
        duck = plan(set.duck)
        cover = plan(set.cover)
        // A recording takes the place of something made up as soon as its file is there.
        blows = Blow.all.mapValues { blow in
            guard let way = set.blows[blow.id], case .recorded(let name, _, _, _) = way.motion, library[name] != nil else { return blow }
            var own = blow
            own.motion = way.motion
            own.limb = way.limb ?? blow.limb
            own.startup = way.startup ?? blow.startup
            own.recovery = way.recovery ?? blow.recovery
            own.grip = way.grip ?? blow.grip
            return own
        }
        func front(at bone: Bone) -> Float {
            let place = rig.places[bone.rawValue], probe = simd_float3(0, place.y, 60)
            return rig.shape.shape.distance(probe).map { min(max(60 - $0.away - place.z, 8), 20) } ?? 12
        }
        chestDepth = front(at: .spine2)
        bellyDepth = front(at: .spine1)
        let (share, chest, belly) = (hipShare, chestDepth, bellyDepth)
        parts = Dictionary(uniqueKeysWithValues: set.actions.compactMap { action, passage in
            library.recording(for: passage).flatMap { recording -> (MotionSet.Action, Part)? in
                let to = min(passage.to ?? recording.clip.duration, recording.clip.duration)
                // On the way down and up again more than the feet touch the floor.
                let isLow: Bool = switch action { case .drop, .rise: true; default: false }
                let own = isLow ? recording.grounded(for: rig, hipShare: share, chest: chest, belly: belly) : recording
                var part = Part(recording: own, from: passage.from, to: to, moment: passage.moment.map { ($0 - passage.from) / (to - passage.from) } ?? 0.5, spread: passage.spread)
                if case .drop = action {
                    part.mirrored = own.mirrored(by: library.rig)
                    part.fall = Fall(own.clip, from: passage.from, lands: passage.from + (to - passage.from) * part.moment, to: to) { pose in
                        var pose = pose
                        pose.hips.y *= share
                        return (pose.hips.y, Hull.lowest(of: Body(rig, pose), rig, chest: chest, belly: belly))
                    }
                }
                if case .jump = action {
                    let rate = MotionClip.rate, frames = Int(passage.from * rate)...Int(to * rate)
                    let isUp = frames.filter { i in
                        let body = Body(library.rig, recording.clip.pose(at: Float(i) / rate))
                        return library.rig.soles.allSatisfy { body.place($0).y > 2.5 }
                    }
                    guard let first = isUp.first, let last = isUp.last else { return nil }
                    part.flight = ((Float(first) - 0.5) / rate, (Float(last) + 0.5) / rate)
                }
                if action == .stop { part.mirrored = own.mirrored(by: library.rig) }
                return (action, part)
            }
        })
        var reaches: [Blow.ID: Reach] = [:]
        for (id, blow) in blows { reaches[id] = measure(blow, with: nil) }
        self.reaches = reaches
    }

    /// Some would rather stand there and groan.
    var mindsLosing: Bool { figure.id != "copzombie" && library[.defeat] != nil }

    /// What they do when they have won a round, or the whole fight.
    func cheer(_ isLast: Bool) -> (name: MotionLibrary.Name, from: Float, to: Float, rate: Float)? {
        let cheer: (MotionLibrary.Name, Float, Float, Float) = switch figure.id {
        case "jackie": isLast ? (.celebrate, 0.4, 4.4, 1) : (.taunt, 0, 1.6, 1)
        case "michelle": isLast ? (.groove, 0.5, 4.5, 1) : (.taunt, 0, 1.6, 1)
        case "aj": isLast ? (.victory, 0.15, 3.9, 1) : (.taunt, 0, 1.6, 1)
        case "copzombie": (.scream, 0, 2.8, 1)
        default: isLast ? (.bow, 0, 2.7, 0.95) : (.taunt, 0, 1.6, 1)
        }
        return library[cheer.0] == nil ? nil : cheer
    }

    /// A blow with whatever is in the hand.
    func smash(with shape: Thing.Shape) -> Blow {
        var blow = Blow.smash(with: shape)
        if case .recorded(let name, _, _, _) = blow.motion, library[name] == nil { blow.motion = .gesture(shape.reach > 62 ? .wide : .chop) }
        return blow
    }

    /// The recording that fits what has happened best.
    func part(for hurt: Fighter.Hurt) -> Part? {
        let weight: MotionSet.Weight = hurt.force > 1.15 ? .heavy : hurt.force > 0.75 ? .medium : .light, from: MotionSet.From = hurt.aside > 0.3 ? .right : hurt.aside < -0.3 ? .left : .ahead
        let spots: [MotionSet.Spot] = switch hurt.zone {
        case .head: [.head]
        case .belly: [.belly, .ribs]
        case .legs: [.legs]
        default: from == .ahead ? [.belly, .ribs] : [.ribs, .belly]
        }
        for spot in spots {
            for weight in [weight, .medium, .heavy, .light] { for from in [from, .ahead, .left, .right] { if let part = parts[.hurt(spot, weight, from)] { return part } } }
        }
        return nil
    }

    /// Where a blow lands, also with something in the hand.
    func reach(of blow: Blow, with shape: Thing.Shape?) -> Reach? { shape != nil && blow.id == .smash ? measure(blow, with: shape) : reaches[blow.id] }

    private func measure(_ blow: Blow, with shape: Thing.Shape?) -> Reach {
        switch blow.motion {
        case .gesture(let gesture):
            func spot(_ time: Float) -> simd_float3 {
                var pose = gesture.applied(to: stance.plan(at: 0), at: time).pose(rig)
                library.anatomy.settle(&pose)
                return Self.point(of: blow.limb, Body(rig, pose), rig, tool: shape.map { ($0, gesture.tilt.number(time)) })
            }
            return Reach(spot: spot(gesture.moment) * rig.size, travel: 0, turn: 0, way: blow.isRound ? (spot(gesture.moment) - spot(gesture.moment - 0.045)).unit(or: .ahead) : .ahead)
        case .recorded(let name, let from, let lands, _):
            guard let clip = library[name]?.clip else { return Reach(spot: .ahead * 80, travel: 0, turn: 0, way: .ahead) }
            func spot(_ time: Float) -> simd_float3 {
                var pose = clip.pose(at: time)
                pose.hips = simd_float3(0, pose.hips.y * hipShare, 0)
                return Self.point(of: blow.limb, Body(rig, pose), rig, tool: shape.map { ($0, Blow.tilt(at: 0)) })
            }
            let end = spot(lands), turn = -atan2(end.x, end.z) * 0.85, facing = simd_quatf(angle: turn, axis: .up)
            return Reach(
                spot: facing.act(end) * rig.size, travel: (clip.pose(at: lands).hips.z - clip.pose(at: from).hips.z) * hipShare * rig.size, turn: turn,
                way: blow.isRound ? facing.act(end - spot(lands - 0.05)).unit(or: .ahead) : .ahead
            )
        }
    }

    /// The point of the body that does the hitting.
    static func point(of limb: Blow.Limb, _ body: Body, _ rig: Rig, tool: (shape: Thing.Shape, tilt: Float)? = nil) -> simd_float3 {
        switch limb {
        case .tool:
            guard let tool else { return body.place(rig.fists[1]) }
            return body.place(rig.fists[1]) + held(body, rig, tilt: tool.tilt).along * (tool.shape.reach * 0.78 / rig.size)
        case .fist(let side): return body.place(rig.fists[side.rawValue])
        case .bothFists: return (body.place(rig.fists[0]) + body.place(rig.fists[1])) / 2
        case .elbow(let side): return body.place(side.foreArm)
        case .foot(let side): return (body.place(side.foot) + body.place(side.toe)) / 2
        case .shin(let side): return simd_mix(body.place(side.leg), body.place(side.foot), simd_float3(repeating: 0.72))
        case .knee(let side): return body.place(side.leg)
        }
    }

    /// Which way something in the right hand points, and which way its flat side looks.
    static func held(_ body: Body, _ rig: Rig, tilt: Float) -> (along: simd_float3, face: simd_float3) {
        let hand = body.turn(.rightHand) * rig.rest[Bone.rightHand.rawValue].inverse
        // At rest the right arm points to the right and the thumb forward.
        let arm = hand.act(simd_float3(-1, 0, 0)), thumb = hand.act(.ahead)
        return (arm * cos(tilt) + thumb * sin(tilt), arm * sin(tilt) - thumb * cos(tilt))
    }

    static func thickness(of limb: Blow.Limb) -> Float {
        switch limb {
        case .fist, .bothFists: 4.5
        case .elbow: 4.5
        case .foot: 5.5
        case .shin: 5
        case .knee: 6.5
        case .tool: 4
        }
    }
}
