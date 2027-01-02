import simd

/// One side of a fight: a body, what it is doing, and how it is holding up.
///
/// Places are in centimetres on the floor of the arena, as this fighter sees it: z is towards the opponent and x to the left.
/// The other one sees the same arena with z the other way round, so neither side has an advantage.
nonisolated struct Fighter: Sendable {
    // MARK: State

    struct Attack: Sendable {
        let blow: Blow
        /// Extra ground to cover before it lands, and how much of it has been covered.
        var gap: Float = 0
        var covered: Float = 0
        /// The correction that brings it on to its mark, and how quickly that changes.
        var aim = simd_float3.zero
        var aimSpeed = simd_float3.zero
        var hasTouched = false
        /// Where it touched, as seen from the joint of the other body that was hit.
        var touch: (bone: Bone, place: simd_float3)?
        var next: Blow.ID?
        var hasWhooshed = false
    }

    enum State: Sendable {
        case ready
        case attacking(Attack)
        /// Arms up, taking a blow on them.
        case guarding(until: Float, force: Float)
        case reeling(until: Float, Hurt)
        /// A quick hop forwards (1) or back (-1).
        case dashing(Float)
        /// To one side: 1 is away from the viewer.
        case stepping(Float)
        /// Goes on round the other one for as long as the key is held.
        case circling(Float)
        case running
        /// Out of a run, with the one foot in front or the other.
        case stopping(isMirrored: Bool)
        /// Forwards (1), back (-1) or straight up. `far` is how much of the way in the recording that takes it.
        case jumping(Float, far: Float)
        /// Dips under a blow, going in (1) or back (-1).
        case slipping(Float)
        case falling
        /// Goes down the way somebody really did. `far` is how much of the way in the recording that takes it.
        case dropping(MotionSet.Drop, far: Float, isMirrored: Bool)
        case lying
        case rising(isOnBack: Bool, heading: Float)
        /// Busy with a thing or a power.
        case handling(Deed, Gesture, hasDone: Bool)
        /// Cannot see. Arms over the eyes.
        case dazzled(until: Float)
        /// Runs backwards through what just happened.
        case undoing(from: Int)
        /// Plays something through, such as a greeting or a cheer.
        case performing(MotionLibrary.Name, from: Float, to: Float, rate: Float)
        case beaten
    }

    /// Something done by hand. The match sees to what it leads to.
    enum Deed: Equatable, Sendable {
        /// Slams a heel into the floor, so that the apps jump out of the Dock.
        case stomp
        /// Catches the tile of this slot out of the air.
        case take(slot: Int)
        /// Picks something up from the floor.
        case pick(thing: Int)
        case toss
        case cast(AppPower)
        case invoke(MacPower)
        case forceQuit
    }

    /// What someone brings to the fight.
    struct Loadout: Codable, Hashable, Sendable {
        var slots: [AppSlot] = []
        var power = MacPower.undo
    }

    /// Whatever is the matter with them, as the seconds that are left of it.
    struct Status: Equatable, Sendable {
        var trapped: Float = 0
        var frozen: Float = 0
        var loaded: Float = 0
        var muted: Float = 0
        /// Counts down to the moment the building is done.
        var building: Float = 0
        var built: Float = 0
        var sudo: Float = 0
        var vault: Float = 0
        var healing: Float = 0
        var night: Float = 0
        /// Set by the match for one step: notes or mail around the feet, and which way the trash pulls.
        var isStuck = false
        var isWading = false
        var pull: Float = 0

        mutating func pass(_ dt: Float) {
            for path in [\Status.trapped, \.frozen, \.loaded, \.muted, \.built, \.sudo, \.vault, \.healing, \.night] { self[keyPath: path] = max(self[keyPath: path] - dt, 0) }
            if building > 0 {
                building -= dt
                if building <= 0 { building = 0; built = 6 }
            }
        }
    }

    /// What a blow does to someone who stays on their feet.
    struct Hurt: Sendable {
        enum Kind: Int, Sendable { case flinch, rocked, folded, buckled }
        let kind: Kind
        var zone = Recoil.Zone.chest
        /// About 1 for a hard punch.
        var force: Float = 1
        /// Which way it pushes, as seen from whoever is hit: above zero is to their left.
        var aside: Float = 0

        static let flinch = Hurt(kind: .flinch, force: 0.5), rocked = Hurt(kind: .rocked, force: 1.3)
    }

    let kit: FighterKit
    /// 1 on the left side of the screen, looking right.
    let facing: Float
    private(set) var state: State = .ready
    /// Seconds in this state, and since the fight began.
    var time: Float = 0
    var age: Float = 0

    var health: Float = 100
    var energy: Float = 0
    var loadout: Loadout
    /// Seconds until the app in each slot can be taken out again.
    var waits: [Float]
    var status = Status()
    /// What is in the right hand.
    private(set) var tool: (id: Int, shape: Thing.Shape)?
    private(set) var tilt: Float = 1.5
    /// Above 1 for a boss that gets faster and faster.
    var hurry: Float = 1
    /// Something on the floor that is near enough to pick up. The match keeps an eye on that.
    var nearby: Int?
    /// The opponent is as good as done for.
    var canForceQuit = false
    /// What has just been done by hand, for the match to deal with.
    private(set) var deeds: [Deed] = []
    private var appHeld: Float?
    /// The last three seconds, newest last.
    private(set) var history: [(root: simd_float3, yaw: Float, pose: Pose, health: Float)] = []
    private static let remembers = 90
    private var ticksSinceNote = 0

    // Where it is
    var root: simd_float3
    private(set) var rootBefore: simd_float3
    /// Both stand in the same line, so that neither side has an advantage. Only to the eye each one is a little to one side of it, so
    /// that their legs do not go through each other. The viewer looks along this way and cannot see it.
    private var aside: Float = leastAside
    static let leastAside: Float = 12
    /// How much nearer to the viewer it is drawn.
    var depth: Float { facing * aside }
    mutating func makeRoom(_ way: Float) { aside = min(aside + way, 34) }
    /// Turned away from straight ahead, to keep looking at the opponent.
    var yaw: Float = 0
    private(set) var velocity = simd_float3.zero
    /// What is left of being pushed.
    var shove = simd_float3.zero
    /// How long it takes until that has mostly worn off. Somebody who has lost their balance goes on for longer.
    private var shoveFade = Fighter.shortShove
    static let shortShove: Float = 0.14
    private static let longShove: Float = 0.3
    private(set) var crouch: Float = 0
    private var crouchSpeed: Float = 0
    /// Will not get up again from where it is going down.
    private var isLost = false
    /// Set for the one step in which the body hits the floor, without the help of physics.
    private(set) var thud: simd_float3?
    /// How far the body is moved up or down, so that it lies on the floor.
    private var floorLift: Float = 0
    /// How much either leg goes by where its foot stands: 1 is completely, and 0 is only by the recording.
    private var standing = simd_float2(1, 1)
    /// Whether the body is going along with a recording.
    private var wasRecorded = false
    private(set) var cover: Float = 0
    /// How far the arms have really come up. A guard counts at once, but an arm takes a tenth of a second.
    private var raised: (now: Float, speed: Float) = (0, 0)
    private var stanceTime: Float
    /// The recorded way of standing or walking it is in, and where it is in that.
    private var gait = (kind: MotionSet.Gait.idle, time: Float(0))
    private var tired: Float = 0
    private var sag: Float = 0
    private var lastStep: Float = 1.0 / 60
    /// Lost the round, and is in no hurry to get up.
    private var isSpent = false

    // What it looks like
    private(set) var pose: Pose
    private(set) var body: Body
    private(set) var bodyBefore: Body
    private var poseBefore: Pose
    private var drawn: Pose
    private var drawnBefore: Pose
    private var blend: Blend
    /// Was hit with nothing under the feet, and where that joins the recorded fall if it was in the middle of a jump.
    private var isFalling = false
    private var flight: Fall.Flight?
    private var arms = (left: Calm<Anatomy.Arm>(), right: Calm<Anatomy.Arm>())
    var recoil = Recoil()
    private(set) var footing: Footing
    private(set) var ragdoll: Ragdoll?
    private var blendTime: Float?
    private(set) var grips: (left: Float, right: Float) = (1, 1)

    // What the player wants
    private(set) var held: Buttons = []
    private var pending: (command: Command, age: Float)?
    private var sinceForward: Float = 1
    private var sinceBack: Float = 1
    /// How long up or down has been held, as long as it can still become a tap.
    private var upHeld: Float?
    private var downHeld: (time: Float, way: Float)?
    /// Set when a dash or a sidestep has just ended, because other moves come out of those.
    private var fresh: (heading: Command.Heading, left: Float)?

    var style: Style { kit.style }
    private var rig: Rig { kit.rig }

    /// `sway` is where in the stance it begins, so that two of them do not move in step.
    init(_ kit: FighterKit, facing: Float, at distance: Float, loadout: Loadout = Loadout(), sway: Float = 0) {
        self.kit = kit
        self.loadout = loadout
        blend = Blend(kit.library.anatomy)
        waits = loadout.slots.map { _ in 0 }
        self.facing = facing
        root = simd_float3(0, 0, -distance)
        rootBefore = root
        stanceTime = sway
        gait.time = stanceTime
        let plan = kit.loops[.idle]?.plan(at: gait.time) ?? kit.stance.plan(at: stanceTime), pose = plan.pose(kit.rig)
        (self.pose, poseBefore, drawn, drawnBefore) = (pose, pose, pose, pose)
        body = Body(kit.rig, pose)
        bodyBefore = body
        footing = Footing(left: Footing.Goal(ball: .zero, yaw: 0, heel: 0), right: Footing.Goal(ball: .zero, yaw: 0, heel: 0))
        footing.reset(goals(of: plan))
        grips = (plan.left.grip, plan.right.grip)
    }

    // MARK: Questions

    var isReady: Bool { if case .ready = state { true } else { false } }
    var attack: Attack? { if case .attacking(let attack) = state { attack } else { nil } }
    var isDown: Bool { switch state { case .falling, .dropping, .lying, .rising, .beaten: true; default: false } }
    var isRising: Bool { if case .rising = state { true } else { false } }
    var isReeling: Bool { if case .reeling = state { true } else { false } }
    var isBeaten: Bool { switch state { case .beaten: true; case .dropping: isLost; default: false } }
    var isDropping: Bool { if case .dropping = state { true } else { false } }
    /// Ducked low enough for a high blow to pass over.
    var isDucked: Bool {
        if case .slipping = state { let share = time / Self.slipLength; return share > 0.18 && share < 0.82 }
        return crouch > 0.6
    }
    var isRunning: Bool { if case .running = state { true } else { false } }
    private var isSlipping: Bool { if case .slipping = state { true } else { false } }
    /// Down in the knees for a jump, with both feet where they were.
    private var isPushingOff: Bool {
        guard case .jumping(let way, _) = state, let part = jump(way), let flight = part.flight else { return false }
        return moment(ofJump: part, at: time) < flight.leaves
    }
    /// Off the floor by its own will. What sweeps along the floor passes underneath.
    var isJumping: Bool {
        guard case .jumping(let way, _) = state, let part = jump(way), let flight = part.flight else { return false }
        let now = moment(ofJump: part, at: time)
        return now > flight.leaves && now < flight.lands
    }
    /// Out of the way of what comes straight or along the floor.
    var isOutOfLine: Bool { switch state { case .stepping, .circling: true; default: isJumping } }
    /// Both feet well above the floor, as in the middle of a jump.
    var isInAir: Bool { !isDown && rig.soles.allSatisfy { body.place($0).y * rig.size > 11 } }
    /// Nobody hits someone who is on the floor or only just back up.
    var canBeHit: Bool {
        switch state {
        case .falling: ragdoll.map { $0.time < 0.3 && $0.hips.y > 46 } ?? false
        case .dropping: time < 0.24 && !isLost
        case .lying, .beaten, .performing, .rising, .undoing: false
        default: true
        }
    }

    private func isHeld(_ way: Float) -> Bool { held.contains(facing * way > 0 ? .right : .left) }
    var wantsForward: Bool { isHeld(1) && !isHeld(-1) }
    var wantsBack: Bool { isHeld(-1) && !isHeld(1) }
    var wantsDown: Bool { held.contains(.down) }

    /// Whether a blow at this height is stopped by the arms right now.
    func blocks(_ level: Level) -> Bool {
        if status.trapped > 0 || status.frozen > 0 { return false }
        switch state {
        case .ready, .guarding: break
        default: return false
        }
        guard cover > 0.35 else { return false }
        // Something broad in front of the body covers the legs as well.
        if let tool, tool.shape.cover > 900, level == .low { return true }
        return level == .low ? crouch > 0.35 : crouch <= 0.65
    }

    /// Seconds until the blow lands, for this fighter.
    func startup(_ blow: Blow) -> Float { blow.startup / 60 / (style.quickness * hurry) }
    func total(_ blow: Blow) -> Float { blow.total / 60 / (style.quickness * hurry) }


    /// How far the body stretches towards the opponent from its root, when it is on the floor.
    var stretch: Float {
        var most: Float = 0
        for bone in [Bone.head, .leftFoot, .rightFoot, .leftLeg, .rightLeg, .leftHand, .rightHand] { most = max(most, outside(body.place(bone)).z - root.z) }
        return most
    }

    // MARK: Places

    private var turn: simd_quatf { simd_quatf(angle: yaw, axis: .up) }
    /// From the body to the arena, as this fighter sees it.
    func outside(_ place: simd_float3) -> simd_float3 { root + turn.act(place) * rig.size }
    func inside(_ place: simd_float3) -> simd_float3 { turn.inverse.act(place - root) / rig.size }
    /// From the arena as this fighter sees it to the screen: x to the right, z towards the viewer.
    func onScreen(_ place: simd_float3) -> simd_float3 { simd_float3(facing * place.z, place.y, -place.x) }

    /// The same place as the other fighter sees it.
    static func across(_ place: simd_float3) -> simd_float3 { simd_float3(place.x, place.y, -place.z) }

    private func goals(of plan: BodyPlan) -> (left: Footing.Goal, right: Footing.Goal) {
        func goal(_ foot: BodyPlan.Foot) -> Footing.Goal {
            let place = simd_float3(foot.place.x * rig.legShare, foot.place.y, foot.place.z * rig.legShare)
            return Footing.Goal(ball: outside(place), yaw: foot.yaw + yaw, heel: foot.heel)
        }
        return (goal(plan.leftFoot), goal(plan.rightFoot))
    }

    private func goals(of body: Body) -> (left: Footing.Goal, right: Footing.Goal) {
        func goal(_ side: Side) -> Footing.Goal {
            let front = (body.turn(side.foot) * rig.rest[side.foot.rawValue].inverse).act(.ahead), ball = body.place(side.toe) - simd_float3(0, rig.ballHeight(side), 0)
            return Footing.Goal(ball: outside(ball), yaw: atan2(front.x, front.z) + yaw, heel: asin(min(max(-front.y, -1), 1)))
        }
        return (goal(.left), goal(.right))
    }

    // MARK: Wishes

    /// Takes in the buttons. Runs at full speed, also while the fight is slowed down.
    mutating func listen(_ buttons: Buttons, deltaTime: Float) {
        let pressed = buttons.subtracting(held)
        held = buttons
        sinceForward += deltaTime
        sinceBack += deltaTime
        if let age = pending?.age { pending = age > 0.17 ? nil : (pending!.command, age + deltaTime) }
        let ahead: Buttons = facing > 0 ? .right : .left, behind: Buttons = facing > 0 ? .left : .right
        if pressed.contains(ahead) {
            if sinceForward < 0.24, isReady, !wantsDown { enter(.dashing(1), takes: 0.07) }
            sinceForward = 0
        }
        if pressed.contains(behind) {
            if sinceBack < 0.24, isReady, !wantsDown { enter(.dashing(-1), takes: 0.07) }
            sinceBack = 0
        }
        if pressed.contains(.up), isReady {
            // With a direction there is nothing to wait for.
            if wantsForward || wantsBack { leap(wantsForward ? 1 : -1) } else { upHeld = 0 }
        } else if pressed.contains(.up), isRunning { leap(1) }
        if pressed.contains(.down), isReady, tool == nil || !wantsBack { downHeld = (0, wantsForward ? 1 : wantsBack ? -1 : 0) }
        for (key, side) in [(Buttons.up, Float(1)), (.down, -1)] where pressed.contains(key) {
            // Once more, and held, goes on the same way.
            if case .stepping(side) = state { isCircling = true } else if isReady, fresh?.heading == .aside, lastAside == side { (upHeld, downHeld) = (nil, nil); circle(side) }
        }
        decideTaps(deltaTime: deltaTime)
        for (button, kind) in [(Buttons.punch, Command.Button.punch), (.kick, .kick)] where pressed.contains(button) {
            pending = (Command(heading: heading, button: kind), 0)
        }
        if status.trapped > 0, !pressed.isEmpty { status.trapped = max(status.trapped - 0.11, 0) }
        handle(pressed, deltaTime: deltaTime)
    }

    /// A short press is a step to that side, and a longer one is a jump or stays down.
    private mutating func decideTaps(deltaTime: Float) {
        let isBusy = !held.isDisjoint(with: [.punch, .kick, .app, .power]) || !isReady || status.trapped > 0
        if let time = upHeld {
            if isBusy { upHeld = nil } else if !held.contains(.up) { upHeld = nil; step(1) } else if time + deltaTime > Self.tap { leap(wantsForward ? 1 : wantsBack ? -1 : 0) } else { upHeld = time + deltaTime }
        }
        if let (time, way) = downHeld {
            if isBusy || time > Self.tap { downHeld = nil } else if !held.contains(.down) {
                downHeld = nil
                if way != 0, kit.parts[.slip(isAhead: way > 0)] != nil { enter(.slipping(way), takes: 0.1) } else { step(-1) }
            } else { downHeld = (time + deltaTime, wantsForward ? 1 : wantsBack ? -1 : way) }
        }
    }
    private static let tap: Float = 0.118
    private var lastAside: Float = 0
    private var isCircling = false
    /// Nothing that was pressed before counts any more.
    mutating func forgetTaps() { (upHeld, downHeld, isCircling) = (nil, nil, false) }

    private mutating func step(_ side: Float) {
        lastAside = side
        isCircling = false
        enter(.stepping(side), takes: 0.08)
    }

    private mutating func circle(_ side: Float) {
        guard kit.loops[side > 0 ? .left : .right] != nil else { return }
        enter(.circling(side), takes: 0.14)
    }

    private func jump(_ way: Float) -> FighterKit.Part? { kit.parts[.jump(way > 0 ? .ahead : way < 0 ? .back : .up)] }

    private mutating func leap(_ way: Float) {
        upHeld = nil
        // Nobody jumps with something heavy in the hand, or out of what holds the feet.
        guard let part = jump(way), part.flight != nil, !status.isStuck, (tool?.shape.mass ?? 0) < 6 else { return }
        let isFast = isRunning
        enter(.jumping(way, far: isFast ? 1.45 : 1), takes: 0.12)
        if isFast { velocity *= 0.35 }
    }

    /// Where a jump is in its recording. Off the floor it takes as long as it takes.
    private func moment(ofJump part: FighterKit.Part, at time: Float) -> Float {
        guard let flight = part.flight else { return part.from }
        let before = (flight.leaves - part.from) / Self.crouchRush, air = (flight.lands - flight.leaves) * airTime, time = max(time, 0)
        if time < before { return part.from + time * Self.crouchRush }
        if time < before + air { return flight.leaves + (time - before) / airTime }
        return min(flight.lands + (time - before - air) * Self.landRush, part.to)
    }
    private static let crouchRush: Float = 1.7, landRush: Float = 1.5
    /// Whoever is smaller jumps less high and is down again sooner.
    private var airTime: Float { (kit.hipShare * rig.size).squareRoot() }

    /// A kick in the middle of a jump: goes on in the flying kick from where that is as high and as quick.
    private mutating func kickInAir() -> Bool {
        guard var blow = kit.blows[.flyingKick], style.moves[Command(heading: .dash, button: .kick)] == .flyingKick,
              case .recorded(let name, _, let lands, let to) = blow.motion, let clip = kit.library[name]?.clip else { return false }
        let height = drawn.hips.y, speed = (drawn.hips.y - drawnBefore.hips.y) / max(lastStep, 1.0 / 240)
        func off(_ t: Float) -> Float {
            let high = clip.pose(at: t).hips.y * kit.hipShare, quick = (clip.pose(at: t + 0.02).hips.y - clip.pose(at: t - 0.02).hips.y) * kit.hipShare / 0.04
            return (high - height) * (high - height) / 100 + (quick - speed) * (quick - speed) / 14400
        }
        let from = stride(from: Float(0.06), through: lands - 0.13, by: 0.02).min { off($0) < off($1) } ?? 0.2
        blow.motion = .recorded(name, from: from, lands: lands, to: to)
        blow.startup = (lands - from) * 60 * style.quickness * hurry
        enter(.attacking(Attack(blow: blow)), takes: 0.14)
        (fresh, pending) = (nil, nil)
        return true
    }

    /// The two keys for apps and powers.
    private mutating func handle(_ pressed: Buttons, deltaTime: Float) {
        let canAct = isReady && status.trapped <= 0
        if pressed.contains(.power), canAct, energy >= 100, status.muted <= 0 {
            start(canForceQuit ? .forceQuit : .invoke(loadout.power))
            return
        }
        if tool != nil {
            // A tap throws it. Held down, it does what the app does.
            if pressed.contains(.app), canAct { appHeld = 0 }
            guard let time = appHeld else { return }
            appHeld = time + deltaTime
            guard canAct else { appHeld = nil; return }
            if !held.contains(.app) { start(.toss) } else if time > 0.26, let power = heldPower, status.muted <= 0 { start(.cast(power)) }
        } else {
            appHeld = nil
            guard pressed.contains(.app), canAct else { return }
            if let nearby { start(.pick(thing: nearby)) } else if status.muted <= 0, nextSlot != nil { start(.stomp) }
        }
    }

    /// Reaches for a tile in the air, as soon as the hands are free.
    mutating func reachFor(_ slot: Int) -> Bool {
        switch state {
        case .ready, .guarding, .handling(.stomp, _, hasDone: true): break
        default: return false
        }
        guard tool == nil, status.trapped <= 0, status.frozen <= 0 else { return false }
        start(.take(slot: slot))
        return true
    }

    /// The first app that is ready.
    var nextSlot: Int? { waits.firstIndex { $0 <= 0 } }
    /// What the tile in the hand can do. The match says so when it hands it over.
    var heldPower: AppPower?

    private mutating func start(_ deed: Deed) {
        appHeld = nil
        pending = nil
        let gesture: Gesture = switch deed {
        case .take: .snatch
        case .pick: .lift
        case .toss: .toss
        case .stomp, .cast, .invoke, .forceQuit: .call
        }
        enter(.handling(deed, gesture, hasDone: false), takes: 0.12)
    }

    mutating func hold(_ thing: Thing, power: AppPower?) {
        tool = (thing.id, thing.shape)
        heldPower = power
    }

    mutating func letGo() {
        tool = nil
        heldPower = nil
        appHeld = nil
    }

    mutating func dazzle(for time: Float) {
        enter(.dazzled(until: time), takes: 0.08)
        cover = 0
        pending = nil
    }

    mutating func undo() { if history.count > 20 { enter(.undoing(from: history.count - 1), takes: 0.05) } }

    /// Takes the deeds since the last time.
    mutating func takeDeeds() -> [Deed] {
        defer { deeds.removeAll(keepingCapacity: true) }
        return deeds
    }

    private var heading: Command.Heading {
        switch state {
        case .dashing(let way) where way > 0: return .dash
        case .running, .stopping: return .dash
        case .stepping, .circling: return .aside
        default: break
        }
        if let fresh { return fresh.heading }
        return wantsDown ? .down : wantsForward ? .forward : wantsBack ? .back : .still
    }

    // MARK: Changes

    /// Starts something else. The body gets there within about `time`.
    private mutating func enter(_ next: State, takes time: Float) {
        if case .dashing(let way) = state, way > 0 { fresh = (.dash, 0.1) }
        switch state {
        case .running, .stopping: fresh = (.dash, 0.1)
        case .stepping, .circling: fresh = (.aside, 0.14)
        default: break
        }
        if case .attacking(let attack) = state { keepAim(of: attack) }
        state = next
        self.time = 0
        flight = nil
        blendTime = time
        if isStanding, let loop = kit.loops[wantedGait ?? .idle] { gait = (wantedGait ?? .idle, loop.moment(like: BodyPlan(drawn, rig: rig))) }
    }

    /// A limb that was brought on to its mark is there, and what comes next starts from there as well.
    private mutating func keepAim(of attack: Attack) {
        guard simd_length_squared(attack.aim) > 1 else { return }
        let side = attack.blow.limb.side, isLeg = attack.blow.limb.isLeg
        if !isLeg, !recoil.isStill { return }
        for bone in isLeg ? [side.upLeg, side.leg, side.foot, side.toe] : [side.arm, side.foreArm, side.hand] {
            let change = pose[bone] * drawn[bone].inverse
            drawn[bone] = pose[bone]
            drawnBefore[bone] = change * drawnBefore[bone]
        }
        if isLeg, !footing[side].isDown { footing.put(side, at: side == .left ? goals(of: body).left : goals(of: body).right) }
    }

    mutating func strike(_ id: Blow.ID) {
        // With something in the hand, a punch becomes a blow with that.
        let isHand = kit.blows[id].map { !$0.limb.isLeg } ?? false
        guard let blow = isHand ? tool.map({ kit.smash(with: $0.shape) }) ?? kit.blows[id] : kit.blows[id] else { return }
        enter(.attacking(Attack(blow: blow)), takes: blow.startup < 14 ? 0.09 : 0.13)
        fresh = nil
        pending = nil
    }

    mutating func update(_ change: (inout Attack) -> Void) {
        guard case .attacking(var attack) = state else { return }
        change(&attack)
        state = .attacking(attack)
    }

    /// Takes a blow on the arms.
    /// `push` is how far that drives it back.
    mutating func cover(for stun: Float, push: Float, way: simd_float3, force: Float) {
        enter(.guarding(until: stun, force: force), takes: 0.1)
        cover = 1
        recoil.hit(.guarded, way: way, force: recording(at: 0) == nil ? force : force * 0.45)
        shoveFade = Self.shortShove
        shove = simd_float3(0, 0, -push / shoveFade)
    }

    mutating func reel(_ hurt: Hurt, for stun: Float, push: simd_float3) {
        enter(.reeling(until: stun, hurt), takes: 0.075)
        cover = 0
        pending = nil
        shoveFade = hurt.kind == .flinch ? Self.shortShove : Self.longShove
        shove = push / shoveFade
    }

    /// Loses the ground under the feet. `velocity` is where the body goes, `spot` where it was hit and `blow` what that adds there.
    mutating func fall(velocity: simd_float3, hitAt spot: simd_float3, blow: simd_float3, tone: Float, fading: Float) {
        if case .falling = state, ragdoll != nil {
            ragdoll?.accelerate(velocity * 0.7)
            ragdoll?.push(at: spot, blow)
            return
        }
        ragdoll = Ragdoll(
            body, before: bodyBefore, rig: rig, root: root, rootBefore: rootBefore, yaw: yaw, velocity: velocity, tone: tone, fading: fading, deltaTime: lastStep
        )
        ragdoll?.push(at: spot, blow)
        // From now on the root is the spot under the hips, and the body is no longer turned towards anyone.
        let under = outside(body.place(.hips))
        for path in [\Fighter.pose, \.drawnBefore] {
            self[keyPath: path][.hips] = turn * self[keyPath: path][.hips]
            self[keyPath: path].hips = simd_float3(0, pose.hips.y, 0)
        }
        root = simd_float3(under.x, 0, under.z)
        rootBefore = root
        drawn = pose
        body = Body(rig, pose)
        yaw = 0
        recoil = Recoil()
        enter(.falling, takes: 0.1)
        shove = .zero
        cover = 0
        (crouch, crouchSpeed) = (0, 0)
        pending = nil
        status.frozen = 0
        status.trapped = 0
    }

    /// Goes down like in a recording. False when there is none for it, or when the body is on its way down already.
    @discardableResult
    mutating func drop(_ kind: MotionSet.Drop, push: Float, isMirrored: Bool) -> Bool {
        guard !isDown, ragdoll == nil else { return false }
        isFalling = lowest(of: body) > 3
        if isFalling {
            // From as high as it was seen, whatever brought it there.
            let off = pose.hips.y + sag - drawn.hips.y
            drawn.hips.y += off
            drawnBefore.hips.y += off
        }
        // Whoever is in the middle of a jump is sent flying, whatever it was, and takes a little longer to come round.
        let flight = isInAir ? kit.parts[.drop(.flying)]?.fall?.joined(at: drawn.hips.y, speed: (drawn.hips.y - drawnBefore.hips.y) / max(lastStep, 1.0 / 240), gravity: gravity) : nil
        let kind = flight == nil ? kind : .flying
        guard let part = kit.parts[.drop(kind)], let fall = part.fall else { return false }
        let clip = part.recording.clip, way = abs(clip.pose(at: part.to).hips.z - clip.pose(at: fall.moment(at: flight?.from ?? 0)).hips.z) * kit.hipShare * rig.size
        enter(.dropping(kind, far: min(max(push / max(way, 1), 0.75), 1.35), isMirrored: isMirrored), takes: flight == nil ? 0.085 : 0.2)
        self.flight = flight
        (shove, cover, pending) = (.zero, 0, nil)
        (crouch, crouchSpeed) = (0, 0)
        recoil = Recoil()
        (status.frozen, status.trapped) = (0, 0)
        isLost = false
        return true
    }

    /// Seconds until the body is on the floor.
    var landsIn: Float {
        guard case .dropping(let kind, _, _) = state, let fall = kit.parts[.drop(kind)]?.fall else { return 0 }
        return (flight?.lasts ?? fall.lands) - time
    }

    /// Everything about where it is goes along, when the whole picture moves. `way` is on screen.
    mutating func moveAlong(by way: Float) {
        let along = simd_float3(0, 0, facing * way)
        root += along
        rootBefore += along
        footing.shift(by: along)
        history.removeAll()
    }

    mutating func lose() {
        // Finishes going down first.
        if case .dropping = state { isLost = true; return }
        if ragdoll == nil { fall(velocity: simd_float3(0, 0, -60), hitAt: outside(body.place(.head)), blow: .zero, tone: 0.1, fading: 0.1) }
        state = .beaten
        time = 0
    }

    /// Gets up again after losing a round.
    mutating func comeRound() {
        guard case .beaten = state else { return }
        state = .lying
        isSpent = true
        time = 0
    }

    mutating func perform(_ name: MotionLibrary.Name, from: Float = 0, to: Float? = nil, rate: Float = 1) {
        guard let clip = kit.library[name]?.clip else { return }
        enter(.performing(name, from: from, to: to ?? clip.duration, rate: rate), takes: 0.3)
    }

    mutating func rest() { if case .performing = state { enter(.ready, takes: 0.3) } }

    // MARK: One step of time

    /// Decides and moves. `away` is the way to the opponent's root, as this fighter sees it, and `threat` is true while a blow is
    /// coming that is worth putting the arms up for.
    ///
    /// When nobody is fighting it walks to `mark` by itself.
    mutating func act(towards away: simd_float3, threat: Bool, isFighting: Bool, mark: Float? = nil, deltaTime dt: Float) {
        status.pass(dt)
        if status.frozen > 0 {
            // Not responding.
            rootBefore = root
            return
        }
        // A heavy load slows everything down, except for falling.
        let dt = status.loaded > 0 && !isDropping ? dt * 0.62 : dt
        time += dt
        age += dt
        stanceTime += dt
        for i in waits.indices { waits[i] = max(waits[i] - dt, 0) }
        if status.healing > 0 { health = min(health + 4 * dt, 100) }
        rootBefore = root
        aside = max(aside - 9 * dt, Self.leastAside)
        thud = nil
        tired += ((health < 30 ? 1 - health / 30 : 0) - tired) * (1 - exp(-dt * 2))
        if let left = fresh?.left { fresh = left > dt ? (fresh!.heading, left - dt) : nil }
        var wanted = simd_float3.zero, motion = simd_float3.zero, isSlowToTurn = false, wantsCrouch = false, wantsCover = false

        switch state {
        case .ready:
            if status.trapped > 0 { pending = nil; break }
            guard isFighting else {
                let left = (mark ?? root.z) - root.z
                wanted.z = abs(left) < 3 ? 0 : min(max(left * 2.6, -style.retreat), style.walk)
                wanted.x = min(max(-root.x * 2.2, -42), 42)
                pending = nil
                break
            }
            if let pending, let blow = style.moves[pending.command] ?? style.moves[Command(heading: .still, button: pending.command.button)] { strike(blow); break }
            wantsCrouch = wantsDown
            wantsCover = wantsBack
            if !wantsDown {
                if wantsForward { wanted.z = style.walk } else if wantsBack, !threat { wanted.z = -style.retreat }
                if status.isStuck { wanted.z = 0 }
                if status.isWading { wanted.z *= 0.45 }
                if status.building > 0 || tool != nil { wanted.z *= status.building > 0 ? 0.4 : 0.86 }
            }
            // Drifts back into line, so a fight does not wander off towards the viewer.
            wanted.x = min(max(-root.x * 2.2, -42), 42)
        case .attacking(let attack):
            motion = advance(attack, towards: away, deltaTime: dt)
            isSlowToTurn = time > startup(attack.blow) * 0.5
        case .guarding(let until, _):
            motion = recordedTravel(deltaTime: dt)
            wantsCover = true
            wantsCrouch = wantsDown
            if time >= until { enter(.ready, takes: 0.14) }
        case .reeling(let until, _):
            motion = recordedTravel(deltaTime: dt)
            if time >= until { enter(.ready, takes: 0.22) }
        case .dashing(let way):
            let t = time / Self.dashLength
            motion = recording(at: time) == nil ? simd_float3(0, 0, way * style.dash * (way > 0 ? 0.78 : 0.67) * max(1 - t * t * 0.75, 0) * dt) : recordedTravel(deltaTime: dt) * (style.dash / 345)
            wantsCover = way < 0
            if way > 0, let pending { strike(style.moves[pending.command] ?? .flyingKick); break }
            if t >= 1 {
                // Keeps going for as long as the key is held.
                if way > 0, wantsForward, tool == nil, kit.loops[.run] != nil, away.z > Self.brakes + 22, !status.isStuck, !status.isWading {
                    enter(.running, takes: 0.14)
                    velocity.z = style.dash * 0.9
                } else { enter(.ready, takes: 0.12) }
            }
        case .running:
            if let pending { strike(style.moves[Command(heading: .dash, button: pending.command.button)] ?? .flyingKick); break }
            guard isFighting, wantsForward, !wantsDown, away.z > Self.brakes, !status.isStuck, !status.isWading else {
                guard kit.parts[.stop] != nil else { enter(.ready, takes: 0.2); break }
                // The foot that is in the air goes in front.
                let isLeftBehind = body.place(.leftFoot).z < body.place(.rightFoot).z, isLeftUp = body.place(.leftFoot).y > body.place(.rightFoot).y
                enter(.stopping(isMirrored: abs(body.place(.leftFoot).y - body.place(.rightFoot).y) > 6 ? !isLeftUp : !isLeftBehind), takes: 0.13)
                velocity = .zero
                break
            }
            wanted.z = style.dash * 1.06
            wanted.x = min(max(-root.x * 2.2, -42), 42)
        case .stopping:
            motion = recordedTravel(deltaTime: dt) * (style.dash / 345)
            if let pending, time > 0.1 { strike(style.moves[pending.command] ?? style.moves[Command(heading: .still, button: pending.command.button)] ?? .jab); break }
            if time >= Self.stopLength { enter(.ready, takes: 0.2) }
        case .circling(let side):
            if let pending { strike(style.moves[pending.command] ?? .backfist); break }
            if !isFighting || !held.contains(side > 0 ? .up : .down) || root.x * side > 58 { enter(.ready, takes: 0.16) } else { wanted.x = side * style.walk * 0.86 }
        case .jumping(let way, _):
            isSlowToTurn = true
            motion = recordedTravel(deltaTime: dt)
            guard let part = jump(way), let flight = part.flight else { enter(.ready, takes: 0.2); break }
            let now = moment(ofJump: part, at: time)
            if way >= 0, let pending, pending.command.button == .kick, now > flight.leaves + 0.04, now < flight.leaves + (flight.lands - flight.leaves) * 0.55, kickInAir() { break }
            if now > flight.lands + 0.13, let pending, let blow = style.moves[pending.command] { strike(blow); break }
            if now >= part.to - 0.001 { enter(.ready, takes: 0.2) }
        case .slipping:
            motion = recordedTravel(deltaTime: dt)
            if time > Self.slipLength * 0.55, let pending, let blow = style.moves[pending.command] { strike(blow); break }
            if time >= Self.slipLength { enter(.ready, takes: 0.18) }
        case .stepping(let side):
            let t = time / Self.asideLength
            motion = recording(at: time) == nil ? simd_float3(side * 262 * max(sin(min(t, 1) * .pi), 0) * dt, 0, 0) : recordedTravel(deltaTime: dt)
            if t > 0.55, let pending { strike(style.moves[pending.command] ?? .backfist); break }
            if t >= 1 {
                if isCircling, held.contains(side > 0 ? .up : .down) { circle(side) } else { enter(.ready, takes: 0.16) }
            }
        case .handling(let deed, let gesture, let hasDone):
            let share = time / handlingTime(deed)
            if !hasDone, share >= (deed == .stomp && part(for: deed) != nil ? Self.stompLands : part(for: deed)?.moment ?? gesture.moment / gesture.length) {
                deeds.append(deed)
                state = .handling(deed, gesture, hasDone: true)
            }
            if share >= 1 { enter(.ready, takes: 0.16) }
        case .dazzled(let until):
            if time >= until { enter(.ready, takes: 0.2) }
        case .undoing(let from):
            // Five times as fast as it happened.
            let index = from - Int(time * 5 * 30)
            guard index >= 0, index < history.count else { finishUndo(); break }
            let then = history[index]
            (root, yaw) = (then.root, then.yaw)
            health = max(health, then.health)
            isSlowToTurn = true
        case .falling, .beaten, .lying:
            isSlowToTurn = true
        case .dropping(let kind, _, let isMirrored):
            isSlowToTurn = true
            // Spun round by the blow, so that it falls away from whoever did it.
            if kind == .face { yaw += Self.spin * (Ease.ramp(time, 0.04, 0.75) - Ease.ramp(time - dt, 0.04, 0.75)) * (isMirrored ? 1 : -1) }
            guard let fall = kit.parts[.drop(kind)]?.fall else { break }
            let lands = flight?.lasts ?? fall.lands, now = fallen(time)
            if time >= lands, time - dt < lands { thud = outside(body.place(.spine2)) }
            if now >= fall.length {
                if isLost { state = .beaten; time = 0 } else if now > fall.length + 0.16 || !held.isDisjoint(with: [.up, .punch, .kick]) { rise() }
            } else { motion = recordedTravel(deltaTime: dt) }
        case .rising(_, let heading):
            let length = riseLength, t = time / length
            motion = recordedTravel(deltaTime: dt)
            // Comes round to face the opponent while getting to the feet.
            yaw = Ease.wrap(heading) * (1 - Ease.ramp(t, 0.35, 0.92))
            isSlowToTurn = true
            if t >= 1 { enter(.ready, takes: 0.24); isSpent = false }
        case .performing(_, let from, let to, let rate):
            if time * rate >= to - from { enter(.ready, takes: 0.35) } else { motion = recordedTravel(deltaTime: dt) }
        }

        if !isStanding { wanted = .zero }
        velocity += (wanted - velocity) * (1 - exp(-dt / 0.055))
        // A spring that never overshoots: it picks up speed first, as a body does when the knees give way.
        let wish: Float = wantsCrouch ? 1 : 0, pull: Float = 24, off = crouch - wish, push = crouchSpeed + pull * off, left = exp(-pull * dt)
        crouch = min(max(wish + (off + push * dt) * left, 0), 1)
        crouchSpeed = (crouchSpeed - pull * push * dt) * left
        cover += ((wantsCover ? 1 : 0) - cover) * (1 - exp(-dt / (wantsCover ? 0.028 : 0.07)))
        root += turn.act(motion) + (velocity + shove) * dt
        // Whatever a blow or a hit does, it stays in line. Otherwise both front legs end up in the same place.
        switch state {
        case .attacking, .reeling, .guarding, .handling, .dazzled: root.x += min(max(-root.x * 4, -60), 60) * dt
        default: break
        }
        walk(deltaTime: dt)
        shove *= exp(-dt / shoveFade)
        if !isSlowToTurn {
            let goal = atan2(away.x, max(away.z, 20))
            yaw += Ease.wrap(goal - yaw) * (1 - exp(-dt / (attack == nil ? 0.07 : 0.03)))
        }
        // Keeps to the middle of the stage. Anyone who ended up outside comes back by and by.
        let edge = max(62, abs(rootBefore.x) - 110 * dt)
        root.x = min(max(root.x, -edge), edge)
        if status.pull != 0, !isDown { root.z += status.pull * dt }
    }

    /// Goes on in the recorded way of standing or walking, at the pace the body is moving at.
    private mutating func walk(deltaTime dt: Float) {
        guard isStanding, !kit.loops.isEmpty else { return }
        let pace = velocity.z, isAhead = gait.kind == .ahead, isBack = gait.kind == .back
        var kind = MotionSet.Gait.idle
        if crouch < 0.3 { kind = pace > (isAhead ? 24 : 52) ? .ahead : pace < (isBack ? -20 : -42) ? .back : .idle }
        if let wantedGait { kind = wantedGait }
        if kit.loops[kind] == nil { kind = .idle }
        if kind != gait.kind, let loop = kit.loops[kind] {
            let now = kit.loops[gait.kind]?.plan(at: gait.time) ?? kit.stance.plan(at: stanceTime)
            gait = (kind, loop.moment(like: now))
            blendTime = blendTime ?? 0.17
        }
        guard let loop = kit.loops[gait.kind] else { return }
        let isAcross = gait.kind == .left || gait.kind == .right
        let natural = (isAcross ? loop.travel.x : loop.travel.z) / loop.length * rig.legShare * rig.size
        gait.time += dt * (gait.kind == .idle ? 1 - 0.25 * tired : min(max((isAcross ? velocity.x : pace) / natural, 0.45), 1.9))
    }

    /// What the legs have to do, when it is not up to how quickly the body moves.
    private var wantedGait: MotionSet.Gait? {
        switch state {
        case .running: .run
        case .circling(let side): side > 0 ? .left : .right
        default: nil
        }
    }

    /// On guard or getting there, with nothing else to do.
    private var isStanding: Bool {
        switch state {
        case .ready, .guarding, .running, .circling: true
        default: false
        }
    }

    /// The recorded way of doing something by hand.
    private func part(for deed: Deed) -> FighterKit.Part? {
        switch deed {
        case .stomp: kit.parts[.stomp]
        case .pick: kit.parts[.take]
        case .toss: kit.parts[.toss]
        default: nil
        }
    }

    private func handlingTime(_ deed: Deed) -> Float {
        switch deed {
        case .stomp: 1.12 / style.quickness
        case .take: 0.42
        case .pick: 0.58
        case .toss: 0.56
        case .cast: 0.62
        case .invoke, .forceQuit: 0.7
        }
    }

    private mutating func finishUndo() {
        history.removeAll()
        enter(.ready, takes: 0.12)
        footing.reset(goals(of: currentPlan()))
    }

    /// Where a blow carries the body in this frame, and what follows after it.
    private mutating func advance(_ attack: Attack, towards away: simd_float3, deltaTime dt: Float) -> simd_float3 {
        var attack = attack
        let blow = attack.blow, lands = startup(blow), length = total(blow)
        if let pending, attack.next == nil, time > lands * 0.35, let next = style.strings[blow.id]?[pending.command.button] {
            attack.next = next
            self.pending = nil
        }
        if let next = attack.next, time > lands + (blow.active + 4) / 60 / style.quickness {
            strike(next)
            return .zero
        }
        var motion = recordedTravel(deltaTime: dt)
        // A body that has been hit stops the one behind the blow.
        if attack.hasTouched, motion.z > 0 { motion.z *= blow.id == .flyingKick ? 0.2 : 0.55 }
        // Makes up for the distance while the foot that carries the weight can still go along.
        if time <= lands {
            let share = Ease.soft(time / max(lands * 0.92, 0.01)), most = 430 * dt, step = min(max(attack.gap * share - attack.covered, -most), most)
            attack.covered += step
            motion.z += step
        }
        state = .attacking(attack)
        if time >= length { enter(.ready, takes: 0.16) }
        return motion
    }

    private var riseLength: Float {
        guard case .rising(let isOnBack, _) = state else { return 1 }
        // Quicker than anyone would at home, but not out of this world.
        let natural = kit.parts[.rise(isOnBack: isOnBack)].map { ($0.to - $0.from) / 1.85 } ?? (isOnBack ? 1.02 : 1.14)
        return min(max(natural, 1), 1.35) * (isSpent ? 1.5 : 1)
    }

    /// The recording that is playing and where it is in it.
    private struct Playing {
        let recording: Recording
        let time: Float
        var turn: Float = 0
        /// How much of the way it goes counts, sideways and ahead.
        var spread = simd_float2(0.3, 1)
    }

    private func recording(at time: Float) -> Playing? {
        switch state {
        case .attacking(let attack):
            guard case .recorded(let name, let from, let lands, let to) = attack.blow.motion, let recording = kit.library[name] else { return nil }
            return Playing(recording: recording, time: moment(time, attack.blow, from, lands, to), turn: kit.reaches[attack.blow.id]?.turn ?? 0)
        case .stepping(let side):
            guard let part = kit.parts[.aside(side > 0 ? .left : .right)] else { return nil }
            return Playing(recording: part.recording, time: part.from + (part.to - part.from) * min(max(time / Self.asideLength, 0), 1), spread: simd_float2(1, 0.2))
        case .guarding(let until, let force):
            // Ducked behind the arms there is nothing recorded.
            guard crouch < 0.3, let part = kit.parts[.guarded(force > 0.85 ? .heavy : .medium)] else { return nil }
            return Playing(recording: part.recording, time: min(part.from + max(time, 0) * max(min((part.to - part.from) / until, 1.7), 1), part.to), spread: simd_float2(0.5, 0.35))
        case .dashing(let way):
            guard let part = kit.parts[way > 0 ? .dash : .hop] else { return nil }
            return Playing(recording: part.recording, time: part.from + (part.to - part.from) * min(max(time / Self.dashLength, 0), 1), spread: simd_float2(0.3, way > 0 ? 0.9 : 1.15))
        case .stopping(let isMirrored):
            guard let part = kit.parts[.stop] else { return nil }
            return Playing(recording: isMirrored ? part.mirrored ?? part.recording : part.recording, time: part.from + (part.to - part.from) * min(max(time / Self.stopLength, 0), 1))
        case .jumping(let way, let far):
            guard let part = jump(way) else { return nil }
            return Playing(recording: part.recording, time: moment(ofJump: part, at: time), spread: part.spread * simd_float2(1, far))
        case .slipping(let way):
            guard let part = kit.parts[.slip(isAhead: way > 0)] else { return nil }
            return Playing(recording: part.recording, time: part.from + (part.to - part.from) * min(max(time / Self.slipLength, 0), 1), spread: part.spread)
        case .handling(let deed, _, _):
            guard let part = part(for: deed) else { return nil }
            var share = min(max(time / handlingTime(deed), 0), 1)
            if deed == .stomp {
                // The foot stays where it has hit for a moment, with the whole weight on it.
                share = share < Self.stompLands ? part.moment * share / Self.stompLands : share < Self.stompLifts ? part.moment + 0.05 * (share - Self.stompLands) / (Self.stompLifts - Self.stompLands)
                    : part.moment + 0.05 + (0.95 - part.moment) * (share - Self.stompLifts) / (1 - Self.stompLifts)
            }
            return Playing(recording: part.recording, time: part.from + (part.to - part.from) * share, spread: deed == .stomp ? simd_float2(1, 1) : simd_float2(0.3, 0.4))
        case .reeling(let until, let hurt):
            guard let part = kit.part(for: hurt) else { return nil }
            // At its own pace as long as there is time for that. The rest of it is left out.
            return Playing(recording: part.recording, time: min(part.from + max(time, 0) * max(min((part.to - part.from) / until, 1.5), 1), part.to), spread: simd_float2(0.6, 0.35))
        case .dropping(let kind, let far, let isMirrored):
            guard let part = kit.parts[.drop(kind)], let fall = part.fall else { return nil }
            return Playing(recording: isMirrored ? part.mirrored ?? part.recording : part.recording, time: fall.moment(at: fallen(time)), spread: part.spread * simd_float2(1, far))
        case .rising(let isOnBack, _):
            let t = min(time / riseLength, 1)
            if let part = kit.parts[.rise(isOnBack: isOnBack)] { return Playing(recording: part.recording, time: part.from + (part.to - part.from) * max(t, 0)) }
            guard let recording = kit.library[isOnBack ? .riseFromBack : .riseFromFront] else { return nil }
            return Playing(recording: recording, time: isOnBack ? 0.9 + 2.85 * t : 4.55 + 3.6 * t)
        case .performing(let name, let from, _, let rate):
            guard let recording = kit.library[name] else { return nil }
            return Playing(recording: recording, time: from + max(time, 0) * rate)
        default: return nil
        }
    }
    private static let asideLength: Float = 0.32
    private static let stopLength: Float = 0.46, slipLength: Float = 0.44
    /// How far away from the other one a run has to end.
    private static let brakes: Float = 118
    /// When the heel of a stomp hits the floor, and when it leaves it again, as shares of the whole.
    private static let stompLands: Float = 0.43, stompLifts: Float = 0.64
    /// How much of the way the stomping foot is held on the floor. The legs in the recording are not everybody's.
    private var stomping: Float {
        guard case .handling(.stomp, _, _) = state, kit.parts[.stomp] != nil else { return 0 }
        let share = time / handlingTime(.stomp)
        return Ease.ramp(share, Self.stompLands - 0.06, Self.stompLands) * (1 - Ease.ramp(share, Self.stompLifts, Self.stompLifts + 0.07))
    }
    private static let spin: Float = 2.35
    private static let dashLength: Float = 0.33

    /// How far a recorded fall has come.
    private func fallen(_ time: Float) -> Float { flight?.time(after: time) ?? time }
    /// As the body measures it.
    private var gravity: Float { 981 / rig.size }

    /// Where a blow is in its movement: on time for the moment it lands, and at its own pace after that.
    private func moment(_ time: Float, _ blow: Blow, _ from: Float, _ lands: Float, _ to: Float) -> Float {
        let startup = startup(blow), rest = total(blow) - startup
        if blow.id == .flyingKick, time >= startup {
            // Down again as quickly as gravity does it, and no quicker.
            let touches: Float = 0.66, falls = touches - lands, after = time - startup
            return after < falls ? lands + after : min(touches + (to - touches) * (after - falls) / max(rest - falls, 0.05), to)
        }
        return time < startup ? from + (lands - from) * max(time, 0) / startup : lands + (to - lands) * min((time - startup) / rest, 1)
    }

    private func recordedTravel(deltaTime dt: Float) -> simd_float3 {
        guard let now = recording(at: time), let before = recording(at: time - dt) else { return .zero }
        var way = (now.recording.clip.pose(at: now.time).hips - before.recording.clip.pose(at: before.time).hips).flat * (kit.hipShare * rig.size)
        way = simd_quatf(angle: now.turn, axis: .up).act(way)
        return simd_float3(way.x * now.spread.x, 0, way.z * now.spread.y)
    }

    /// How far the recording still carries the body before the blow lands.
    var travelLeft: Float {
        guard let attack, case .recorded(let name, let from, let lands, let to) = attack.blow.motion, let clip = kit.library[name]?.clip else { return 0 }
        let now = moment(time, attack.blow, from, lands, to)
        return now < lands ? (clip.pose(at: lands).hips.z - clip.pose(at: now).hips.z) * kit.hipShare * rig.size : 0
    }

    /// What is on its way to hit, and how far it has come: 1 from just before it lands until just after that. `isOut` is for as long as
    /// it may still be in the way of something.
    var strike: (limb: Blow.Limb, share: Float, isOut: Bool)? {
        guard let attack else { return nil }
        let lands = startup(attack.blow), after = time - lands - attack.blow.active / 60
        return (attack.blow.limb, Ease.ramp(time, lands - 0.24, lands - 0.02) * (1 - Ease.ramp(after, 0.05, 0.25)), time > lands - 0.1 && after < 0.3)
    }

    /// What hits, where it is now.
    var strikingPoint: simd_float3? { attack.map { outside(FighterKit.point(of: $0.blow.limb, body, rig, tool: tool.map { ($0.shape, tilt) })) } }

    // MARK: The pose

    /// Works out what the body looks like now. Call once both fighters have moved.
    mutating func settle(walls: ClosedRange<Float>, deltaTime dt: Float) {
        (bodyBefore, poseBefore) = (body, pose)
        let stepBefore = max(lastStep, 1.0 / 240)
        lastStep = dt
        if status.frozen > 0 { return }
        if case .undoing(let from) = state {
            arms.left.reset(); arms.right.reset()
            let index = min(max(from - Int(time * 5 * 30), 0), history.count - 1)
            guard index >= 0 else { return }
            drawnBefore = drawn
            drawn = history[index].pose
            pose = drawn
            body = Body(rig, pose)
            footing.release(goals(of: body))
            return
        }
        defer {
            if ticksSinceNote >= 1, !isDown || ragdoll != nil {
                ticksSinceNote = 0
                history.append((root, yaw, pose, health))
                if history.count > Self.remembers { history.removeFirst() }
            } else { ticksSinceNote += 1 }
        }
        if case .falling = state { drop(walls: walls, deltaTime: dt); return }
        if case .beaten = state { drop(walls: walls, deltaTime: dt); return }
        if case .lying = state {
            drop(walls: walls, deltaTime: dt)
            if time > (isSpent ? 1.3 : 0.42) || (time > 0.14 && !isSpent && !held.isDisjoint(with: [.up, .punch, .kick])) { rise() } else { return }
        }

        var target: Pose, plan: BodyPlan?, contacts: (left: Bool, right: Bool)?
        let recorded = recording(at: time)
        // Ducking in the middle of something recorded, for one. That has to flow over too.
        if (recorded != nil) != wasRecorded, blendTime == nil { blendTime = 0.18 }
        wasRecorded = recorded != nil
        if let now = recorded {
            target = now.recording.clip.pose(at: now.time)
            target.hips = simd_float3(0, target.hips.y * kit.hipShare, 0)
            // Further down than in the recording, which was only for show.
            if isSlipping { target.hips.y -= 18 * sin(min(max(time / Self.slipLength / 0.9, 0), 1) * .pi) }
            target[.hips] = simd_quatf(angle: now.turn, axis: .up) * target[.hips]
            var down = now.recording.contact(at: now.time)
            if let attack, attack.blow.limb.isLeg, time > startup(attack.blow) * 0.35, time < startup(attack.blow) + (attack.blow.active + attack.blow.recovery * 0.5) / 60 {
                // The foot that hits goes where the blow takes it, also close above the floor.
                if attack.blow.limb.side == .left { down.left = false } else { down.right = false }
            }
            contacts = down
            ease(grip: attack?.blow.grip ?? 1)
            turnTool()
        } else {
            raise(deltaTime: dt)
            let current = currentPlan()
            plan = current
            target = current.pose(rig)
            anatomy.settle(&target)
            turnTool()
            grips = (grips.left + (current.left.grip - grips.left) * 0.3, grips.right + (current.right.grip - grips.right) * 0.3)
        }

        if let blendTime {
            // The next thing begins where the body is, and not over the spot it was swaying about.
            shiftRoot(by: (drawn.hips - target.hips).flat)
            blend.begin(from: drawn, before: drawnBefore, to: target, takes: blendTime, gravity: isFalling ? gravity : nil, deltaTime: stepBefore)
            isFalling = false
            self.blendTime = nil
        }
        drawnBefore = drawn
        drawn = blend.apply(to: target, deltaTime: dt)
        recoil.settle(deltaTime: dt)
        pose = recoil.apply(to: drawn, rig: rig)
        // Whatever blending and a blow have made of it, it is still a human body.
        anatomy.settle(&pose)
        if let left = arms.left.follow(anatomy.arm(.left, pose), deltaTime: dt) { anatomy.set(.left, left, &pose) }
        if let right = arms.right.follow(anatomy.arm(.right, pose), deltaTime: dt) { anatomy.set(.right, right, &pose) }
        body = Body(rig, pose)
        holdBackArms(deltaTime: dt)
        stayOnFloor(like: recorded == nil ? nil : target, deltaTime: dt)

        // The feet.
        let moved = (root - rootBefore) / max(dt, 1e-4), hips = outside(body.place(.hips))
        if let plan {
            let home = goals(of: plan)
            if let lifted = liftedFoot {
                // One leg kicks while the other one stands.
                let isLeft = lifted == .left
                footing.follow(home, hips: hips, contacts: (!isLeft, isLeft), size: rig.size, deltaTime: dt)
            } else if isStanding, crouch < 0.12, let steps = kit.loops[gait.kind]?.contact(at: gait.time) {
                footing.follow(goals(of: body), hips: hips, contacts: steps, size: rig.size, deltaTime: dt)
            } else {
                footing.stand(home, hips: hips, velocity: moved, size: rig.size, deltaTime: dt)
            }
        } else if var contacts {
            var wanted = goals(of: body)
            let held = stomping
            if held > 0 {
                wanted.right.ball.y *= 1 - held
                wanted.right.heel *= 1 - held
                contacts.right = held > 0.95
            }
            let isFirm = isPushingOff || isSlipping && time < Self.slipLength * 0.5, isGoingBack: Bool = if case .jumping(let way, _) = state { way < 0 } else { false }
            if isSlipping || isFirm && !isGoingBack {
                // For as long as the leg reaches down there.
                func reaches(_ side: Side) -> Bool { simd_distance(body.place(side.upLeg), inside(footing[side].now.ball)) < rig.legLength + 10 }
                contacts = (reaches(.left), reaches(.right))
            }
            footing.follow(wanted, hips: hips, contacts: contacts, isFirm: isFirm, isOneByOne: isSlipping, size: rig.size, deltaTime: dt)
        }
        plant(deltaTime: dt, contacts: contacts ?? (true, true))
    }

    /// No hand is quicker than this, also when the shortest way to where it has to be leads over the shoulder.
    private mutating func holdBackArms(deltaTime dt: Float) {
        let before = bodyBefore.turn(.spine2).inverse, now = body.turn(.spine2).inverse, most = 20 * max(dt * 60, 0.05)
        for side in Side.allCases {
            let way = simd_distance(before.act(bodyBefore.place(side.hand) - bodyBefore.place(.spine2)), now.act(body.place(side.hand) - body.place(.spine2)))
            guard way > most else { continue }
            for bone in [side.arm, side.foreArm, side.hand] { pose[bone] = simd_slerp(poseBefore[bone], pose[bone], most / way) }
            anatomy.settle(arm: side, &pose)
            body = Body(rig, pose)
        }
    }

    private mutating func raise(deltaTime dt: Float) {
        let quick: Float = cover > raised.now ? 27 : 17, away = raised.now - cover, pull = raised.speed + away * quick, fade = exp(-quick * dt)
        raised = (min(max(cover + (away + pull * dt) * fade, 0), 1), (raised.speed - pull * quick * dt) * fade)
    }

    /// Puts the root somewhere else under a body that stays where it is.
    private mutating func shiftRoot(by way: simd_float3) {
        guard simd_length_squared(way) > 1e-4 else { return }
        let over = turn.act(way) * rig.size
        root += over
        rootBefore += over
        drawn.hips -= way
        drawnBefore.hips -= way
    }

    /// Which way the thing in the hand points right now.
    private mutating func turnTool() {
        guard tool != nil else { return }
        var wish: Float = 1.5, isQuick = false
        switch state {
        case .attacking(let attack):
            guard attack.blow.limb.isTool else { break }
            isQuick = true
            if case .gesture(let gesture) = attack.blow.motion { wish = gesture.tilt.number(moment(time, attack.blow, 0, gesture.moment, gesture.length)) } else {
                let lands = startup(attack.blow)
                wish = Blow.tilt(at: time < lands ? time / lands - 1 : (time - lands) / max(total(attack.blow) - lands, 0.01))
            }
        case .handling(let deed, let gesture, _): wish = gesture.tilt.number(time * gesture.length / handlingTime(deed)); isQuick = true
        default: break
        }
        tilt += (wish - tilt) * (isQuick ? 0.7 : 0.25)
    }

    /// Where the thing in the hand is, as this fighter sees it: its grip, which way it points and which way its flat side looks.
    var toolPlace: (grip: simd_float3, along: simd_float3, face: simd_float3)? {
        guard tool != nil else { return nil }
        let held = FighterKit.held(body, rig, tilt: tilt)
        return (outside(body.place(rig.fists[1])), turn.act(held.along), turn.act(held.face))
    }

    private mutating func ease(grip: Float) { grips = (grips.left + (grip - grips.left) * 0.25, grips.right + (grip - grips.right) * 0.25) }

    private var liftedFoot: Side? {
        guard case .attacking(let attack) = state, case .gesture(let gesture) = attack.blow.motion, let lifted = gesture.lifted else { return nil }
        let now = moment(time, attack.blow, 0, gesture.moment, gesture.length)
        return now >= lifted.from && now <= lifted.to ? lifted.side : nil
    }

    /// Puts the legs where the feet are.
    private mutating func plant(deltaTime dt: Float, contacts: (left: Bool, right: Bool)) {
        // Somebody who kneels or lies does not stand on their feet, and the recording knows where the legs are.
        let isLow: Bool = switch state { case .dropping, .rising: true; default: false }
        for side in Side.allCases {
            let wish: Float = isLow && !(side == .left ? contacts.left : contacts.right) ? 0 : 1
            standing[side.rawValue] = min(standing[side.rawValue] + (wish - standing[side.rawValue]) * (1 - exp(-dt / 0.045)), 1 - footing[side].falling)
        }
        func goal(_ foot: Footing.Foot) -> Footing.Goal {
            var ball = inside(simd_float3(foot.now.ball.x, 0, foot.now.ball.z))
            ball.y = foot.now.ball.y / rig.size
            // With the toes up it stands on the heel, and that is not below the floor either.
            if foot.now.heel < 0 { ball.y = max(ball.y, 15 * sin(min(-foot.now.heel, 1))) }
            return Footing.Goal(ball: ball, yaw: foot.now.yaw - yaw, heel: foot.now.heel)
        }
        var feet = (left: goal(footing.left), right: goal(footing.right))
        // The knees take up what the legs are short of, but not in one frame.
        let need = min(Adjust.sag(body, rig, feet: &feet), 11) * min(standing.x, standing.y), speed: Float = need > sag ? 95 : 60
        sag += min(max(need - sag, -speed * dt), speed * dt)
        if sag > 0.02 {
            pose.hips.y -= sag
            body = Body(rig, pose)
        }
        // Whoever squats as deep as the knees go cannot get any lower. In the air nothing holds anybody up.
        let bearing = standing * simd_float2(1 - Ease.ramp(feet.left.ball.y, 2, 10), 1 - Ease.ramp(feet.right.ball.y, 2, 10))
        let rise = Adjust.rise(body, rig, feet: feet, standing: bearing)
        if rise > 0.02 {
            pose.hips.y += min(rise, 24)
            body = Body(rig, pose)
        }
        let loose = body
        // First roughly, to see whether the pelvis has to help.
        for side in Side.allCases where standing[side.rawValue] > 0.995 {
            let goal = side == .left ? feet.left : feet.right
            Adjust.moveFoot(side, by: goal.ball + simd_float3(0, rig.ballHeight(side), 0) - body.place(side.toe), &pose, &body, rig)
        }
        anatomy.helpHips(&pose)
        // But only as far as the back goes along.
        anatomy.settle(&pose)
        body = Body(rig, pose)
        func put() -> Float {
            var short: Float = 0
            for side in Side.allCases where standing[side.rawValue] > 0.005 {
                let goal = side == .left ? feet.left : feet.right, rest = rig.rest[side.foot.rawValue], now = loose.turn(side.foot), front = (now * rest.inverse).act(.ahead)
                // On the floor a foot is flat or on its ball. In the air it is turned the way it was.
                let turned = simd_quatf(yaw: Ease.wrap(goal.yaw - atan2(front.x, front.z))) * now, firm = 1 - Ease.ramp(goal.ball.y, 1, 10), share = standing[side.rawValue]
                let toes = turned * pose[side.toe]
                var ball = goal.ball + simd_float3(0, rig.ballHeight(side), 0), heel = goal.heel
                if share < 0.995 { ball = simd_mix(loose.place(side.toe), ball, simd_float3(repeating: share)) }
                var best: (off: Float, pose: Pose)?
                for round in 0..<4 {
                    let flat = simd_quatf(yaw: goal.yaw, pitch: heel) * rest, turn = turned.toward(flat, firm * share)
                    let toe = toes.toward(simd_quatf(yaw: goal.yaw, pitch: heel * 0.15) * rig.rest[side.toe.rawValue], firm * share)
                    Adjust.place(side, ball: ball, foot: turn, toe: toe, &pose, &body, rig)
                    // An ankle only gives so much. What is left the heel does: it comes off the floor.
                    let over = anatomy.angles(of: side.foot, anatomy.turn(of: side.foot, pose)).x - 0.58
                    if over > 0.01, round < 2 { heel += over * 1.15 * firm; continue }
                    anatomy.settle(leg: side, &pose)
                    body.update(rig, pose, from: side.upLeg.rawValue)
                    // With the toes or the heel far up, the other end of the sole can still be below the floor.
                    let low = -sunk(side), want = goal.ball + simd_float3(0, rig.ballHeight(side), 0), off = (want - body.place(side.toe)) * share
                    let lift = low < -0.6 && share > 0.9 ? -0.6 - low : 0
                    guard lift > 0.1 || simd_length_squared(off) > 0.1 else { break }
                    // When trying harder makes it worse, the joint has nothing left to give.
                    let far = simd_length(off)
                    if let best, far > best.off * 0.95 {
                        if far > best.off { pose = best.pose; body.update(rig, pose, from: side.upLeg.rawValue) }
                        break
                    }
                    best = (far, pose)
                    // A stretched leg does not get any longer.
                    guard lift > 0.1 || simd_distance(body.place(side.upLeg), body.place(side.foot)) < rig.legLength * 0.985 else { break }
                    // A joint that is at its end has moved the foot. The others bring it back.
                    ball += lift > 0.1 ? simd_float3(0, lift, 0) : off
                }
                short = max(short, (goal.ball.y + rig.ballHeight(side) - body.place(side.toe).y) * bearing[side.rawValue])
            }
            return short
        }
        // What is still missing the hips have to give.
        let short = put()
        if short > 0.3 {
            pose.hips.y += min(short, 12)
            body = Body(rig, pose)
            _ = put()
        }
        keepOutOfFloor()
    }

    /// How deep the lower end of a sole is in the floor.
    private func sunk(_ side: Side) -> Float { -min(body.place(rig.soles[side.rawValue * 2]).y, body.place(rig.soles[side.rawValue * 2 + 1]).y) }
    private mutating func keepOutOfFloor() {
        for side in Side.allCases where sunk(side) > 0.8 { Adjust.moveFoot(side, by: simd_float3(0, sunk(side) - 0.6, 0), &pose, &body, rig) }
    }

    /// What the body wants to do when nothing recorded is playing.
    private func currentPlan() -> BodyPlan {
        var plan = (isStanding ? kit.loops[gait.kind]?.plan(at: gait.time) : nil) ?? kit.stance.plan(at: stanceTime)
        if isStanding, gait.kind != .idle, gait.kind != .run, !kit.hasOwnSteps || wantedGait != nil, let still = kit.loops[.idle]?.plan(at: stanceTime) {
            // The legs walk, and the rest stays on guard.
            (plan.left, plan.right, plan.head) = (still.left, still.right, still.head)
            plan.chest = simd_mix(still.chest, plan.chest, simd_float3(repeating: 0.3))
        }
        if tired > 0.01 {
            // Out of breath: lower, heavier, with the hands coming down.
            plan.hips.y -= 4 * tired
            plan.chest.y += (0.16 + 0.05 * sin(age * 4.6)) * tired
            plan.head.y += 0.1 * tired
            plan.left.place.y -= (6 + 1.5 * sin(age * 4.6)) * tired
            plan.right.place.y -= (8 + 1.5 * sin(age * 4.6)) * tired
        }
        if let tool {
            // Carried upright in front of the shoulder. A heavy one pulls the arm down.
            let weight = min(tool.shape.mass / 6, 1)
            plan.right = BodyPlan.Hand(place: simd_float3(-13, -9 - 6 * weight, 27), elbow: 0.45, roll: 0.05, grip: 1)
            plan.hips.y -= 1.5 * weight
            plan.chest.z -= 0.03 * weight
        }
        if !isStanding || kit.loops[gait.kind] == nil {
            // Leans into the way it is going.
            let pace = velocity.z / 140
            plan.chest.y += 0.05 * pace
            plan.hips.y -= 2.4 * abs(pace)
        }
        plan = kit.duck.map { plan.mixed(with: $0, crouch) } ?? Stance.crouched(plan, crouch)
        plan = Stance.guarding(plan, raised.now, crouch: crouch, cover: kit.cover)
        if tool != nil, raised.now > 0 {
            // Behind it rather than behind the arms.
            plan.right.place += (simd_float3(-3, -14 - 8 * crouch, 34) - plan.right.place) * raised.now
            plan.right.roll *= 1 - raised.now
        }
        if status.trapped > 0 {
            let t = (age * 1.1).truncatingRemainder(dividingBy: Gesture.boxedIn.length)
            plan = Gesture.boxedIn.applied(to: plan, at: 0.2 + t * 0.7)
        }
        switch state {
        case .attacking(let attack):
            if case .gesture(let gesture) = attack.blow.motion { plan = gesture.applied(to: plan, at: moment(time, attack.blow, 0, gesture.moment, gesture.length)) }
        case .dashing(let way):
            let t = time / Self.dashLength, hop = sin(min(t, 1) * .pi)
            plan.hips += simd_float3(0, -5 - 3 * hop, way * 4 * hop)
            plan.chest.y += 0.14 * way * hop
            plan.head.y -= 0.08 * way * hop
        case .stepping(let side):
            let t = min(time / 0.3, 1), dip = sin(t * .pi)
            plan.hips += simd_float3(side * 5 * dip, -11 * dip, 0)
            plan.chest += simd_float3(0, 0.12 * dip, -side * 0.26 * dip)
            plan.pelvis.z -= side * 0.08 * dip
        case .handling(let deed, let gesture, _):
            plan = gesture.applied(to: plan, at: time * gesture.length / handlingTime(deed))
        case .dazzled(let until):
            plan = Gesture.shield.applied(to: plan, at: time * Gesture.shield.length / until)
        case .reeling(let until, let hurt):
            plan = Self.hurt(plan, hurt.kind, at: time, of: until, side: facing)
        default: break
        }
        return plan
    }

    /// Off balance: what the muscles do after the blow itself has passed through.
    private static func hurt(_ plan: BodyPlan, _ hurt: Hurt.Kind, at time: Float, of length: Float, side: Float) -> BodyPlan {
        let rise = Ease.ramp(time, 0, 0.1), fall = 1 - Ease.ramp(time, length * 0.45, length), much = rise * fall
        var off = plan
        switch hurt {
        case .flinch:
            off.chest.y -= 0.06
            off.left.place += simd_float3(3, -7, -5)
            off.right.place += simd_float3(-4, -7, -3)
        case .rocked:
            // Arms out for balance, weight on the heels.
            let sway = sin(time * 9) * 0.05
            off.hips += simd_float3(0, -7, -7)
            off.chest += simd_float3(0.16, -0.3, sway)
            off.head.y -= 0.22
            off.left.place = simd_float3(27, -9, 17)
            off.right.place = simd_float3(-31, -4, 10)
            off.left.elbow = 1
            off.right.elbow = 1.1
            off.left.grip = 0.2
            off.right.grip = 0.2
        case .folded:
            // Bent over the pain, arms across it.
            off.hips += simd_float3(0, -12, -9)
            off.chest.y += 0.62
            off.head.y += 0.3
            off.left.place = simd_float3(5, -24, 15)
            off.right.place = simd_float3(-6, -26, 13)
            off.left.elbow = 0.5
            off.right.elbow = 0.5
        case .buckled:
            off.hips += simd_float3(3, -15, 2)
            off.chest += simd_float3(0, 0.24, 0.12)
            off.left.place += simd_float3(6, -16, -3)
            off.right.place += simd_float3(-12, -8, -2)
        }
        return plan.mixed(with: off, much)
    }

    // MARK: On the floor

    private mutating func drop(walls: ClosedRange<Float>, deltaTime dt: Float) {
        guard var doll = ragdoll else { return }
        arms.left.reset(); arms.right.reset()
        doll.advance(walls: walls, deltaTime: dt)
        if !doll.isSound {
            // Never seen, but a match must go on.
            ragdoll = nil
            enter(.ready, takes: 0.3)
            return
        }
        ragdoll = doll
        root = simd_float3(doll.hips.x, 0, doll.hips.z)
        let target = doll.pose(rig, root: root)
        if let blendTime {
            blend.begin(from: drawn, before: drawn, to: target, takes: blendTime, deltaTime: max(dt, 1.0 / 240))
            self.blendTime = nil
        }
        drawnBefore = drawn
        drawn = blend.apply(to: target, deltaTime: dt)
        pose = drawn
        anatomy.settle(&pose)
        body = Body(rig, pose)
        footing.release(goals(of: body))
        ease(grip: 0.25)
        if case .falling = state, doll.isAtRest { state = .lying; time = 0 }
    }

    private func lowest(of body: Body) -> Float { Hull.lowest(of: body, rig, chest: kit.chestDepth, belly: kit.bellyDepth) }

    /// Somebody on the floor is as far above it as in the recording, also while one recording flows into the next. Whoever was hit in the
    /// air has to fall that far first.
    private mutating func stayOnFloor(like target: Pose?, deltaTime dt: Float) {
        var need: Float = 0, share = 1 - exp(-dt * 31)
        if let target, isDown, ragdoll == nil {
            let low = lowest(of: body)
            if blend.isFlying {
                floorLift = 0
                guard low < 0.5 else { return }
                blend.land()
            }
            // Down already, while the recording is still in the air.
            if let flight, time < flight.lasts { (need, share) = (-low, 1) } else { need = lowest(of: Body(rig, target)) - low }
        }
        floorLift += (need - floorLift) * share
        guard abs(floorLift) > 0.05 else { return }
        pose.hips.y += floorLift
        body = Body(rig, pose)
    }

    private mutating func rise() {
        // Which way it lies, and on which side.
        let isOnBack: Bool, toHead: simd_float3
        if let doll = ragdoll { (isOnBack, toHead) = (doll.isOnBack, doll.lie) } else {
            isOnBack = body.turn(.spine2).act(.ahead).y > 0
            toHead = turn.act((body.place(.head) - body.place(.hips)).flat)
        }
        let lie = isOnBack ? -toHead : toHead, heading = atan2(lie.x, lie.z), last = yaw
        ragdoll = nil
        for pose in [\Fighter.drawn, \.drawnBefore] { self[keyPath: pose].hips.y += floorLift }
        floorLift = 0
        // The recording faces along z, so the body has to be seen from there.
        yaw = heading
        let back = simd_quatf(angle: last - heading, axis: .up)
        for pose in [\Fighter.drawn, \.drawnBefore] { self[keyPath: pose][.hips] = back * self[keyPath: pose][.hips] }
        body = Body(rig, drawn)
        enter(.rising(isOnBack: isOnBack, heading: heading), takes: 0.42)
        footing.release(goals(of: body))
    }

    // MARK: Corrections by the match

    #if DEBUG
    mutating func begin(_ deed: Deed) { start(deed) }

    /// What it is doing, in a few words.
    var summary: String {
        switch state {
        case .attacking(let attack): "\(attack.blow.id.rawValue) at \(Int(time * 60)) of \(Int(startup(attack.blow) * 60))"
        case .reeling(_, let hurt): "\(hurt.kind) at \(Int(time * 60))"
        default: "\("\(state)".prefix(14)) at \(Int(time * 60))"
        }
    }
    #endif

    /// Changes the finished pose, for contact with the other body.
    mutating func adjust(_ change: (inout Pose, inout Body, Rig) -> Void) {
        let before = pose, were = body
        change(&pose, &body, rig)
        let hands = Side.allCases.map { body.place($0.hand) }, feet = Side.allCases.map { body.place($0.foot) }
        anatomy.settle(&pose)
        body = Body(rig, pose)
        // Where a joint is at its end, the others get the hand or the foot there as far as they can.
        for side in Side.allCases {
            if simd_distance_squared(hands[side.rawValue], body.place(side.hand)) > 0.1 { Adjust.reach(side, hand: hands[side.rawValue], anatomy, &pose, &body, rig) }
            if simd_distance_squared(feet[side.rawValue], body.place(side.foot)) > 0.1 { Adjust.reach(side, foot: feet[side.rawValue], anatomy, &pose, &body, rig) }
        }
        // Close to what a joint can do there are often two ways to get somewhere. An elbow or a knee does not change over to the other one for
        // a small step of the hand or the foot.
        for side in Side.allCases {
            let elbow = simd_distance(body.place(side.foreArm), were.place(side.foreArm)), hand = 4 + simd_distance(body.place(side.hand), were.place(side.hand))
            if elbow > hand { let old = anatomy.arm(side, before); anatomy.set(side, old.adding(anatomy.arm(side, pose).away(from: old) * (hand / elbow)), &pose) }
            let knee = simd_distance(body.place(side.leg), were.place(side.leg)), foot = 6 + simd_distance(body.place(side.foot), were.place(side.foot))
            if knee > foot { let old = anatomy.leg(side, before); anatomy.set(side, old.adding(anatomy.leg(side, pose).away(from: old) * (foot / knee)), &pose) }
            if elbow > hand || knee > foot { body = Body(rig, pose) }
        }
        if !isDown { keepOutOfFloor() }
    }
    private var anatomy: Anatomy { kit.library.anatomy }
}
