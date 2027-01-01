import AppKit
import SceneKit
import simd

/// The end of a fight again, in a studio of its own: first at full speed, then slowly while the camera goes round.
///
/// What is seen depends only on the time, so the same pictures can be shown and saved.
final class ReplayStage {
    let scene = SCNScene()
    let camera = SCNNode()
    private let memory: FightMemory
    private let figures: [FighterFigure]
    private let arena: ArenaView
    private let solid: SolidStage?
    private let spray: Spray
    private let lens = SCNCamera()
    private let sun = SCNNode()
    private static let angle: CGFloat = 24

    init(_ memory: FightMemory, figures: [FighterFigure]) {
        self.memory = memory
        self.figures = figures
        solid = SolidStage(figures.map { ($0.figure, $0.rig) })
        clock = ReplayClock(memory)
        let effects = KickEffects(scene: scene)
        // What it shows for a moment to warm up would be in the picture here.
        for node in scene.rootNode.childNodes { node.isHidden = true }
        arena = ArenaView(scene: scene, scale: 1, size: CGSize(width: 840, height: 400), effects: effects, figures: figures, loadouts: memory.loadouts)
        spray = Spray(scene: scene, scale: 1)
        for figure in figures {
            figure.root.enumerateHierarchy { node, _ in node.categoryBitMask = 3 }
            scene.rootNode.addChildNode(figure.root)
        }

        scene.background.contents = Self.backdrop()
        scene.lightingEnvironment.contents = PetLighting.studio()
        scene.lightingEnvironment.intensity = 1.1
        let ground = SCNNode(geometry: SCNPlane(width: 6000, height: 6000)), material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = NSColor(srgbRed: 0.15, green: 0.16, blue: 0.2, alpha: 1)
        material.roughness.contents = NSNumber(value: 0.62)
        ground.geometry?.materials = [material]
        ground.eulerAngles.x = -.pi / 2
        ground.castsShadow = false
        // The coloured lights are only for the edges of the bodies.
        ground.categoryBitMask = 1
        scene.rootNode.addChildNode(ground)
        scene.fogColor = NSColor(srgbRed: 0.055, green: 0.06, blue: 0.08, alpha: 1)
        scene.fogStartDistance = 900
        scene.fogEndDistance = 2400

        let key = SCNLight()
        key.type = .directional
        key.intensity = 1150
        key.color = NSColor(srgbRed: 1, green: 0.95, blue: 0.88, alpha: 1)
        key.castsShadow = true
        key.shadowMode = .deferred
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowSampleCount = 24
        key.shadowRadius = 7
        key.shadowColor = NSColor.black.withAlphaComponent(0.72)
        key.automaticallyAdjustsShadowProjection = false
        key.orthographicScale = 330
        key.zNear = 1
        key.zFar = 2400
        key.shadowBias = 2
        sun.light = key
        sun.eulerAngles = SCNVector3(-1.02, 0.6, 0)
        scene.rootNode.addChildNode(sun)
        for (color, turn, strength) in [(NSColor(srgbRed: 0.5, green: 0.7, blue: 1, alpha: 1), SCNVector3(-0.4, 2.6, 0), CGFloat(900)), (NSColor(srgbRed: 1, green: 0.62, blue: 0.4, alpha: 1), SCNVector3(-0.3, -2.5, 0), 620)] {
            let rim = SCNLight(), node = SCNNode()
            rim.type = .directional
            rim.intensity = strength
            rim.color = color
            rim.categoryBitMask = 2
            node.light = rim
            node.eulerAngles = turn
            scene.rootNode.addChildNode(node)
        }

        lens.fieldOfView = Self.angle
        lens.projectionDirection = .vertical
        lens.zNear = 20
        lens.zFar = 4000
        lens.wantsHDR = true
        lens.wantsExposureAdaptation = false
        lens.bloomIntensity = 0
        lens.vignettingIntensity = 0.5
        lens.vignettingPower = 0.7
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
    }

