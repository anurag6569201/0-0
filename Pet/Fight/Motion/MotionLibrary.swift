import simd

/// A recorded movement made ready for a fight: the feet are on the floor, and it is known when.
nonisolated struct Recording: Sendable {
    let clip: MotionClip
    /// For every frame, whether the left and the right foot are down.
    private let contacts: [(left: Bool, right: Bool)]

    init(_ source: MotionClip, rig: Rig) {
        let bodies = source.frames.map { Body(rig, $0) }
        let soles = bodies.map { body in rig.soles.map { body.place($0) } }
        // The recordings were fitted to these legs, which leaves the floor a little too high or too low.
        let lowest = soles.map { $0.map(\.y).min() ?? 0 }, sorted = lowest.sorted(), usual = sorted[sorted.count / 4]
        var isDown: [[Bool]] = [], allPaces: [[Float]] = []
        for side in 0..<2 {
            let heights = soles.map { min($0[side * 2].y, $0[side * 2 + 1].y) }, ball = side * 2 + 1
            let paces = soles.indices.map { i in
                let other = min(max(i + 1, 1), soles.count - 1)
                return simd_length(soles[other][ball] - soles[other - 1][ball]) * MotionClip.rate
            }
            var down = soles.indices.map { heights[$0] < usual + 4.5 && paces[$0] < 95 }
            // On tiptoe the sole is a little higher, but then it does not move for a while.
            var first = 0
            while first < soles.count {
                var last = first
                while last < soles.count, heights[last] < usual + 11, paces[last] < 24 { last += 1 }
                if last - first >= 6 { for i in first..<last { down[i] = true } }
                first = max(last, first + 1)
            }
            isDown.append(down)
            allPaces.append(paces)
        }
        // A jump goes up and comes down again the way gravity wants it. Anything off the floor for longer than that stood on the ball of a foot,
        // which got lost when the recording was fitted to these legs. So the lower foot stands.
        var hovers = soles.map { _ in false }, start = 0
        while start < soles.count {
            var end = start
            while end < soles.count, !isDown[0][end], !isDown[1][end] { end += 1 }
            if end - start >= 5, start > 0, end < soles.count {
                let hips = source.frames[start..<end].map(\.hips.y), time = Float(end - start + 1) / MotionClip.rate
                let rise = hips[hips.count / 2] - (source.frames[start - 1].hips.y + source.frames[end].hips.y) / 2
                if 8 * rise / (time * time) < 981 * 0.45, hips.min()! > rig.hipHeight * 0.6 {
                    for i in start..<end {
                        hovers[i] = true
                        let side = min(soles[i][0].y, soles[i][1].y) <= min(soles[i][2].y, soles[i][3].y) ? 0 : 1
                        isDown[side][i] = allPaces[side][i] < 95
                    }
                }
            }
            start = max(end, start + 1)
        }
        let contacts = soles.indices.map { (left: isDown[0][$0], right: isDown[1][$0]) }
        self.contacts = contacts
        // Stands on whichever foot is down. In the air it keeps the height it was going for.
        var lift = lowest.indices.map { i in hovers[i] || contacts[i].left || contacts[i].right ? -lowest[i] : -min(usual, lowest[i]) }
        for _ in 0..<3 {
            let last = lift
            for i in lift.indices { lift[i] = (last[max(i - 1, 0)] + last[i] * 2 + last[min(i + 1, last.count - 1)]) / 4 }
        }
        clip = MotionClip(frames: source.frames.enumerated().map { i, frame in
            var frame = frame
            frame.hips.y += lift[i]
            return frame
        })
    }

    private func index(_ time: Float) -> Int { min(max(Int((time * MotionClip.rate).rounded()), 0), contacts.count - 1) }
    func contact(at time: Float) -> (left: Bool, right: Bool) { contacts[index(time)] }

    /// The same movement seen in a mirror.
    func mirrored(by rig: Rig) -> Recording { Recording(clip: clip.mirrored(by: rig), contacts: contacts.map { (left: $0.right, right: $0.left) }) }

    private init(clip: MotionClip, contacts: [(left: Bool, right: Bool)]) { (self.clip, self.contacts) = (clip, contacts) }

    /// The same for a body of another build that goes to the floor or comes up from it. Whoever did it for the recording had other
    /// legs and another back, so without this some would hang in the air and others sink in. Whatever rests on the floor here rests
    /// on it exactly, and in between, when nothing touches it, the height runs smoothly from one to the next.
    func grounded(for rig: Rig, hipShare: Float, chest: Float, belly: Float) -> Recording {
        let bodies = clip.frames.map { frame in
            var frame = frame
            frame.hips.y *= hipShare
            return Body(rig, frame)
        }
        let soles = bodies.map { body in Side.allCases.map { side in min(body.place(rig.soles[side.rawValue * 2]).y, body.place(rig.soles[side.rawValue * 2 + 1]).y) } }
        let lowest = bodies.map { Hull.lowest(of: $0, rig, chest: chest, belly: belly) }
        // It rests when its lowest part hardly goes up or down, and is not in the middle of a jump.
        let rests = lowest.indices.map { i in abs(lowest[min(i + 1, lowest.count - 1)] - lowest[max(i - 1, 0)]) * MotionClip.rate / 2 < 45 && lowest[i] < 26 }
        var lift = lowest.map { -$0 }, last: Int?
        for i in lift.indices where rests[i] {
            let from = last ?? i
            let between = (from..<i).map { k in lift[from] + (lift[i] - lift[from]) * Float(k - from) / Float(i - from) }
            // A real jump goes higher than this. Anything less is somebody rolling over, and that happens on the floor.
            if zip(from..<i, between).contains(where: { lowest[$0] + $1 > 12 }) { for (k, height) in zip(from..<i, between) { lift[k] = height } }
            if last == nil { for k in 0..<i { lift[k] = lift[i] } }
            last = i
        }
        guard let last else { return self }
        for k in last..<lift.count { lift[k] = lift[last] }
        for _ in 0..<3 {
            let now = lift
            for i in lift.indices { lift[i] = (now[max(i - 1, 0)] + now[i] * 2 + now[min(i + 1, now.count - 1)]) / 4 }
        }
        let contacts = bodies.indices.map { i in
            // A foot only carries somebody whose knee is off the floor.
            let down = Side.allCases.map { side in
                let ball = rig.soles[side.rawValue * 2 + 1], other = min(max(i + 1, 1), bodies.count - 1)
                return soles[i][side.rawValue] + lift[i] < 5 && bodies[i].place(side.leg).y + lift[i] > 17 && simd_length(bodies[other].place(ball) - bodies[other - 1].place(ball)) * MotionClip.rate < 95
            }
            return (left: down[0], right: down[1])
        }
        return Recording(clip: MotionClip(frames: clip.frames.enumerated().map { i, frame in
            var frame = frame
            frame.hips.y += lift[i] / hipShare
            return frame
        }), contacts: contacts)
    }
}

