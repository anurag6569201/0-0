// Checks the kick planning, the running, the breaking glass and the window physics without the app:
//   swiftc -O Pet/Body/Gait.swift Pet/Kick/{KickPlan,PullPlan,Fracture,WindowTumble,RopeChain}.swift Tests/KickCheck.swift -o /tmp/kick-check && /tmp/kick-check
import CoreGraphics
import Foundation

@main
struct KickCheck {
    static var failures = 0
    static func check(_ ok: Bool, _ message: String) {
        print((ok ? "ok   " : "FAIL ") + message)
        if !ok { failures += 1 }
    }

    static func main() {
        let scale: CGFloat = 1.75, gravity = KickPlan.gravity(scale: 1.75)
        let arena = KickPlan.Arena(minX: 0, maxX: 1470)
        var miss: CGFloat = 0, offScreen = 0, offWindow = 0, badClip = 0, badPull = 0, under = 0, rise: CGFloat = 0, fastest: CGFloat = 0
        var heaviest: CGFloat = 0, behind = 0
        var grounded = 0, jumps = 0, tooHigh = 0, wrongTooHigh = 0, smallLow = 0
        for w in stride(from: CGFloat(200), through: 1470, by: 127) {
            for h in stride(from: CGFloat(150), through: 920, by: 70) {
                for x in stride(from: CGFloat(0), through: 1470 - w, by: 90) {
                    for y in stride(from: CGFloat(0), through: 930 - h, by: 45) {
                        for (variation, petX) in [CGFloat(80), 700, 1390].enumerated() {
                            let window = CGRect(x: x, y: y, width: w, height: h)
                            guard let plan = KickPlan.make(window: window, pet: CGPoint(x: petX, y: 0), isOnFloor: true, arena: arena, scale: scale, variation: variation + Int(x / 90)) else {
                                tooHigh += 1
                                if y + 6 <= (130 + 48) * scale { wrongTooHigh += 1 }
                                let pull = PullPlan.make(window: window, petX: petX, arena: arena, scale: scale)
                                if !window.contains(pull.hook) || pull.standX < 59 || pull.standX > 1411 { badPull += 1 }
                                if pull.standX > x - 20, pull.standX < x + w + 20 { under += 1; if x > 351 || x + w < 1119 { badPull += 1 } }
                                continue
                            }
                            if plan.style == .planted { grounded += 1 } else { jumps += 1 }
                            for x in stride(from: CGFloat(30), through: 1440, by: 47) {
                                guard let other = KickPlan.make(window: window, pet: CGPoint(x: x, y: 0), isOnFloor: true, arena: arena, scale: scale, variation: variation) else { continue }
                                if other.runUpStart == nil, (other.launch.x - x) * other.direction < -0.01 { behind += 1 }
                            }
                            let end = plan.position(at: plan.timeToContact, scale: scale)
                            miss = max(miss, hypot(end.x - plan.arrival.x, end.y - plan.arrival.y))
                            if !window.insetBy(dx: -1, dy: -1).contains(plan.contact) { offWindow += 1 }
                            if plan.arrival.x < 0 || plan.arrival.x > 1470 || plan.launch.x < 59 || plan.launch.x > 1411 { offScreen += 1 }
                            if abs(plan.clipTime(at: plan.timeToContact) - plan.clip.contactTime) > 1e-6 { badClip += 1 }
                            rise = max(rise, plan.hipRise(scale: scale))
                            var reached = plan.clip.soleHeight * scale
                            if case .flying(let jump) = plan.style {
                                reached += (jump.hips(at: plan.timeToContact) - KickJump.hipsAtContact) * scale
                                // Gravity must be real gravity, and nothing may jump from one frame to the next.
                                for time in stride(from: CGFloat(0), to: jump.landing, by: 1 / 60) {
                                    let a = jump.hips(at: time), b = jump.hips(at: time + 1 / 60), c = jump.hips(at: time + 2 / 60)
                                    if time > KickJump.takeOff, time + 2 / 60 < jump.landing { heaviest = max(heaviest, abs((c - 2 * b + a) * 3600 + 981)) }
                                    if plan.clipTime(at: time + 1 / 60) <= plan.clipTime(at: time) { badClip += 1 }
                                }
                                if abs(jump.hips(at: jump.landing) - KickJump.hipsAtTouchdown) > 0.01 { badClip += 1 }
                            }
                            fastest = max(fastest, plan.approachSpeed)
                            // The foot can only be lower than the window's edge for tiny windows on the floor.
                            if abs(reached - plan.contact.y) > 1 {
                                if window.maxY < 215 { smallLow += 1 } else { badClip += 1 }
                            }
                        }
                    }
                }
            }
        }
        check(miss < 0.01, "every kick ends exactly where the foot must be (\(grounded) on the ground, \(jumps) jumping)")
        check(offWindow == 0 && offScreen == 0 && badClip == 0, "contact is on the window, the pet stays on screen, the leg is out in time (\(offWindow), \(offScreen), \(badClip))")
        check(behind == 0, "wherever the pet stands, it can start without having to go backwards (\(behind))")
        check(rise <= 90.6, "hips never rise more than 0.9 m (highest \(rise.rounded()) cm)")
        check(heaviest < 1, "in the air only gravity acts on the body (off by \(heaviest) cm/s² at most)")
        check(fastest <= 240 * scale, "no jump is faster than a run (\((fastest / scale / 100 * 10).rounded() / 10) m/s)")
        check(tooHigh > 0 && wrongTooHigh == 0, "only windows out of human reach are refused (\(tooHigh))")

        check(badPull == 0, "those are pulled down from beside them, never from underneath if there is room (\(badPull), \(under) too wide for that)")

        checkRunning()
        checkFalls()
        checkGlass()
        checkRope(scale: scale)

        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        var grew: CGFloat = 0, sank: CGFloat = 0, notFlat = 0, notStill = 0, leaning = 0, escaped = 0, count = 0, slowest: CGFloat = 0
        for (w, h) in [(520.0, 440.0), (900, 600), (300, 700), (1300, 800), (240, 160)] {
            for x in stride(from: 0.0, through: 1470 - w, by: 190) {
                for y in stride(from: 0.0, through: max(0, 930 - h), by: 155) {
                    for direction in [CGFloat(1), -1] {
                        count += 1
                        let frame = CGRect(x: x, y: y, width: w, height: h)
                        var slab = WindowTumble(frame: frame, screen: screen)
                        let speed = WindowTumble.kickSpeed(for: frame.size, scale: scale)
                        let point = CGPoint(x: direction > 0 ? frame.minX : frame.maxX, y: min(frame.maxY, max(frame.minY + 30, 210)))
                        slab.push(at: point, velocityChange: CGVector(dx: direction * speed, dy: speed * 0.12))
                        var energy = slab.energyPerMass + gravity * slab.center.y, time: CGFloat = 0, still: CGFloat = 0
                        while time < 8, still < 0.7, !slab.hasLeft(minX: 0, maxX: 1470) {
                            _ = slab.fly(gravity: gravity, deltaTime: 1 / 60)
                            time += 1 / 60
                            still = slab.isResting ? still + 1 / 60 : 0
                            let now = slab.energyPerMass + gravity * slab.center.y
                            grew = max(grew, now - energy); energy = now
                            sank = min(sank, slab.corners.map(\.y).min()!)
                        }
                        if slab.hasLeft(minX: 0, maxX: 1470) { if w * w + h * h < 1176 * 1176 { escaped += 1 }; continue }
                        slowest = max(slowest, time)
                        if still < 0.7 { notStill += 1 } else if abs(sin(2 * slab.angle)) > 0.05 {
                            let xs = slab.corners.map(\.x)
                            if xs.min()! < 1.5 || xs.max()! > 1468.5 { leaning += 1 } else { notFlat += 1; print("     not flat: \(Int(w))x\(Int(h)) angle \(slab.angle) energy \(slab.energyPerMass) low corners \(slab.corners.map { Int($0.y) }) x \(slab.corners.map { Int($0.x) }) after \(time)s") }
                        }
                    }
                }
            }
        }
        check(grew < 6000 && sank > -1.5, "\(count) kicked windows never gain energy or sink into the floor (\(Int(grew)), \(sank))")
        check(escaped == 0, "windows that fit stay on screen")
        check(notStill == 0, "all of them come to rest, the slowest in \(slowest)s (\(notStill) did not)")
        check(notFlat == 0, "they end up flat on the floor, or leaning on a side of the screen (\(leaning))")
        if failures > 0 { print("\(failures) failed"); exit(1) }
        print("all passed")
    }

