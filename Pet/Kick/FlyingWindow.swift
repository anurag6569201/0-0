import AppKit
import SceneKit
import simd

/// Follows a kicked window until it is out of the way: it breaks, crashes to the floor, lies there for a while,
/// and then drops into the Dock as an ordinary minimized window.
///
/// macOS cannot tilt another app's window, so a picture of the window does all of this while the real one waits
/// out of sight, unharmed.
final class FlyingWindow {
    private enum Phase { case standing, falling, resting, leaving, done }

    let window: KickableWindow
    /// Where the window was, in the pet's world.
    let frame: CGRect
    var id: Int { window.id }
    private let screen: CGRect
    private let scale: CGFloat
    private let scene: SCNScene
    private let effects: KickEffects
    private var body: WindowTumble
    private let pane: GlassPane
    private var node: SCNNode?
    private var shadow: SCNNode?
    private var phase: Phase = .standing
    private var elapsed: CGFloat = 0
    private var stillFor: CGFloat = 0
    private var crashes = 0
    /// How far the pane leans towards or away from the viewer (dx) and to the side (dy), in radians.
    private var tilt = CGVector.zero
    private var tiltSpeed = CGVector.zero
    /// Which way loose glass flies.
    private var burst: (from: CGPoint, velocity: CGVector, spread: CGFloat) = (.zero, .zero, 0)
    /// How long the wreck stays on the floor.
    static let wreckTime: CGFloat = 8
    private var leavingFrom: (center: CGPoint, angle: CGFloat) = (.zero, 0)

    init(window: KickableWindow, frame: CGRect, scene: SCNScene, scale: CGFloat, screen: CGRect, effects: KickEffects) {
        self.window = window
        self.frame = frame
        self.scene = scene
        self.scale = scale
        self.screen = screen
        self.effects = effects
        body = WindowTumble(frame: frame, screen: screen)
        pane = GlassPane(window.picture, size: frame.size)
    }

    #if DEBUG
    var pose: (center: CGPoint, angle: CGFloat) { (body.center, body.angle) }
    #endif

    /// True until it has come to rest on the floor.
    var isMoving: Bool { phase == .falling }
    var center: CGPoint { body.center }
    private var gravity: CGFloat { KickPlan.gravity(scale: scale) }
    private var diagonal: CGFloat { hypot(frame.width, frame.height) }

    /// Call as soon as it is known where the foot will land, so the damage is ready in time.
    func expectKick(at contact: CGPoint) {
        pane.crack(Fracture.Impact(
            point: CGPoint(x: contact.x - frame.midX, y: contact.y - frame.midY), hole: 15 * scale, reach: max(diagonal * 0.8, 260)
        ))
    }

    /// Swaps the real window for its picture, broken where the foot landed, and knocks it away.
    func kick(at contact: CGPoint, direction: CGFloat) {
        phase = .falling
        elapsed = 0
        let speed = WindowTumble.kickSpeed(for: frame.size, scale: scale)
        body.push(at: contact, velocityChange: CGVector(dx: direction * speed, dy: speed * 0.12))
        // The side that is hit gives way, away from the viewer.
        tiltSpeed = CGVector(dx: -(contact.y - frame.midY) / frame.height * 3.2, dy: -direction * 2.7)
        swapIn()
        burst = (contact, CGVector(dx: direction * speed * 0.75, dy: 60 * scale), 190 * scale)
        spill(pane.showNewDamage())
        effects.debris.splinters(
            at: contact, owner: id, count: 34, velocity: CGVector(dx: direction * speed * 0.5, dy: 80 * scale), spread: 260 * scale, gravity: gravity
        )
    }

    /// Both feet come down on the top edge. It gives way and the whole window goes down.
    func expectStomp(at contact: CGPoint) {
        pane.crack(Fracture.Impact(
            point: CGPoint(x: contact.x - frame.midX, y: contact.y - frame.midY), hole: 27 * scale, reach: max(diagonal, 300)
        ))
    }