    private static func backdrop() -> NSImage {
        let size = CGSize(width: 16, height: 512)
        return NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.055, green: 0.06, blue: 0.08, alpha: 1), NSColor(srgbRed: 0.075, green: 0.085, blue: 0.115, alpha: 1), NSColor(srgbRed: 0.16, green: 0.19, blue: 0.26, alpha: 1)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)?.draw(in: rect, angle: 90)
            return true
        }
    }

    // MARK: Time

    /// Seconds of the replay.
    static let length = ReplayClock.length

    private var lastPosition = -1000.0, lastPlayed = -1000.0
    private let clock: ReplayClock

    /// `round` goes up with every repetition, and the camera comes from the other side each time. `isTall` is for a picture that is
    /// higher than it is wide.
    func show(at time: Double, round: Int = 0, aspect: Double = 16 / 9) {
        guard memory.frames.count > 1 else { return }
        let played = clock.played(at: time), position = clock.frame(of: played), index = min(Int(position), memory.frames.count - 2), share = Float(position - Double(index))
        let a = memory.frames[index], b = memory.frames[index + 1]
        let plain = zip(a.fighters, b.fighters).map { $0.mixed(with: $1, share) }
        // In slow motion the clothes are slow as well.
        let passed = played - lastPlayed
        if (0..<0.2).contains(passed) {
            for frame in memory.frames[min(Int(lastPosition) + 1, index + 1)..<(index + 1)] { frame.bursts.forEach(spray.burst) }
            spray.update(deltaTime: Float(passed))
        } else { spray.clear() }
        (lastPosition, lastPlayed) = (position, played)
        let shown = solid?.settle(plain, things: SolidStage.held(b.arena, before: a.arena, share: share), deltaTime: (0..<0.2).contains(passed) ? Float(passed) : nil) ?? SolidStage.Scene(pictures: plain), now = shown.pictures
        for (figure, picture) in zip(figures, now) {
            figure.show(picture.pose, at: picture.place + simd_float3(0, 0, picture.depth), facing: picture.facing, yaw: picture.yaw, grips: picture.grips, pointsPerCentimetre: 1, deltaTime: (0..<0.2).contains(passed) ? Float(passed) : nil)
            figure.setWear(picture.wear)
        }
        arena.showObjects(b.arena, before: a.arena, share: share, shown: shown)

        // Looks at the blow, and a little more at whoever takes it afterwards.
        let blow = memory.frames[min(max(memory.knockout, 0), memory.frames.count - 1)].fighters
        let loser = 1 - memory.winner, fall = Float(min(max((time - ReplayClock.fall + 0.4) / 1.6, 0), 1)), eased = fall * fall * (3 - 2 * fall)
        let still = (blow[0].place + blow[1].place) / 2, falling = now[loser].place
        let middle = simd_mix(still, falling, simd_float3(repeating: eased * 0.45)), close = Float(min(max((time - 0.35) / 1.0, 0), 1))
        let progress = Float(time / Self.length), side: Float = (round % 2 == 0 ? 1 : -1) * (memory.winner == 0 ? 1 : -1)
        let angle = side * (-0.62 + 1.25 * progress), height = 118 - 22 * close - 34 * eased
        let tall = (300 - 92 * close + 40 * eased) * Float(max(16 / 9 / max(aspect, 0.4), 1) * 0.43 + 0.57), far = tall / 2 / tan(Float(Self.angle) * .pi / 360)
        camera.simdPosition = simd_float3(middle.x + sin(angle) * far, height + 24, middle.z + cos(angle) * far)
        camera.simdLook(at: simd_float3(middle.x, height - 14, middle.z), up: simd_float3(0, 1, 0), localFront: simd_float3(0, 0, -1))
        let front = sun.simdWorldFront
        sun.simdPosition = simd_float3(middle.x, 90, middle.z) - front * 1200
    }
}

/// Which moment of the fight is seen at which moment of the replay: first as fast as it was, very slowly round the blow, and then the
/// whole fall. It goes by the time that passed in the fight, which was held up for a moment when the blow landed.
nonisolated struct ReplayClock {
    /// Seconds of the replay.
    static let length = 5.9
    /// Parts of it: from which moment of the fight, seen from the blow, and how fast.
    private static let parts: [(from: Double, speed: Double)] = [(-1, 1), (-0.05, 0.125), (0.2, 0.746)]
    /// When the blow lands in the replay, and when the fall is seen at its own pace again.
    static let blow = 1.35, fall = 2.95

    /// The seconds of the fight at every sixtieth of the memory, seen from the blow.
    private let times: [Double]

    init(_ memory: FightMemory) {
        var time = 0.0, all: [Double] = []
        for frame in memory.frames {
            time += Double(frame.pace) / 60
            all.append(time)
        }
        let blow = all.indices.contains(memory.knockout) ? all[memory.knockout] : 0
        times = all.map { $0 - blow }
    }

    /// The moment of the fight for a moment of the replay, in seconds from the blow.
    func played(at time: Double) -> Double {
        var left = time
        for (n, part) in Self.parts.enumerated() {
            guard n + 1 < Self.parts.count else { return part.from + left * part.speed }
            let lasts = (Self.parts[n + 1].from - part.from) / part.speed
            if left < lasts { return part.from + left * part.speed }
            left -= lasts
        }
        return 0
    }

    /// The sixtieth of the memory that belongs to a moment of the fight.
    func frame(of played: Double) -> Double {
        guard let first = times.first, let last = times.last, played > first else { return 0 }
        guard played < last else { return Double(times.count - 1) }
        var low = 0, high = times.count - 1
        while high - low > 1 { let middle = (low + high) / 2; if times[middle] <= played { low = middle } else { high = middle } }
        return Double(low) + (played - times[low]) / max(times[high] - times[low], 1e-6)
    }

    /// When a sixtieth of the memory is shown, and how fast time passes then. Nil for what is not in the replay.
    func moment(of frame: Int) -> (time: Double, speed: Double)? {
        guard times.indices.contains(frame), times[frame] >= Self.parts[0].from else { return nil }
        var time = 0.0
        for (n, part) in Self.parts.enumerated() {
            let to = n + 1 < Self.parts.count ? Self.parts[n + 1].from : .infinity
            if times[frame] < to { time += (times[frame] - part.from) / part.speed; return time < Self.length ? (time, part.speed) : nil }
            time += (to - part.from) / part.speed
        }
        return nil
    }
}