    static func checkFalls() {
        let scale: CGFloat = 1.75
        let height: CGFloat = 800
        let duration = BodyPhysics.fallTime(height: height, scale: scale)
        let recoveredHeight = BodyPhysics.gravity * scale * duration * duration / 2
        check(abs(recoveredHeight - height) < 0.001, "drop time reaches the floor under shared gravity")

        var travelled: CGFloat = 0, speed: CGFloat = 0
        for _ in 0..<60 {
            let step = BodyPhysics.fallStep(speed: speed, deltaTime: 1 / 60, scale: scale, terminalSpeed: 2000 * scale)
            travelled += step.distance
            speed = step.speed
        }
        check(abs(travelled - BodyPhysics.gravity * scale / 2) < 0.001, "frame by frame falls match the ballistic trajectory")
        let terminal = BodyPhysics.fallStep(speed: 1999, deltaTime: 1, scale: 1, terminalSpeed: 2000)
        check(terminal.speed == 2000 && terminal.distance < 2000, "terminal speed is reached without a position jump")
        let leap = BodyPhysics.fallStep(speed: -400, deltaTime: 1 / 60, scale: 1, terminalSpeed: 2000)
        check(leap.distance < 0 && leap.speed > -400, "an upward leap rises until gravity reverses it")
    }