    func stomp(at contact: CGPoint, speed: CGFloat) {
        phase = .falling
        elapsed = 0
        body.push(at: contact, velocityChange: CGVector(dx: 0, dy: -speed))
        tiltSpeed = CGVector(dx: -2.4, dy: (contact.x - frame.midX) / frame.width * 2.5)
        swapIn()
        burst = (contact, CGVector(dx: 0, dy: -speed * 0.4), 260 * scale)
        spill(pane.showNewDamage())
        effects.debris.splinters(at: contact, owner: id, count: 48, velocity: CGVector(dx: 0, dy: 60 * scale), spread: 300 * scale, gravity: gravity)
        // The blow goes right through and shakes loose what hardly holds.
        pane.shake(at: CGPoint(x: contact.x - frame.midX, y: contact.y - frame.midY), reach: diagonal, force: 0.6)
    }

    private func swapIn() {
        guard node == nil, let (picture, shadow) = pane.finished else { return }
        picture.position = SCNVector3(frame.midX, frame.midY, PetLighting.windowDepth)
        scene.rootNode.addChildNode(shadow)
        scene.rootNode.addChildNode(picture)
        node = picture
        self.shadow = shadow
        placeShadow()
        window.hide()
    }

    private func removePicture() {
        node?.removeFromParentNode()
        shadow?.removeFromParentNode()
        node = nil
        shadow = nil
    }

    /// The shadow follows the pane, a little to the side and below.
    private func placeShadow() {
        guard let node, let shadow else { return }
        let shift = PetLighting.shadowShift(depth: PetLighting.windowDepth)
        shadow.position = SCNVector3(node.position.x + shift.dx, node.position.y + shift.dy, PetLighting.wallDepth)
        shadow.eulerAngles.z = node.eulerAngles.z
        shadow.scale = node.scale
        shadow.opacity = node.opacity
    }

    /// Lets go of glass that has come loose. It keeps the speed the window had where it broke off.
    private func spill(_ damage: GlassPane.Damage?) {
        guard let damage else { return }
        body.outline = damage.outline
        let c = cos(body.angle), s = sin(body.angle)
        for piece in damage.loose {
            let arm = CGPoint(x: piece.center.x * c - piece.center.y * s, y: piece.center.x * s + piece.center.y * c)
            let position = CGPoint(x: body.center.x + arm.x, y: body.center.y + arm.y)
            let away = CGPoint(x: position.x - burst.from.x, y: position.y - burst.from.y), distance = max(hypot(away.x, away.y), 1)
            // What is hit flies off. What only lost its hold just drops.
            let near = exp(-distance / (40 * scale)), push = burst.spread * near * .random(in: 0.4...1.1)
            effects.debris.add(
                piece, owner: id, position: position,
                velocity: CGVector(
                    dx: body.velocity.dx - body.spin * arm.y + burst.velocity.dx * near * .random(in: 0.4...1.2) + away.x / distance * push,
                    dy: body.velocity.dy + body.spin * arm.x + burst.velocity.dy * near + away.y / distance * push
                ),
                angle: body.angle,
                spin: simd_float3(.random(in: -5...5), .random(in: -5...5), Float(body.spin)) * Float(0.35 + near), gravity: gravity
            )
        }
    }

    /// Tilts the window under the weight on the rope. `strain` runs from 0 to 1.
    func strain(_ strain: CGFloat, direction: CGFloat) {
        // It hangs on by the far upper corner, so the side with the rope sinks.
        let corner = CGPoint(x: direction > 0 ? frame.maxX : frame.minX, y: frame.maxY)
        let angle = direction * 0.085 * strain
        func turned(_ point: CGPoint) -> CGPoint {
            let x = point.x - corner.x, y = point.y - corner.y
            return CGPoint(x: corner.x + x * cos(angle) - y * sin(angle), y: corner.y + x * sin(angle) + y * cos(angle))
        }
        body.center = turned(CGPoint(x: frame.midX, y: frame.midY))
        body.angle = angle
        tilt = CGVector(dx: 0.1 * strain, dy: 0)
        show()
        // It holds, but not without losing some glass.
        spill(pane.showNewDamage())
    }

