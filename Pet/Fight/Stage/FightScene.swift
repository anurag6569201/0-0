import SceneKit
import simd

/// What one fighter looks like at one moment, ready to be drawn.
nonisolated struct FighterPicture: Sendable {
    var pose: Pose
    var place: simd_float3
    /// How much nearer to the viewer it is drawn than it stands, see `Fighter.depth`.
    var depth: Float
    var facing: Float
    var yaw: Float
    var grips: (left: Float, right: Float)
    /// How battered the clothes are.
    var wear: Float
    /// Falling, or on the floor.
    var isDown: Bool
    /// Hit hard enough not to hold the arms and legs any more.
    var isLimp: Bool
    /// What is on its way to hit, and how far it has come.
    var strike: (limb: Blow.Limb, share: Float, isOut: Bool)?

    /// `shift` is how far the desktop has moved out of the picture.
    init(_ fighter: Fighter, shift: Float = 0) {
        pose = fighter.pose
        place = fighter.onScreen(fighter.root) - simd_float3(shift, 0, 0)
        depth = fighter.depth
        facing = fighter.facing
        yaw = fighter.yaw
        grips = fighter.grips
        wear = 1 - fighter.health / 100
        isDown = fighter.isDown
        isLimp = fighter.isReeling || fighter.isDown
        strike = fighter.strike
    }

    func mixed(with next: FighterPicture, _ share: Float) -> FighterPicture {
        var result = next
        result.pose = pose.mixed(with: next.pose, share)
        result.place = simd_mix(place, next.place, simd_float3(repeating: share))
        result.depth = depth + (next.depth - depth) * share
        result.yaw = yaw + Ease.wrap(next.yaw - yaw) * share
        if let strike, let then = next.strike, strike.limb == then.limb { result.strike?.share = strike.share + (then.share - strike.share) * share }
        return result
    }
}

/// The stage: two bodies, light, dust, and a camera that sees exactly what the screen shows.
final class FightScene {
    let scene = SCNScene()
    let camera = SCNNode()
    /// Points per centimetre.
    let scale: Float
    let size: CGSize
    let lighting: FightLighting
    let effects: KickEffects
    let spray: Spray
    private let figures: [FighterFigure]
    private let solid: SolidStage?
    let arena: ArenaView
    let edge: EdgeView
    /// How far the camera is from the desktop, in points. Far enough for bodies to keep their shape, near enough for a step
    /// towards the viewer to be seen.
    private static let distance: CGFloat = 3000
    /// The soles are this far above the lower edge of the screen.
    static let floor: CGFloat = 5
    private static var hasShownSamples = false

    init(_ figures: [FighterFigure], loadouts: [Fighter.Loadout], size: CGSize, scale: Float) {
        self.figures = figures
        solid = SolidStage(figures.map { ($0.figure, $0.rig) })
        self.size = size
        self.scale = scale
        lighting = FightLighting(scene: scene, scale: CGFloat(scale))
        // The first stage is the one that fades in, so nobody sees the samples there.
        effects = KickEffects(scene: scene, showsSamples: !Self.hasShownSamples)
        Self.hasShownSamples = true
        spray = Spray(scene: scene, scale: scale)
        arena = ArenaView(scene: scene, scale: scale, size: size, effects: effects, figures: figures, loadouts: loadouts)
        edge = EdgeView(scene: scene, scale: scale, size: size)
        arena.warmUp(with: edge.samples)
        let lens = SCNCamera()
        lens.projectionDirection = .vertical
        lens.fieldOfView = 2 * atan(size.height / 2 / Self.distance) * 180 / .pi
        lens.zNear = 200
        lens.zFar = Self.distance * 2
        camera.camera = lens
        camera.position = SCNVector3(0, size.height / 2 - Self.floor, Self.distance)
        scene.rootNode.addChildNode(camera)
    }

    /// The bodies come on to this stage, from whichever one they were on before.
    func enter() {
        for figure in figures {
            figure.root.removeFromParentNode()
            figure.setWear(0)
            scene.rootNode.addChildNode(figure.root)
        }
    }

    /// From centimetres on stage to points in the scene. The origin is in the middle of the lower edge.
    func point(_ place: simd_float3) -> CGPoint { CGPoint(x: CGFloat(place.x * scale), y: CGFloat(place.y * scale)) }

    /// The ground has been hit. Everything trembles for a moment, by a few points and never to the side.
    func quake() { if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { tremor = 0 } }
    private var tremor: Double?

    /// `deltaTime` is as time passes for whoever is watching.
    func tremble(_ deltaTime: Double) {
        guard let time = tremor else { return }
        let now = time + deltaTime
        tremor = now < 0.45 ? now : nil
        camera.position.y = size.height / 2 - Self.floor + (tremor == nil ? 0 : 7 * CGFloat(sin(now * 72) * exp(-now * 11)))
    }

    /// Shows two fighters, and tells how it showed them. `things` are the ones they hold.
    @discardableResult
    func show(_ pictures: [FighterPicture], holding things: [Thing] = [], deltaTime: Float? = nil) -> SolidStage.Scene {
        let shown = solid?.settle(pictures, things: things, deltaTime: deltaTime) ?? SolidStage.Scene(pictures: pictures), pictures = shown.pictures
        for (figure, picture) in zip(figures, pictures) {
            figure.show(picture.pose, at: picture.place + simd_float3(0, 0, picture.depth), facing: picture.facing, yaw: picture.yaw, grips: picture.grips, pointsPerCentimetre: scale, deltaTime: deltaTime)
            figure.setWear(picture.wear)
        }
        let spots = pictures.map { point($0.place + simd_float3(0, max($0.pose.hips.y - 90, -40), 0)) }.sorted { $0.x < $1.x }
        if spots.count == 2 { lighting.follow(spots[0], spots[1]) }
        return shown
    }
}