    /// Runs every distance, for a kick and for following the cursor, and checks the steps against what people do.
    static func checkRunning() {
        let dt: CGFloat = 1 / 60
        var worst: CGFloat = 0, slide: CGFloat = 0, push: CGFloat = 0, brake: CGFloat = 0, floaty: CGFloat = 1, switches = 0
        var quickest: CGFloat = 0, slowest: CGFloat = 99, longest: CGFloat = 0, jump: CGFloat = 0
        func travel(_ distance: CGFloat, pace: Pace, top: CGFloat, end: CGFloat, goal: CGFloat?) {
            var left = distance, speed: CGFloat = 0, gait: Gait?, stride: CGFloat = 0, changes = 0
            while left > speed * dt || speed == 0 {
                let next = pace.speed(after: dt, from: speed, top: top, distance: left, endSpeed: end)
                push = max(push, (next - speed) / dt / 981)
                brake = max(brake, (speed - next) / dt / 981)
                speed = next
                let now = pace.gait(at: speed, now: gait)
                if let gait, gait != now {
                    changes += 1
                    // Steps may not suddenly get longer or shorter when walking turns into jogging.
                    let before = speed * gait.cycle / gait.tempo(at: speed) / 2, after = speed * now.cycle / now.tempo(at: speed) / 2
                    jump = max(jump, abs(after - before))
                }
                let coming = pace.strides(distance: left, from: speed, top: top, endSpeed: end, gait: gait)
                if gait == nil { stride = goal.map { Footwork.start(goal: $0, coming: coming) } ?? Footwork.rightFootFirst }
                gait = now
                let hurry = goal.map { Footwork.correction(stride: stride, goal: $0, coming: coming) } ?? 1, tempo = now.tempo(at: speed)
                slide = max(slide, abs(now.clipSpeed * tempo * now.stepLength(at: speed) - speed))
                if speed > 150 {
                    quickest = max(quickest, 2 * tempo / now.cycle)
                    slowest = min(slowest, 2 * tempo / now.cycle)
                    longest = max(longest, speed * now.cycle / tempo / 2)
                    if now != .walk { floaty = min(floaty, tempo * tempo) }
                }
                stride += tempo * hurry / now.cycle * dt
                left -= speed * dt
            }
            if let goal { worst = max(worst, abs(Footwork.difference(stride, goal))) }
            switches = max(switches, changes)
        }
        for distance in stride(from: CGFloat(110), through: 800, by: 7) {
            for clip in [KickClip.push, .front, .roundhouse, .flying] { travel(distance, pace: .eager, top: 520, end: clip.entrySpeed, goal: clip.stride) }
            for top in [CGFloat(148), 330, 523] { travel(distance, pace: .relaxed, top: top, end: 40, goal: nil) }
        }
        check(worst < 0.09, "every run-up ends on the right foot (off by \(Int(worst * 100)) % of a stride at most)")
        check(slide < 0.01, "the length of the steps always matches the speed")
        check(push < 0.5 && brake < 0.5, "nobody speeds up or brakes harder than people do (\((push * 100).rounded() / 100) g and \((brake * 100).rounded() / 100) g)")
        check(slowest > 1.9 && quickest < 3.6 && longest < 190, "\((slowest * 10).rounded() / 10) to \((quickest * 10).rounded() / 10) steps per second, \(Int(longest)) cm at most, like people")
        check(floaty > 0.9, "runners fall as fast as gravity makes them (\(Int(floaty * 100)) % at least)")
        check(switches <= 4 && jump < 35, "walking, jogging and running follow each other smoothly (\(switches) changes at most, \(Int(jump)) cm)")
    }