    /// Another heave opens the crack around the hook a little further.
    func weaken(at hook: CGPoint, by amount: CGFloat) {
        burst = (hook, CGVector(dx: 0, dy: -30 * scale), 40 * scale)
        pane.shake(at: CGPoint(x: hook.x - frame.midX, y: hook.y - frame.midY), reach: 90 * scale, force: amount)
    }

    /// The window comes loose and falls towards whoever is pulling.
    func tearLoose(at hook: CGPoint, towards hand: CGPoint) {
        phase = .falling
        elapsed = 0
        let dx = hand.x - hook.x, dy = hand.y - hook.y, distance = max(hypot(dx, dy), 1)
        let speed = WindowTumble.kickSpeed(for: frame.size, scale: scale) * 0.32
        body.push(at: hook, velocityChange: CGVector(dx: dx / distance * speed, dy: dy / distance * speed))
        tiltSpeed.dx += 1.2
        burst = (hook, CGVector(dx: dx / distance * speed, dy: dy / distance * speed), 80 * scale)
        spill(pane.showNewDamage())
        effects.debris.splinters(at: hook, owner: id, count: 10, velocity: burst.velocity, spread: 110 * scale, gravity: gravity)
    }

    /// The hook bites into the glass and gives the window a jolt.
    func catchHook(at hook: CGPoint) {
        swapIn()
        burst = (hook, CGVector(dx: 0, dy: -40 * scale), 60 * scale)
        spill(pane.showNewDamage())
        effects.debris.splinters(at: hook, owner: id, count: 12, velocity: CGVector(dx: 0, dy: -30 * scale), spread: 120 * scale, gravity: gravity)
    }

    /// Where a point of the window is now that the window has moved.
    func moved(_ point: CGPoint) -> CGPoint {
        let x = point.x - frame.midX, y = point.y - frame.midY, c = cos(body.angle), s = sin(body.angle)
        return CGPoint(x: body.center.x + x * c - y * s, y: body.center.y + x * s + y * c)
    }

    /// True once it is on its way to the Dock.
    var isLeaving: Bool { phase == .leaving || phase == .done }

    /// Call as soon as it is known where the hook will land.
    func expectHook(at hook: CGPoint) {
        pane.crack(Fracture.Impact(point: CGPoint(x: hook.x - frame.midX, y: hook.y - frame.midY), hole: 6 * scale, reach: 80 * scale))
    }

    /// Advances the fall. Returns true once the window is in the Dock.
    func update(deltaTime: CGFloat) -> Bool {
        elapsed += deltaTime
        switch phase {
        case .standing:
            return false
        case .falling:
            for hit in body.fly(gravity: gravity, deltaTime: deltaTime) {
                if hit.isFloor, hit.speed > 160 { effects.dust(at: hit.point, strength: min(hit.speed / 1000, 1)) }
                if hit.speed > 300 { crash(hit) }
            }
            swing(deltaTime: deltaTime)
            stillFor = body.isResting ? stillFor + deltaTime : 0
            show()
            spill(pane.showNewDamage())
            if body.hasLeft(minX: screen.minX, maxX: screen.maxX) {
                leave(isOutOfSight: true)
            } else if stillFor > 0.3 || elapsed > 7 {
                phase = .resting
                elapsed = 0
            }
        case .resting:
            swing(deltaTime: deltaTime)
            show()
            spill(pane.showNewDamage())
            if elapsed > Self.wreckTime { leave(isOutOfSight: false) }
        case .leaving:
            let t = min(elapsed / 0.5, 1)
            leaveStep(t)
            if t >= 1 {
                removePicture()
                phase = .done
            }
        case .done:
            return true
        }
        return false
    }

    /// Swings in depth like a loose board, and ends up leaning back against the desktop.
    private func swing(deltaTime: CGFloat) {
        let isDown = stillFor > 0 || phase == .resting
        let rest: CGFloat = isDown ? -0.09 : 0, pull: CGFloat = isDown ? 60 : 26, drag: CGFloat = isDown ? 11 : 1.6
        tiltSpeed.dx += ((rest - tilt.dx) * pull - tiltSpeed.dx * drag) * deltaTime
        tiltSpeed.dy += (-tilt.dy * pull - tiltSpeed.dy * drag) * deltaTime
        tilt.dx = min(max(tilt.dx + tiltSpeed.dx * deltaTime, -0.55), 0.55)
        tilt.dy = min(max(tilt.dy + tiltSpeed.dy * deltaTime, -0.55), 0.55)
    }