/// Every recorded movement a fight needs, read once.
nonisolated struct MotionLibrary: Sendable {
    enum Name: String, CaseIterable, Codable, Sendable {
        case pushKick = "dance/Capoeira Pack/bencao.dae"
        case snapKick = "dance/Capoeira Pack/pontera.dae"
        case sideKick = "dance/Capoeira Pack/chapa 2.dae"
        case highKick = "dance/Capoeira Pack/martelo 2.dae"
        case stepHighKick = "dance/Capoeira Pack/martelo 3.dae"
        case crescent = "dance/Capoeira Pack/meia lua de frente.dae"
        case spinningCrescent = "dance/Capoeira Pack/armada.dae"
        case sweep = "dance/Capoeira Pack/rasteira 1.dae"
        case longSweep = "dance/Capoeira Pack/rasteira 2.dae"
        case heelWheel = "dance/Capoeira Pack/meia lua de compasso.dae"
        case spinningBackKick = "dance/Capoeira Pack/chapa giratoria 2.dae"
        case roundhouse = "kick/roundhouse-kick.dae"
        case flyingKick = "kick/flying-kick.dae"
        case riseFromFront = "falling/after-falling-standing1.dae"
        case riseFromBack = "stable-states/standing-up-down.dae"
        case walk = "running/normal-walking.dae"
        case leap = "transition/jump-over.dae"
        case run = "running/slow-run.dae"
        // On guard.
        case gingaSway = "dance/Capoeira Pack/ginga variation 3.dae"
        case gingaAhead = "dance/Capoeira Pack/ginga forward.dae"
        case gingaBack = "dance/Capoeira Pack/ginga backward.dae"
        case dodgeUnder = "dance/Capoeira Pack/esquiva 3.dae"
        case duckUnder = "dance/Capoeira Pack/esquiva 5.dae"
        case flipAndUppercut = "dance/Free Test Pack/back flip to uppercut.dae"
        // After the fight.
        case cheer = "dance/Breakdance Pack/brooklyn uprock.dae"
        case celebrate = "dance/Free Test Pack/samba dancing.dae"
        case groove = "dance/Free Test Pack/gangnam style.dae"
        case stretch = "idle-state/neck-stretching.dae"

        // Made for the fight itself. Until one of these files is there, something else takes its place.
        // On guard.
        case guardIdle = "fight/guard-idle.dae"
        case boxerIdle = "fight/boxer-idle.dae"
        case mmaIdle = "fight/mma-idle.dae"
        case ninjaIdle = "fight/ninja-idle.dae"
        case zombieIdle = "fight/zombie-idle.dae"
        // Getting about.
        case longStepAhead = "fight/long-step-ahead.dae"
        case longStepBack = "fight/long-step-back.dae"
        case longStepLeft = "fight/long-step-left.dae"
        case longStepRight = "fight/long-step-right.dae"
        case fightRun = "fight/run.dae"
        case runStop = "fight/run-stop.dae"
        case strafeLeft = "dance/Free Test Pack/left strafe walking.dae"
        case strafeRight = "dance/Free Test Pack/right strafe walking.dae"
        case jumpUp = "fight/jump.dae"
        case jumpHeavy = "fight/jump-heavy.dae"
        case jumpAhead = "fight/jump-ahead.dae"
        case jumpBack = "fight/jump-back.dae"
        case slipAhead = "fight/slip-ahead.dae"
        case slipBack = "fight/slip-back.dae"
        // With the hands.
        case jab = "fight/jab.dae"
        case cross = "fight/cross.dae"
        case crossPunch = "fight/cross-punch.dae"
        case hook = "fight/hook.dae"
        case rearHook = "fight/rear-hook.dae"
        case elbow = "fight/elbow.dae"
        case zombieSwipe = "fight/zombie-swipe.dae"
        case zombieSlam = "fight/zombie-slam.dae"
        // With the legs.
        case lowKick = "fight/low-kick.dae"
        case midKick = "fight/mid-kick.dae"
        case mmaHighKick = "fight/high-kick.dae"
        case mmaSideKick = "fight/side-kick.dae"
        case mmaSpinningBackKick = "fight/spinning-back-kick.dae"
        case mmaRoundhouse = "fight/roundhouse.dae"
        case knee = "fight/knee.dae"
        case thrustKick = "fight/thrust-kick.dae"
        case zombieKick = "fight/zombie-kick.dae"
        case stomp = "fight/stomp.dae"
        // Behind the arms.
        case blockHigh = "fight/block-high.dae"
        case blockLow = "fight/block-low.dae"
        // Taking it.
        case hitHeadLight = "fight/hit-head-light.dae"
        case hitHeadLightLeft = "fight/hit-head-light-left.dae"
        case hitHeadLightRight = "fight/hit-head-light-right.dae"
        case hitHeadMedium = "fight/hit-head-medium.dae"
        case hitHeadMediumLeft = "fight/hit-head-medium-left.dae"
        case hitHeadMediumRight = "fight/hit-head-medium-right.dae"
        case hitHeadHeavy = "fight/hit-head-heavy.dae"
        case hitHeadHeavyLeft = "fight/hit-head-heavy-left.dae"
        case hitHeadHeavyRight = "fight/hit-head-heavy-right.dae"
        case hitBelly = "fight/hit-belly.dae"
        case hitBellyHeavy = "fight/hit-belly-heavy.dae"
        case hitRibs = "fight/hit-ribs.dae"
        case hitRibsHeavy = "fight/hit-ribs-heavy.dae"
        case zombieFlinch = "fight/zombie-flinch.dae"
        case zombieStumble = "fight/zombie-stumble.dae"
        // Going down.
        case knockoutBack = "fight/knockout-back.dae"
        case knockoutFront = "fight/knockout-front.dae"
        case flyBack = "fight/fly-back.dae"
        case sweepFall = "fight/sweep-fall.dae"
        case punchDown = "fight/punch-down.dae"
        case zombieFallBack = "fight/zombie-fall-back.dae"
        case zombieFallFront = "fight/zombie-fall-front.dae"
        // Up again.
        case getUpFromBack = "fight/get-up-from-back.dae"
        case getUpFromFront = "fight/get-up-from-front.dae"
        case kipUp = "fight/kip-up.dae"
        case zombieGetUp = "fight/zombie-get-up.dae"
        // With things.
        case swingDown = "fight/swing-down.dae"
        case swingAcross = "fight/swing-across.dae#mirrored"
        case spinAcross = "fight/spin-across.dae"
        case throwObject = "fight/throw-object.dae"
        case pickUp = "fight/pick-up.dae"
        // Before and after.
        case victory = "fight/victory.dae"
        case defeat = "fight/defeat.dae"
        case taunt = "fight/taunt.dae"
        case bow = "fight/bow.dae"
        case scream = "fight/scream.dae"

        /// Made for the fight itself, and not there until somebody has put it there.
        var isExtra: Bool { rawValue.hasPrefix("fight/") }
        /// The file, and whether it is wanted with left and right swapped.
        var file: (path: String, isMirrored: Bool) { rawValue.hasSuffix("#mirrored") ? (String(rawValue.dropLast(9)), true) : (rawValue, false) }
    }

    private let recordings: [Name: Recording]
    subscript(name: Name) -> Recording? { recordings[name] }
    /// The recording a passage is from, the way round it is wanted.
    func recording(for passage: Passage) -> Recording? { passage.isMirrored ? recordings[passage.name]?.mirrored(by: rig) : recordings[passage.name] }
    /// The body the recordings are made for.
    let rig: Rig

    /// What joints can do. It is the same for everybody.
    let anatomy: Anatomy

    private init(_ recordings: [Name: Recording], rig: Rig, anatomy: Anatomy) { (self.recordings, self.rig, self.anatomy) = (recordings, rig, anatomy) }

    /// Reads all the files side by side. Takes a moment, so never call it on the main thread.
    static func load() async -> MotionLibrary? {
        guard let rig = MotionLoader.rig(for: .jackie) else { return nil }
        let anatomy = Anatomy(rig)
        let found = await withTaskGroup(of: (Name, Recording?).self) { group in
            for name in Name.allCases {
                group.addTask {
                    let file = name.file, recording = MotionLoader.clip(file.path).map { Recording(anatomy.settled($0), rig: rig) }
                    return (name, file.isMirrored ? recording?.mirrored(by: rig) : recording)
                }
            }
            var all: [Name: Recording] = [:]
            for await (name, recording) in group { all[name] = recording }
            return all
        }
        // Without the files there is no fight. The ones made for it can be missing: something made up stands in for them.
        return Name.allCases.allSatisfy { found[$0] != nil || $0.isExtra } ? MotionLibrary(found, rig: rig, anatomy: anatomy) : nil
    }
}