    /// Throws a hook at windows all over the screen, then lets the rope hang, pulls it tight and drops it.
    static func checkRope(scale: CGFloat) {
        let gravity = KickPlan.gravity(scale: scale)
        var miss: CGFloat = 0, fastest: CGFloat = 0, falling = 0, stretched: CGFloat = 1, sunk: CGFloat = 0, bent: CGFloat = 0, stiff = 0, restless: CGFloat = 0
        for x in stride(from: CGFloat(300), through: 700, by: 80) {
            for y in stride(from: CGFloat(380), through: 880, by: 100) {
                let hand = CGPoint(x: 0, y: 230), target = CGPoint(x: x, y: y), flight = Throw(from: hand, to: target, gravity: gravity)
                let end = flight.position(at: flight.duration)
                miss = max(miss, hypot(end.x - target.x, end.y - target.y))
                fastest = max(fastest, hypot(flight.velocity.dx, flight.velocity.dy) / scale / 100)
                if flight.velocity.dy - gravity * flight.duration < 0 { falling += 1 }

                let distance = hypot(x, y - 230)
                var rope = RopeChain(from: hand, to: target, length: distance * 1.15)
                func length() -> CGFloat { zip(rope.points, rope.points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }
                for _ in 0..<120 { rope.update(start: hand, end: target, gravity: gravity, floor: 2, deltaTime: 1 / 60) }
                stretched = max(stretched, length() / rope.length)
                let line = rope.points[12].y - (hand.y + target.y) / 2
                if line > -8 { stiff += 1 }
                rope.length = distance * 0.997
                for _ in 0..<60 { rope.update(start: hand, end: target, gravity: gravity, floor: 2, deltaTime: 1 / 60) }
                for (index, point) in rope.points.enumerated() {
                    let t = CGFloat(index) / 24, off = abs((point.x - x * t) * (y - 230) - (point.y - 230 - (y - 230) * t) * x) / distance
                    bent = max(bent, off / distance)
                }
                for _ in 0..<240 { rope.update(start: nil, end: CGPoint(x: x, y: 40), gravity: gravity, floor: 2, deltaTime: 1 / 60) }
                let before = rope.points
                rope.update(start: nil, end: CGPoint(x: x, y: 40), gravity: gravity, floor: 2, deltaTime: 1 / 60)
                restless = max(restless, zip(before, rope.points).map { hypot($1.x - $0.x, $1.y - $0.y) }.max() ?? 0)
                sunk = min(sunk, (rope.points.map(\.y).min() ?? 2) - 2)
            }
        }
        check(miss < 0.01 && falling == 0, "the hook lands on its mark while it still rises (thrown at up to \((fastest * 10).rounded() / 10) m/s)")
        check(fastest < 12, "nobody has to throw harder than a person can")
        check(stretched < 1.03 && stiff == 0 && bent < 0.06, "a slack rope sags (\(stiff) did not), a tight one is nearly straight (\((bent * 1000).rounded() / 10) % off) and does not stretch (\(((stretched - 1) * 1000).rounded() / 10) %)")
        check(sunk > -0.01 && restless < 0.6, "a dropped rope comes to rest on the floor (still moving \((restless * 100).rounded() / 100) points per frame)")
    }

    /// Breaks random windows several times. Glass may fall out, but none may vanish, overlap or float.
    static func checkGlass() {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
        }
        var dice = Dice(state: 7), lost: CGFloat = 0, dented = 0, outside = 0, most = 0, slowest = 0.0, noHole = 0, empty: CGFloat = 1
        for round in 0..<220 {
            let size = CGSize(width: .random(in: 200...1400, using: &dice), height: .random(in: 150...880, using: &dice))
            var pieces = [Fracture.pane(size: size)], fallen: CGFloat = 0
            let whole = size.width * size.height
            for hit in 0..<4 {
                let point = CGPoint(
                    x: (round % 2 == 0 ? -0.5 : 0.5) * size.width * (hit == 0 ? 1 : .random(in: 0.2...1, using: &dice)),
                    y: .random(in: -0.5...0.5, using: &dice) * size.height
                )
                let began = Date(), diagonal = hypot(size.width, size.height)
                let impact = hit == 0 ? Fracture.Impact(point: point, hole: 26, reach: max(diagonal * 0.8, 260))
                    : Fracture.Impact(point: point, hole: 30, reach: 190)
                let (left, loose) = Fracture.shatter(pieces, by: impact, using: &dice)
                slowest = max(slowest, Date().timeIntervalSince(began))
                if hit == 0, loose.isEmpty { noHole += 1 }
                fallen += loose.reduce(0) { $0 + $1.area }
                pieces = left
                most = max(most, left.count)
                let hull = Fracture.hull(of: left)
                for piece in left + loose {
                    let corners = piece.outline, count = corners.count
                    for index in 0..<count {
                        let a = corners[index], b = corners[(index + 1) % count], c = corners[(index + 2) % count]
                        if (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x) < -0.5 { dented += 1 }
                        if abs(a.x) > size.width / 2 + 0.01 || abs(a.y) > size.height / 2 + 0.01 { outside += 1 }
                    }
                }
                let hullPiece = GlassPiece(outline: hull)
                if left.contains(where: { piece in piece.outline.contains { !hullPiece.contains($0, tolerance: 0.5) } }) { outside += 1 }
            }
            let remaining = pieces.reduce(0) { $0 + $1.area }
            lost = max(lost, abs(whole - remaining - fallen) / whole)
            empty = min(empty, remaining / whole)
        }
        check(lost < 0.012, "no glass vanishes or overlaps (\((lost * 1000).rounded() / 10) % at most, all of it splinters)")
        check(dented == 0 && outside == 0 && noHole == 0, "every piece is convex and inside the window, and a kick always leaves a hole (\(dented), \(outside), \(noHole))")
        check(empty > 0.3, "a window is never gone completely (\(Int(empty * 100)) % left at least)")
        check(most < 260 && slowest < 0.15, "at most \(most) pieces, worked out in \(Int(slowest * 1000)) ms")
    }
}