    /// A hard landing breaks the window some more, right where it hit.
    private func crash(_ hit: WindowTumble.Hit) {
        let x = hit.point.x - body.center.x, y = hit.point.y - body.center.y, c = cos(-body.angle), s = sin(-body.angle)
        let local = CGPoint(x: x * c - y * s, y: x * s + y * c)
        let force = min(hit.speed / 900, 1.3)
        KickSounds.shared.crash(force: force)
        // The jolt goes through the whole pane.
        tiltSpeed.dx += .random(in: 0.8...1.8) * force * (Bool.random() ? 1 : -1)
        tiltSpeed.dy += .random(in: 0.5...1.4) * force * (Bool.random() ? 1 : -1)
        burst = (hit.point, CGVector(dx: body.velocity.dx * 0.2, dy: 90 * scale * force), 150 * scale * force)
        effects.debris.splinters(
            at: hit.point, owner: id, count: Int(8 + 16 * force), velocity: CGVector(dx: body.velocity.dx * 0.3, dy: 110 * scale * force),
            spread: 170 * scale * force, gravity: gravity
        )
        pane.shake(at: local, reach: diagonal * 0.9, force: 0.42 * force)
        guard crashes < 4 else { return }
        crashes += 1
        pane.crack(Fracture.Impact(point: local, hole: (9 + 12 * force) * scale, reach: (70 + 60 * force) * scale))
    }

    private func leave(isOutOfSight: Bool) {
        elapsed = 0
        leavingFrom = (body.center, body.angle)
        window.sendToDock()
        effects.debris.clear(owner: id)
        if node == nil || isOutOfSight {
            removePicture()
            phase = .done
        } else {
            phase = .leaving
        }
    }

    /// Straightens up and shrinks into the Dock along a curve.
    private func leaveStep(_ t: CGFloat) {
        guard let node else { return }
        let eased = t * t * (3 - 2 * t)
        let primaryHeight = frame.maxY + window.frame.minY
        let dock = CGPoint(x: window.dockSpot.x - window.frame.minX + frame.minX, y: primaryHeight - window.dockSpot.y)
        let upright = (leavingFrom.angle / (2 * .pi)).rounded() * 2 * .pi
        node.position.x = leavingFrom.center.x + (dock.x - leavingFrom.center.x) * eased
        node.position.y = leavingFrom.center.y + (dock.y - leavingFrom.center.y) * t * t
        node.eulerAngles.z = leavingFrom.angle + (upright - leavingFrom.angle) * eased
        let size = 1 + (52 / max(frame.width, frame.height) - 1) * eased
        node.scale = SCNVector3(size, size, 1)
        node.opacity = min(1, (1 - t) / 0.2)
        placeShadow()
    }

    private func show() {
        guard let node else { return }
        // Leaning makes the pane look shorter. Keep its lowest corner on the floor all the same.
        let c = cos(body.angle), s = sin(body.angle)
        let seen = body.outline.map { corner -> CGFloat in
            let point = Glass.seen(corner, tilt: tilt)
            return point.x * s + point.y * c
        }
        let lowest = body.corners.map(\.y).min() ?? 0, gap = body.center.y + (seen.min() ?? 0) - lowest
        node.position.x = body.center.x
        node.position.y = body.center.y - gap * max(0, 1 - (lowest - screen.minY) / 80)
        node.eulerAngles.z = body.angle
        placeShadow()
        pane.lean(tilt)
    }

    /// Puts the real window straight back, unless it is already on its way to the Dock.
    func cancel() {
        guard phase == .falling || phase == .resting || (phase == .standing && node != nil) else { return }
        phase = .done
        removePicture()
        effects.debris.clear(owner: id)
        window.restore()
    }
}
