import SceneKit
import SwiftUI

class PetController {
    static let shared = PetController()
    
    let scene: SCNScene
    let characterNode: SCNNode
    /// Visual sub-root hosting the character mesh and skeleton inside `characterNode`.
    /// Decouples pixel-perfect sole-to-surface contact and Hips root-motion stabilization from world physics coordinates.
    let characterVisualNode: SCNNode
    /// Centralized, phase-continuous, zero-T-pose skeletal animation mixer.
    private(set) lazy var animationMixer = PetAnimationMixer(targetRoot: characterVisualNode)

    // Pre-calibrated rig grounding & root-motion stabilization references
    private var cachedHipsNode: SCNNode?
    private var bindHipsXZ: CGPoint = .zero
    private var soleSamples: [(bone: SCNNode, localSolePoint: SCNVector3)] = []
    private var cachedClimbHands: [SCNNode] = []
    private var pullUpAnchorHandIndex: Int? = nil
    private var smoothedVisualOffset = SCNVector3Zero
    private var offsetLeft = SCNVector3Zero
    private var isTrackingBody = false
    private var groundHeight: Spring?
    private var holdTime: CGFloat = 0

    // What the body does on top of the animation
    private var lighting: PetLighting?
    private var footPlanter: FootPlanter?
    private var cast: Cast?
    private var solidBody: SolidBody?
    private var firstSoles: [(bone: SCNNode, localSolePoint: SCNVector3)] = []
    private var wantedSize: CGFloat = 1
    private var gaze: Gaze?
    /// Something for the pet to look at, in world coordinates.
    private var gazeTarget: CGPoint?
    /// How far the knees give after a landing, in centimetres.
    private var bodySink = Spring()
    /// Leaning into a sprint and back when braking, in radians.
    private var bodyLean = Spring()
    private var wantedLean: CGFloat = 0
    /// Length of the steps compared with the clip that is playing.
    private var stepLength: CGFloat = 1
    /// How the pet is moving along, while it is.
    private var gait: Gait?
    /// Which way it is going, 1 for right, and how fast it wants to go in centimetres per second.
    private var heading: CGFloat = 1
    private var cruiseSpeed: CGFloat = 0
    /// True from setting off until it has arrived.
    private var isUnderWay = false
    /// Height of the hips above the pet's position while it is in the air, in centimetres.
    private var airborneHips: CGFloat?
    /// False while the pet climbs or sits on a wall.
    private var handsAreFree = true
    private var hipsHeight: CGFloat = 90
    /// The knees go on giving way during a jump, so that part must not be counted twice.
    private var hipsWithoutSink: CGFloat { hipsHeight + min(max(bodySink.value, 0), 34) }
    private var turnSpeed: CGFloat = 0
    private var lastTurnTime: TimeInterval = 0
    private var frameDelta: CGFloat = 1.0 / 60
    private var lastFeetX: CGFloat?
    private var lastSupportOrigin: CGPoint?
    /// Other parts that can touch the floor in a roll, with how far they stick out around the joint.
    private var bodyParts: [(bone: SCNNode, radius: CGFloat)] = []

    // Smooth locomotion kinematics & continuous yaw turning
    private var currentHorizontalSpeed: CGFloat = 0
    private var desiredYawAngle: CGFloat? = nil

    // Frame-locked edge alignment, pull-up, rope-climb, and pet-drop trajectories (1:1 with mixer progress)
    private var isAligningToClimbEdge: Bool = false
    private var climbAlignStartPosition = SCNVector3Zero
    private var climbAlignTargetPosition = SCNVector3Zero
    private var climbAlignElapsed: TimeInterval = 0
    private var climbAlignDuration: TimeInterval = 0
    private var pullUpStartPosition = SCNVector3Zero
    private var pullUpTargetPosition = SCNVector3Zero
    private var ropeClimbTargetY: CGFloat = 0
    private var ropeClimbSlipPauseUntil: TimeInterval = 0
    private var petDropStartY: CGFloat = 0
    private var petDropElapsed: TimeInterval = 0
    private var petDropIsFallingPhase: Bool = false

    // Thread-safe display screen & mouse snapshots so SceneKit's render thread never calls AppKit (`NSScreen.screens` / `NSEvent.mouseLocation`)
    private struct CachedScreenMetric {
        let frame: CGRect
        let maxFPS: Int
    }
    private var cachedScreens: [CachedScreenMetric] = []
    private var cachedMainScreenFrame: CGRect?
    private var cachedPrimaryScreenHeightValue: CGFloat = 956
    private var cachedCurrentScreenFrameStorage: CGRect?
    private let screenCacheLock = NSLock()
    private var cachedMouseLocationStorage: CGPoint = .zero
    private let mouseCacheLock = NSLock()
    private let visibleWindowsLock = NSLock()
    
    // Animations
    private var walkingAnimation: WalkingAnimation?
    private var fastRunAnimation: FastRunAnimation?
    private var slowRunAnimation: SlowRunAnimation?
    private var lookAroundAnimation: LookAroundAnimation?
    private var idleBreathingAnimation: IdleBreathingAnimation?
    private var armStretchAnimation: ArmStretchAnimation?
    private var neckStretchAnimation: NeckStretchAnimation?
    private var yawnAnimation: YawnAnimation?
    private let idleLookingClipID = "idle_looking"
    private let neutralIdleClipID = "neutral_idle"
    private let boredIdleClipID = "bored_idle"
    private let thinkingIdleClipID = "thinking_idle"
    private let thoughtfulHeadNodClipID = "thoughtful_head_nod"
    private let petDropFallingClipID = "pet_drop_falling"
    private let petDropStandingClipID = "pet_drop_standing"
    private var idleLookingPlayers: [SCNAnimationPlayer] = []
    private var neutralIdlePlayers: [SCNAnimationPlayer] = []
    private var boredIdlePlayers: [SCNAnimationPlayer] = []
    private var thinkingIdlePlayers: [SCNAnimationPlayer] = []
    private var sitStandAnimation: SitStandAnimation?
    private var jumpOverAnimation: JumpOverAnimation?
    private var climbingAnimation: ClimbingAnimation?
    private var climbingRopeAnimation: ClimbingRopeAnimation?
    private var wallSitAnimation: WallSitAnimation?
    
    // Mouse Behavior Animations (PRIORITY 2)
    private var angryEmotionAnimation: AngryEmotionAnimation?
    private var doubleHandWaveAnimation: DoubleHandWaveAnimation?
    private var oneHandWaveAnimation: OneHandWaveAnimation?
    private var pointingGestureAnimation: PointingGestureAnimation?
    private var surpriseAnimation: SurpriseAnimation?
    private var thoughtfulHeadNodPlayers: [SCNAnimationPlayer] = []
    
    // Chatting Animations
    private var bringPhoneToHandsAnimation: BringPhoneToHandsAnimation?
    private var bringPhoneToPocketAnimation: BringPhoneToPocketAnimation?
    private var textingAnimation: TextingAnimation?
    private var textingWhileWalkingAnimation: WalkingAnimation?
    
    // Phone pose state (held while the pet is talking or listening)
    private(set) var isVoiceChatActive = false
    private(set) var isAttentionPending = false
    private(set) var isReadingAttention = false
    private var isEndingAttentionReading = false
    /// Live global screen frame of the notification bubble/card (updated by `AttentionPanelController`).
    var attentionBubbleScreenFrame: CGRect?
    /// Live global screen frame of the chat/speech message bubble (set by whichever view draws it).
    var chatBubbleScreenFrame: CGRect?
    /// Live global Cocoa screen frame of the expanded Quick Chat panel (updated by `PetQuickChatPanelController`).
    var quickChatPanelScreenFrame: CGRect?
    /// True while an agent is working so the pet steps cleanly aside
    /// instead of chasing automated mouse clicks or wandering over active buttons.
    private(set) var isAgentWorking = false
    /// True while the user's cursor is inside the pet's neck/head region or any active message bubble region
    /// (notification banner or chat/speech bubble), freezing pet movement and suppressing mouse reactions.
    private(set) var isMouseInAttentionZone = false
    /// Semantic alias: true when the cursor is in the interaction zone of any active bubble (notification or chat bubble).
    var isMouseInBubbleZone: Bool { isMouseInAttentionZone }

    // Pet drop (summon from menu: drop from center top, then stand)
    private var isPetDropInProgress = false
    private var petDropFallingPlayers: [SCNAnimationPlayer] = []
    private var petDropStandingPlayers: [SCNAnimationPlayer] = []

    // Dance Pack Animations
    private(set) var isDancing = false
    private var activeDancePlayers: [SCNAnimationPlayer] = []
    private var currentDanceFile: String = ""
    private var activeDanceClipID: String = ""
    private var danceGeneration: UInt64 = 0
    private var preloadedDanceTemplates: [String: [AnimationHelper.AnimationTemplate]] = [:]
    private let dancePreloadLock = NSLock()
    
    /// Keeps the pet in place until a requested reaction ends, instead of chasing the cursor.
    private var isHoldingForReaction = false
    /// True after the user asked the pet to sit, so moving the cursor does not make it stand up.
    private var isObeyingSit = false
    /// True while walking somewhere the user asked for, so moving the cursor does not cancel it.
    private var isObeyingMove = false

    // Window Kick
    private enum KickPhase { case none, squatting, stomping, falling, landing, turning, backingUp, runningUp, kicking, followingThrough, twirling, throwingHook, reelingIn, pulling, stumbling, watching }
    private var pullPlan: PullPlan?
    private var rope: Rope?
    /// A rope the pet has let go of. It stays with the wreck.
    private var droppedRope: (rope: Rope, window: FlyingWindow, hook: CGPoint, opacity: CGFloat)?
    /// What the rope and the hands on it do in this frame. It is drawn once the pose is known.
    private struct RopeWork {
        var hook: CGPoint
        /// Spins the hook around the right hand instead.
        var spin: (angle: CGFloat, radius: CGFloat)?
        /// From the front hand to the hook, and the loose end behind the other hand.
        var length: CGFloat?
        var tail: CGFloat
        /// How much of the coil in the other hand is left, from 0 to 1.
        var coil: CGFloat = 0
        /// How firmly the hands are guided, and whether they hold still or work their way along.
        var grip: CGFloat = 0
        var holdsStill: CGFloat = 0
    }
    private var ropeWork: RopeWork?
    private var ropeHook = CGPoint.zero
    private var ropeHands: (front: CGPoint, back: CGPoint)?
    private var hookFlight: Throw?
    private var ropeLength: CGFloat = 0
    private var throwStartX: CGFloat = 0
    private var heavesDone = 0
    /// How far apart the feet are for a firm stand, and how low the pet stands, in centimetres.
    private var wantedSpread: CGFloat = 0
    private var wantedCrouch: CGFloat = 0
    private var arms: (right: Limb, left: Limb)?
    private var kickPhase: KickPhase = .none
    private var kickPlan: KickPlan?
    private var kickTime: CGFloat = 0
    private var kickVelocity: CGVector = .zero
    /// Picks between the kicks that fit.
    var kickVariation = Int.random(in: 0..<3)
    /// A fall, worked out in full when it starts so that the landing move can begin in time.
    private struct Fall {
        let start: CGPoint
        let velocity: CGVector
        let ground: CGFloat
        let support: MacPetWindow?
        let duration: CGFloat
        let move: LandingMove
        let direction: CGFloat
        let hipsAtStart: CGFloat
        /// True once the landing move has begun, still in the air.
        var isMoving = false
        var touchdownX: CGFloat = 0
    }
    private var fall: Fall?
    private var kickStartHips: CGFloat = 90
    private var hasSwung = false
    private var stomp: Stomp?
    private var stompSpot = CGPoint.zero
    private var kickReach: (point: CGPoint, isRightFoot: Bool, share: CGFloat)?
    private var kickRunDirection: CGFloat = 1
    private var kickRunDistance: CGFloat = 0
    private var phaseAfterTurn = KickPhase.runningUp
    /// Seconds of the last frame that were left when the run reached its end.
    private var arrivedEarlyBy: CGFloat = 0
    /// Where the pet ends up standing after a kick, when that is not the floor.
    private var kickSupport: MacPetWindow?
    /// Set on the main thread and picked up by the render loop.
    private var requestedKick: KickableWindow?
    private let kickLock = NSLock()
    /// The window being kicked or pulled, until it comes loose.
    private var targetWindow: FlyingWindow?
    /// Windows that are falling, lying broken on the floor, or on their way to the Dock.
    private var wreckage: [FlyingWindow] = []
    private let reelInClipID = "rope_reel"
    private let hookReadyClipID = "hook_ready"
    private let hookThrowClipID = "hook_throw"
    private lazy var kickEffects = KickEffects(scene: scene)
    #if DEBUG
    /// Distance between the sole and the point it should hit, for the last kick.
    var lastKickMiss: CGFloat?
    private var kickMark: CGPoint?
    #endif

    var isKicking: Bool { kickPhase != .none }
    /// True during the airborne part of a kick, when the feet must not be pulled to the floor.
    private var isOffTheGround = false
    var isWindowFlying: Bool { targetWindow != nil || !wreckage.isEmpty }

    private var startSequenceHasRun = false
    private var lastUpdateTime: TimeInterval = 0
    private var isWalking = false
    private var isRunning = false
    private var isSlowRunning = false
    private var isJumping = false
    private var isClimbing = false
    private var isClimbingRope = false
    private(set) var isOnWindowTop = false
    private var isSafetyJumping = false

    
    // Climbing Physics State
    private var climbingStamina: Float = PetConfig.maxStamina
    private var climbingState: ClimbingState = .none
    private var climbingStartTime: TimeInterval = 0
    private var currentClimbHeight: CGFloat = 0
    private var totalClimbHeight: CGFloat = 0
    private var isClimbingResting: Bool = false
    private var lastClimbingUpdate: TimeInterval = 0
    private var climbingBaseX: CGFloat = 0 // Store original X position for sway calculation
    private var climbingFacingRight: Bool = true // Which edge we're on (for window-move slip)
    private var isPullingUpOverLedge: Bool = false // Guard pull-up custom action from physics overrides
    private var climbingCycleElapsed: TimeInterval = 0 // Track mid loop cycle for phase-locked pull-up
    private var isClimbTopReachedWaitingForCycle: Bool = false // Hold at sill until mid loop completes stroke
    private var autonomousClimbingCompletion: (() -> Void)? = nil
    private(set) var isFalling = false
    private var verticalVelocity: CGFloat = 0.0 // Current falling speed
    
    // Window Support State
    private var currentSupportWindow: MacPetWindow?
    private var lastSupportWindowFrame: MacPetFrame? // To track movement
    private var lastWindowPollTime: TimeInterval = 0
    private let windowPollInterval: TimeInterval = 0.25 // ~4 Hz when on window/climbing; reduces CPU wakes vs 20 Hz
    
    // Idle Animation State
    private var lastActivityTime: TimeInterval = 0
    private var isIdleBreathing = false
    private var isLookingAround = false
    private var isPerformingLongIdle = false // For stretch/yawn animations
    private enum IdleStory: CaseIterable {
        case curious
        case bored
        case loosenUp
        case sleepy
    }
    private enum IdleEnergyStage {
        case attentive
        case relaxed
        case drowsy
    }
    private var activeIdleStory: IdleStory?
    private var previousIdleStory: IdleStory?
    private var idleStoryPhase = 0
    private var idleStoryStepEndsAt: TimeInterval = 0
    private var nextIdleStoryTime: TimeInterval = 0
    
    // Mouse Behavior State (PRIORITY 2)
    private var isPerformingMouseBehavior = false
    private var mousePositionHistory: [(position: CGPoint, time: TimeInterval)] = []
    private struct MousePathWaypoint {
        var worldX: CGFloat
        var localY: CGFloat
        var timestamp: TimeInterval
    }
    /// Breadcrumb trail recorded from live cursor motion so the pet follows the mouse's path
    /// across windows and across the screen rather than snapping or teleporting.
    private var mousePathWaypoints: [MousePathWaypoint] = []
    private var lastMouseClickTime: TimeInterval = 0
    private var mouseHoverStartTime: TimeInterval? = nil
    private var lastMouseBehaviorTimes: [String: TimeInterval] = [:] // Cooldown tracking
    private var longIdleTriggered = false
    
    // Sit Idle State (45s inactivity: walk to corner, sit; stand on activity)
    private var sitIdleTriggered = false
    private(set) var isSitting = false
    private var isWalkingToSit = false
    private var isPlayingSitDown = false  // true from arrival at corner until sit animation completes
    private(set) var isStandingUp = false  // exposed so renderer can pin Hips root motion during sit-to-stand
    private var justStoodUp = false      // true for one frame after stand-up so we start walk before moving
    private var justStoodUpFramesLeft: Int = 0  // skip position update for this many frames after stand-up (stops sliding)
    private var scriptedSitCornerX: CGFloat?
    private var sitStartTargetX: CGFloat? // mouse X when we sat; stand up only when mouse moves from this
    private var positionBeforeSitToStand: SCNVector3? // restore after sit-to-stand so animation root motion doesn't slide character
    /// True when a Space/Display departure started while perched/wall-sitting on a window top so the pet
    /// finishes standing up cleanly first and then descends smoothly via gravity instead of teleporting to y = 0.
    private var pendingWindowDescentAfterStandUp = false
    /// True when voice chat started while sitting/wall-sitting so phone retrieval begins right after stand-up finishes.
    private var pendingVoicePhoneAfterStandUp = false
    
    // Wall Sit State
    private(set) var isWallSitting = false
    private var isPlayingWallSitTransition = false
    
    // Jump State
    private var activeJumpBoundaryX: CGFloat?

    // Autonomous Life & Roaming State
    private(set) var autonomousDestinationX: CGFloat?
    private var autonomousTargetWindowID: Int?
    private var autonomousWallSitOnArrival: Bool = false
    private var isStepAsideMoveActive: Bool = false
    private var stepAsideProtectedUntil: TimeInterval = 0
    private var lastUserMouseMoveTime: TimeInterval = 0
    private var lastObservedMouseScreenPoint: CGPoint = .zero
    private var textingIdleReturnWorkItem: DispatchWorkItem?

    private var isConfigured = false
        
    // Centralized Active Desktop State
    var activeDesktopIndex: Int = 0
    /// Desktop index that the overlay camera is currently viewing (used by follower panels).
    private(set) var cameraDesktopIndex: Int = 0
    /// True while AppDelegate advances the simulation after a Space switch and the
    /// screen-sized overlay remains parked on its previous Space.
    private(set) var isSpaceTraversalSimulationActive = false
    /// Active cross-display departure geometry while the pet is running/climbing/dropping to the source monitor's bezel.
    private(set) var crossDisplayDepartureGeometry: DisplayTraversalGeometry?
    /// Active cross-display entry geometry while the pet is emerging from the destination monitor's bezel.
    private(set) var crossDisplayEntryGeometry: DisplayTraversalGeometry?
    /// True while the pet is sprinting into a newly switched Space on the same display
    /// (keeps `fastRunAnimation` active across the destination desktop until reaching the cursor).
    private(set) var isCompletingSpaceSprint = false
    private var spaceSprintSpeedBoost: CGFloat = 1.0
    /// True while the pet is climbing vertically up to an upper display's bottom bezel (`.above` seam).
    private(set) var isClimbingToUpperDisplay = false
    /// True while the pet is dropping through a lower display's top bezel (`.below` seam).
    private(set) var isDroppingThroughBottomSeam = false
    /// True while wall-climbing up the bezel to reach an elevated "half-up" display.
    private(set) var isClimbingToElevatedDisplay = false
    /// True while leaping off the edge of a higher display to fall down onto a lower display.
    private(set) var isLeapingToLowerDisplay = false
    /// Invoked on the main thread when the pet crosses `departureX`/`departureY` at the source display's bezel.
    var onCrossDisplayDepartureCompleted: ((DisplayTraversalGeometry) -> Void)?
    /// Invoked on the main thread whenever `update()` detects the cursor on a different screen while no
    /// cross-display departure is active yet (ensures fast mouse flicks are never missed by event throttling).
    var onMouseDetectedOnDifferentScreen: (() -> Void)?
    private var lastCrossScreenNotifyTime: TimeInterval = 0
    
    /// Target FPS for SCNView; reduced when idle to cut CPU wakes (energy impact).
    private(set) var preferredFramesPerSecond: Int = 60

    /// Narrow state exposed to the optional cognitive service executor. It prevents a new
    /// autonomous animation from interrupting physics, voice, traversal, or scripted motion.
    var isAvailableForAutonomousAction: Bool {
        !characterNode.isHidden
            && !isVoiceChatActive
            && !isAttentionPending
            && !isReadingAttention
            && !isEndingAttentionReading
            && !isAgentWorking
            && !isPetDropInProgress
            && !isKicking
            && !isDancing
            && !isWalking
            && !isRunning
            && !isSlowRunning
            && !isJumping
            && !isClimbing
            && !isClimbingRope
            && !isFalling
            && !isPerformingMouseBehavior
            && !isPerformingLongIdle
            && !isWalkingToSit
            && !isPlayingSitDown
            && !isStandingUp
            && !isPlayingWallSitTransition
            && !isSpaceTraversalSimulationActive
    }

    var isVisible: Bool { !characterNode.isHidden }

    /// Neck position from SceneKit's presentation tree, including the current
    /// animation pose and every parent transform/scale.
    func attentionNeckWorldPosition() -> CGPoint? {
        guard let neck = attentionNeckNode else { return nil }
        let position = neck.presentation.worldPosition
        let x = CGFloat(position.x)
        let y = CGFloat(position.y)
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Returns `true` when a bubble (notification card or chat/speech message bubble) is showing on the pet
    /// and the user's cursor is in the pet's neck/head region, inside the message bubble, or within its proximity cushion.
    /// While `true`, the pet will freeze horizontal movement and suppress mouse reactions so the user can read the bubble effortlessly.
    func checkMouseInAttentionInteractionZone(
        mouseScreenLocation: CGPoint,
        petScreen: NSScreen,
        screenWidth: CGFloat,
        scaleFactor: CGFloat
    ) -> Bool {
        checkMouseInAttentionInteractionZone(
            mouseScreenLocation: mouseScreenLocation,
            petScreenFrame: petScreen.frame,
            screenWidth: screenWidth,
            scaleFactor: scaleFactor
        )
    }

    /// Render-thread-safe overload using a cached `CGRect` screen frame (no AppKit `NSScreen` access).
    func checkMouseInAttentionInteractionZone(
        mouseScreenLocation: CGPoint,
        petScreenFrame: CGRect,
        screenWidth: CGFloat,
        scaleFactor: CGFloat
    ) -> Bool {
        let hasNotification = isAttentionPending || isReadingAttention || attentionBubbleScreenFrame != nil
        let hasChatBubble = chatBubbleScreenFrame != nil || isVoiceChatActive
        guard hasNotification || hasChatBubble else { return false }
        guard petScreenFrame.contains(mouseScreenLocation) else { return false }

        // 1. Direct hit or hover cushion around any live bubble panels (notification or chat message bubble)
        let bubbleCushion: CGFloat = 28.0
        var activePaddedBubbleRects: [CGRect] = []

        if let attentionFrame = attentionBubbleScreenFrame,
           attentionFrame.width > 0,
           attentionFrame.height > 0 {
            activePaddedBubbleRects.append(attentionFrame.insetBy(dx: -bubbleCushion, dy: -bubbleCushion))
        }

        if let chatFrame = chatBubbleScreenFrame,
           chatFrame.width > 0,
           chatFrame.height > 0 {
            activePaddedBubbleRects.append(chatFrame.insetBy(dx: -bubbleCushion, dy: -bubbleCushion))
        }

        // Direct hit on any bubble or its proximity cushion
        for paddedRect in activePaddedBubbleRects {
            if paddedRect.contains(mouseScreenLocation) {
                return true
            }
        }

        // 2. Neck / head / upper-body region in global screen coordinates
        let effectiveWidth = max(screenWidth, petScreenFrame.width, 1)
        let desktopOffsetX = CGFloat(activeDesktopIndex) * effectiveWidth
        let rootScreenX = petScreenFrame.minX + CGFloat(characterNode.position.x) - desktopOffsetX
        let rootScreenY = petScreenFrame.minY + CGFloat(characterNode.position.y)

        let neckWorld = attentionNeckWorldPosition()
        let neckScreenX = petScreenFrame.minX + (neckWorld?.x ?? CGFloat(characterNode.position.x)) - desktopOffsetX
        let neckScreenY = petScreenFrame.minY + (neckWorld?.y ?? (CGFloat(characterNode.position.y) + PetConfig.neckHeight * scaleFactor))

        let horizontalRadius = max(72.0 * scaleFactor, 68.0)
        let minNeckX = min(rootScreenX, neckScreenX) - horizontalRadius
        let maxNeckX = max(rootScreenX, neckScreenX) + horizontalRadius
        let minNeckY = rootScreenY + 52.0 * scaleFactor
        let maxNeckY = max(neckScreenY + 80.0 * scaleFactor, rootScreenY + 175.0 * scaleFactor)

        let neckRegion = CGRect(
            x: minNeckX,
            y: minNeckY,
            width: max(1, maxNeckX - minNeckX),
            height: max(1, maxNeckY - minNeckY)
        )
        if neckRegion.contains(mouseScreenLocation) {
            return true
        }

        // 3. Bridge corridors connecting the neck region and each message bubble so moving the
        // cursor from the pet's neck into any bubble body never crosses a dead gap.
        for paddedRect in activePaddedBubbleRects {
            let bridgeRect = neckRegion.union(paddedRect)
            if mouseScreenLocation.y >= min(neckRegion.minY, paddedRect.minY)
                && bridgeRect.contains(mouseScreenLocation) {
                return true
            }
        }

        return false
    }

    private static let idleFramesPerSecond: Int = 60
    private static let hiddenFramesPerSecond: Int = 10
    private static let idleThreshold: TimeInterval = 2.5

    // Cache of visible spaces per display: [DisplayID (1-based) : SpaceIndex (0-based)]
    var visibleSpacesByDisplay: [Int: Int] = [:]
    
    // Cache of visible windows
    private var visibleWindows: [MacPetWindow] = []
    private var windowNodes: [Int: SCNNode] = [:] // Map window ID to SCNNode
    private var lastWindowUpdateTime: TimeInterval = 0
    private let windowUpdateInterval: TimeInterval = 1.0
    
    /// Animated skeleton joint used by overlay UI that must stay attached while
    /// the character walks, sits, climbs, falls, or changes pose.
    private lazy var attentionNeckNode: SCNNode? = {
        characterNode.childNode(withName: "mixamorig_Neck", recursively: true)
    }()

    private init() {
        // Initialize Scene and Nodes
        scene = SCNScene(named: PetConfig.characterModel) ?? SCNScene()
        characterNode = SCNNode()
        characterVisualNode = SCNNode()
        characterVisualNode.name = "characterVisualRoot"

        refreshScreenCache()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshScreenCache()
        }
        
        setupSceneContent()
        
        // Initial fetch (AppDelegate is the single authoritative coordinator for ongoing Space changes
        // so `PetController` never races ahead of `overlayWindow` during native fullscreen transitions).
        refreshVisibleSpaces()
    }

    func refreshScreenCache() {
        let work = { [weak self] in
            guard let self else { return }
            let screens = NSScreen.screens
            let metrics = screens.map {
                CachedScreenMetric(frame: $0.frame, maxFPS: max($0.maximumFramesPerSecond, 60))
            }
            let mainFrame = NSScreen.main?.frame ?? screens.first?.frame
            let primaryH = screens.first?.frame.height ?? (self.currentScreenSize.height > 0 ? self.currentScreenSize.height : 956)
            self.screenCacheLock.lock()
            self.cachedScreens = metrics
            self.cachedMainScreenFrame = mainFrame
            self.cachedPrimaryScreenHeightValue = primaryH
            self.screenCacheLock.unlock()

            let liveMouse = NSEvent.mouseLocation
            self.mouseCacheLock.lock()
            self.cachedMouseLocationStorage = liveMouse
            self.mouseCacheLock.unlock()
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    #if DEBUG
    /// Stands in for the cursor while filming without a screen.
    var stageCursor: CGPoint?
    var kickPhaseName: String { "\(kickPhase)" }
    var footStates: String { footPlanter?.states ?? "" }
    func perch(on window: MacPetWindow, x: CGFloat) {
        characterNode.position = SCNVector3(x, windowTopSceneY(window), 0)
        isOnWindowTop = true
        currentSupportWindow = window
        lastSupportWindowFrame = window.frame
    }
    func stayAwake() { lastActivityTime = lastUpdateTime }
    /// The clip that is playing, with a star while the pet is not allowed to walk.
    var activity: String { (animationMixer.primaryClipID ?? "-") + (isHoldingForReaction ? "*" : "") }
    var flyingBodies: [(center: CGPoint, angle: CGFloat)] { (wreckage + [targetWindow].compactMap { $0 }).map(\.pose) }
    #endif

    /// Updates the lock-guarded mouse location snapshot from MainActor (called by AppDelegate's global mouse monitor).
    func updateCachedMouseLocation(_ point: CGPoint) {
        mouseCacheLock.lock()
        cachedMouseLocationStorage = point
        mouseCacheLock.unlock()
    }

    /// Render-thread-safe Cocoa-space mouse location (never touches `NSEvent.mouseLocation` off-main!).
    /// Uses `NSEvent.mouseLocation` on main thread, and thread-safe CoreGraphics `CGEvent` converted via
    /// `primaryScreenHeight` (falling back to cached main-thread snapshot) when called from SceneKit's render thread.
    func safeMouseLocation() -> CGPoint {
        #if DEBUG
        if let stageCursor { return stageCursor }
        #endif
        if Thread.isMainThread {
            let live = NSEvent.mouseLocation
            mouseCacheLock.lock()
            cachedMouseLocationStorage = live
            mouseCacheLock.unlock()
            return live
        }
        if let cgLoc = CGEvent(source: nil)?.location {
            let cocoaPoint = CGPoint(x: cgLoc.x, y: primaryScreenHeight - cgLoc.y)
            mouseCacheLock.lock()
            cachedMouseLocationStorage = cocoaPoint
            mouseCacheLock.unlock()
            return cocoaPoint
        }
        mouseCacheLock.lock()
        let snap = cachedMouseLocationStorage
        mouseCacheLock.unlock()
        return snap
    }

    private func cachedScreenFramesSnapshot() -> [CGRect] {
        screenCacheLock.lock()
        let frames = cachedScreens.map(\.frame)
        screenCacheLock.unlock()
        if frames.isEmpty && Thread.isMainThread {
            refreshScreenCache()
            screenCacheLock.lock()
            let refreshed = cachedScreens.map(\.frame)
            screenCacheLock.unlock()
            return refreshed
        }
        return frames
    }

    private func visibleWindowsSnapshot() -> [MacPetWindow] {
        visibleWindowsLock.lock()
        let snap = visibleWindows
        visibleWindowsLock.unlock()
        return snap
    }

    private func cachedDisplayRefreshRate() -> Int {
        screenCacheLock.lock()
        let screens = cachedScreens
        screenCacheLock.unlock()
        guard !screens.isEmpty else { return 60 }
        if let frame = currentScreenFrame,
           let match = screens.first(where: { abs($0.frame.minX - frame.minX) < 1 && abs($0.frame.minY - frame.minY) < 1 }) {
            return match.maxFPS
        }
        return screens.map(\.maxFPS).max() ?? 60
    }

    /// Runs immediately after SceneKit evaluates the skeleton for each frame (`didApplyAnimationsAtTime`).
    /// Keeps shoes pixel-perfectly planted on the floor/window surface, pins gripping hands directly onto
    /// the vertical window edge & top sill corner during wall climbing/pull-up, aligns rope climbing to
    /// the visible rope without vertical pop, and neutralizes stray horizontal Hips root-motion offsets.
    func applySurfaceContactAndRootStabilization() {
        guard !characterNode.isHidden else { return }
        var feetAreDown = false, followsAnimation = false

        let rootPres = characterNode.presentation
        let visPres = characterVisualNode.presentation
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))

        var targetOffset = SCNVector3Zero
        var alphaXZ: CGFloat = 0.45
        var alphaY: CGFloat = 0.45

        if isClimbing && !isAligningToClimbEdge,
           let window = currentSupportWindow,
           !cachedClimbHands.isEmpty {
            let winWorldX = windowWorldX(window)
            let winEdgeX = climbingFacingRight ? winWorldX : (winWorldX + window.frame.w)
            // Respect manual user tuning in Settings around the calibrated 34.0 cm gripping hand plane.
            let userGripDelta = (PetConfig.climbingAlignmentOffset - 34.0) * scaleFactor
            let targetGripX = climbingFacingRight ? (winEdgeX - userGripDelta) : (winEdgeX + userGripDelta)
            let expectedYaw: CGFloat = climbingFacingRight ? .pi / 2 : -.pi / 2
            let yawAlignedToWall = abs(shortestAngleDelta(from: characterNode.eulerAngles.y, to: expectedYaw)) < 0.25

            if isPullingUpOverLedge {
                // Pull-up over top sill (`climbing-end-in-place.dae`, measuredLift = 156.54 cm):
                // - p ∈ [0.00, 0.28]: LH stays planted on the vertical wall edge (horizontal X lock only —
                //   never pin hand Y downward while her torso lifts over the sill!).
                // - p ∈ [0.28, 0.40]: smoothly release wall-X lock right before LH lifts off the sill at p = 0.40.
                // - p ∈ [0.50, 0.80]: smoothly engage sole-on-titlebar grounding so shoes land flat on `winTopY`.
                let winTopY = windowTopSceneY(window) + (PetConfig.climbingTopLandingYOffset * scaleFactor)
                let progress = CGFloat(climbingAnimation?.pullUpProgress ?? 0)

                let releaseT = min(max((progress - 0.28) / 0.12, 0), 1)
                let wallXWeight = yawAlignedToWall ? (1.0 - releaseT * releaseT * (3.0 - 2.0 * releaseT)) : 0.0

                let footT = min(max((progress - 0.50) / 0.30, 0), 1)
                let footWeight = footT * footT * (3.0 - 2.0 * footT)

                var corrWorldX: CGFloat = 0
                if wallXWeight > 0.001 {
                    let handLocals = cachedClimbHands.map { $0.presentation.convertPosition(SCNVector3Zero, to: visPres) }
                    if pullUpAnchorHandIndex == nil {
                        pullUpAnchorHandIndex = handLocals.indices.max(by: { handLocals[$0].y < handLocals[$1].y })
                    }
                    let anchorIdx = min(pullUpAnchorHandIndex ?? 0, handLocals.count - 1)
                    let anchorWorld = rootPres.convertPosition(handLocals[anchorIdx], to: nil)
                    if anchorWorld.x.isFinite {
                        let maxShiftX = 18.0 * scaleFactor
                        corrWorldX = min(max(targetGripX - CGFloat(anchorWorld.x), -maxShiftX), maxShiftX) * wallXWeight
                    }
                }

                var corrWorldY: CGFloat = 0
                if footWeight > 0.001 && !soleSamples.isEmpty {
                    var minY: CGFloat = .greatestFiniteMagnitude
                    for sample in soleSamples {
                        let localPt = sample.bone.presentation.convertPosition(sample.localSolePoint, to: visPres)
                        let worldPt = rootPres.convertPosition(localPt, to: nil)
                        if worldPt.y.isFinite {
                            minY = min(minY, CGFloat(worldPt.y))
                        }
                    }
                    if minY.isFinite {
                        let rawDY = winTopY - minY
                        if rawDY > 0 {
                            // Anti-penetration: never allow soles to sink below the window titlebar
                            corrWorldY = min(rawDY, 24.0 * scaleFactor) * footWeight
                        } else if progress >= 0.72 {
                            // Final settle: eliminate any tiny floating gap once standing upright
                            corrWorldY = max(rawDY, -12.0 * scaleFactor) * footWeight
                        }
                    }
                }

                targetOffset = rootPres.convertVector(SCNVector3(corrWorldX, corrWorldY, 0), from: nil)
                alphaXZ = 0.55
                alphaY = 0.55
            } else if yawAlignedToWall {
                // Active vertical edge climb: pin the leading gripping hand onto `targetGripX`
                // on every frame once facing the wall so hands grip the exact vertical window border.
                var grippingWorldX: CGFloat = climbingFacingRight ? -.greatestFiniteMagnitude : .greatestFiniteMagnitude
                for handBone in cachedClimbHands {
                    let localPt = handBone.presentation.convertPosition(SCNVector3Zero, to: visPres)
                    let worldPt = rootPres.convertPosition(localPt, to: nil)
                    if worldPt.x.isFinite {
                        grippingWorldX = climbingFacingRight
                            ? max(grippingWorldX, CGFloat(worldPt.x))
                            : min(grippingWorldX, CGFloat(worldPt.x))
                    }
                }
                if grippingWorldX.isFinite {
                    let maxShift = 16.0 * scaleFactor
                    let dx = min(max(targetGripX - grippingWorldX, -maxShift), maxShift)
                    targetOffset = rootPres.convertVector(SCNVector3(dx, 0, 0), from: nil)
                    alphaXZ = 0.65
                    alphaY = 0.45
                }
            }
        } else if isClimbingRope || isClimbingToUpperDisplay {
            // Rope climbing: neutralize the +32 cm foot elevation baked into `climbing-rope.dae` so
            // feet leave the ground smoothly at start and align cleanly with the window top at finish,
            // and keep hands centered smoothly without sideways drift.
            var ropeCenterOffsetX: CGFloat = 0
            if cachedClimbHands.count >= 2 {
                let lh = cachedClimbHands[0].presentation.convertPosition(SCNVector3Zero, to: visPres)
                let rh = cachedClimbHands[1].presentation.convertPosition(SCNVector3Zero, to: visPres)
                let avgX = (CGFloat(lh.x) + CGFloat(rh.x)) * 0.5
                if avgX.isFinite {
                    ropeCenterOffsetX = min(max(-avgX * 0.85, -18.0), 18.0)
                }
            }
            targetOffset = SCNVector3(ropeCenterOffsetX, -32.0, 0)
            alphaXZ = 0.45
            alphaY = 0.35
        } else {
            followsAnimation = true
            let profile = animationMixer.postureProfile
            let isGroundedState = !isFalling
                && !isClimbing
                && !isClimbingRope
                && !isPetDropInProgress
                && !isOffTheGround
                && !isWallSitting
                && !isPlayingWallSitTransition
                && !isSitting
            feetAreDown = isGroundedState && !isDancing && !isPlayingSitDown && !isStandingUp && !isJumping

            var targetX: CGFloat = 0
            var targetY: CGFloat = 0
            var targetZ: CGFloat = 0

            if let hips = cachedHipsNode, profile.hipsXZStabilizationWeight > 0.001 {
                let hipsPos = hips.presentation.convertPosition(SCNVector3Zero, to: visPres)
                if hipsPos.x.isFinite && hipsPos.z.isFinite {
                    let w = profile.hipsXZStabilizationWeight
                    targetX = (bindHipsXZ.x - CGFloat(hipsPos.x)) * w
                    targetZ = (bindHipsXZ.y - CGFloat(hipsPos.z)) * w
                }
            }

            if isGroundedState && !soleSamples.isEmpty && (profile.fullGroundWeight > 0.001 || profile.antiPenetrationWeight > 0.001) {
                var lowestSoleY: CGFloat = .greatestFiniteMagnitude
                for sample in soleSamples {
                    let pt = sample.bone.presentation.convertPosition(sample.localSolePoint, to: visPres)
                    if pt.y.isFinite {
                        lowestSoleY = min(lowestSoleY, CGFloat(pt.y))
                    }
                }
                for part in bodyParts {
                    let height = CGFloat(part.bone.presentation.convertPosition(SCNVector3Zero, to: visPres).y) - part.radius
                    if height.isFinite { lowestSoleY = min(lowestSoleY, height) }
                }
                if lowestSoleY.isFinite {
                    if lowestSoleY < 0 {
                        let w = min(1.0, profile.fullGroundWeight + profile.antiPenetrationWeight)
                        targetY = -lowestSoleY * w
                    } else if profile.fullGroundWeight > 0.001 {
                        let clampedFloat = min(lowestSoleY, 6.0)
                        targetY = -clampedFloat * profile.fullGroundWeight
                    }
                }
            }

            targetOffset = SCNVector3(targetX, targetY, targetZ)
            if let airborneHips, let hips = cachedHipsNode {
                // In the air the hips follow the fall, whatever the legs do.
                targetOffset.y = airborneHips - CGFloat(hips.presentation.convertPosition(SCNVector3Zero, to: visPres).y)
            }
            // The hips have to be exactly where they belong, or the feet slide. When something sudden changes
            // where that is, the difference fades out.
            let now = characterVisualNode.position, isInAir = airborneHips != nil
            if !isTrackingBody {
                isTrackingBody = true
                offsetLeft = SCNVector3(now.x - targetOffset.x, now.y - targetOffset.y, now.z - targetOffset.z)
            }
            if feetAreDown, !isInAir {
                // The knees take up small changes in height, so the whole body does not have to.
                if groundHeight == nil { groundHeight = Spring(value: targetOffset.y) }
                groundHeight?.settle(on: targetOffset.y, stiffness: 22, deltaTime: frameDelta)
                targetOffset.y = groundHeight?.value ?? targetOffset.y
            } else {
                groundHeight = nil
            }
            let fade = exp(-frameDelta / 0.07)
            offsetLeft = SCNVector3(offsetLeft.x * fade, isInAir ? 0 : offsetLeft.y * fade, offsetLeft.z * fade)
            smoothedVisualOffset = SCNVector3(targetOffset.x + offsetLeft.x, targetOffset.y + offsetLeft.y, targetOffset.z + offsetLeft.z)
            targetOffset = smoothedVisualOffset
        }
        handsAreFree = followsAnimation
        if !followsAnimation {
            // Take hold of a wall or a rope gradually.
            if isTrackingBody { holdTime = 0 }
            isTrackingBody = false
            groundHeight = nil
            holdTime += frameDelta
            alphaXZ *= min(0.12 + holdTime * 3, 1)
        }

        smoothedVisualOffset.x += (targetOffset.x - smoothedVisualOffset.x) * alphaXZ
        smoothedVisualOffset.y += (targetOffset.y - smoothedVisualOffset.y) * alphaY
        smoothedVisualOffset.z += (targetOffset.z - smoothedVisualOffset.z) * alphaXZ

        if abs(smoothedVisualOffset.x) < 0.001 { smoothedVisualOffset.x = 0 }
        if abs(smoothedVisualOffset.y) < 0.001 { smoothedVisualOffset.y = 0 }
        if abs(smoothedVisualOffset.z) < 0.001 { smoothedVisualOffset.z = 0 }

        bodySink.settle(on: wantedCrouch, stiffness: 10, deltaTime: frameDelta)
        bodyLean.settle(on: feetAreDown ? wantedLean : 0, stiffness: 11, deltaTime: frameDelta)
        // No `SCNTransaction` here: with one, the body would be moved a frame too late.
        characterVisualNode.position = SCNVector3(
            smoothedVisualOffset.x, smoothedVisualOffset.y - min(max(bodySink.value, 0), 34), smoothedVisualOffset.z
        )
        characterVisualNode.eulerAngles.x = bodyLean.value
        settleBody(feetAreDown: feetAreDown, scaleFactor: scaleFactor)
    }

    // MARK: Characters

    /// Loads someone's body, if that has not been done yet. They stay out of sight.
    func prepare(_ figure: Figure) async -> Bool {
        guard let cast else { return false }
        if cast.has(figure) { return true }
        guard let body = await Task.detached(priority: .userInitiated, operation: { FigureBody(figure) }).value else { return false }
        if cast.has(figure) { return true }
        func image(_ name: String) -> NSImage? { figure.file(name).flatMap(NSImage.init(contentsOf:)) }
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = image(figure.diffuseFile)
        material.normal.contents = image("normal.png")
        material.normal.intensity = 0.8
        material.roughness.contents = image("roughness.png") ?? NSNumber(value: 0.74)
        material.metalness.contents = NSNumber(value: 0)
        material.blendMode = .replace
        material.isDoubleSided = true
        Wardrobe.shared.attach(to: material, of: figure)
        return cast.add(body, as: figure, material: material)
    }

    /// Puts someone who is ready on stage. Call between two frames.
    func appear(as figure: Figure) {
        guard let cast else { return }
        cast.show(figure)
        wantedSize = figure.size
        if canChangeSize { PetConfig.figureSize = wantedSize }
        soleSamples = firstSoles.map { ($0.bone, cast.pointOnFloor(below: $0.bone, of: figure) ?? $0.localSolePoint) }
        footPlanter = FootPlanter(body: characterVisualNode, soles: soleSamples)
        solidBody = cast.solid(figure)
        #if DEBUG
        // To see what it does.
        if CommandLine.arguments.contains("--ghost") { solidBody = nil }
        #endif
    }

    /// A kick or a climb is worked out for one size, so another size has to wait until it is over.
    private var canChangeSize: Bool { !isKicking && !isClimbing && !isClimbingRope && !isJumping && !isFalling }

    /// Grows or shrinks when that had to wait.
    private func settleSize(deltaTime: CGFloat) {
        guard PetConfig.figureSize != wantedSize, canChangeSize else { return }
        let step = deltaTime * 0.5, rest = wantedSize - PetConfig.figureSize
        PetConfig.figureSize = abs(rest) <= step ? wantedSize : PetConfig.figureSize + (rest < 0 ? -step : step)
    }

    /// The cursor, unless it is far away or behind the pet's back.
    private var cursorToWatch: CGPoint? {
        let mouse = safeMouseLocation(), screen = activeScreenFrame
        let x = CGFloat(activeDesktopIndex) * currentScreenSize.width + mouse.x - screen.minX, y = mouse.y - screen.minY
        let dx = x - characterNode.position.x, side = shortestAngleDelta(from: characterNode.eulerAngles.y, to: atan2(dx, 60))
        return screen.contains(mouse) && abs(dx) < 420 && abs(side) < 1.9 ? CGPoint(x: x, y: y) : nil
    }

    /// Plants the feet, turns the head and moves the light along, once the pose for this frame is known.
    private func settleBody(feetAreDown: Bool, scaleFactor: CGFloat) {
        let position = characterNode.position
        // Feet stay on a window that is dragged around, and start afresh when the pet is put elsewhere.
        let support = isOnWindowTop ? lastSupportWindowFrame.map { CGPoint(x: $0.x, y: $0.y) } : nil
        if let support, let last = lastSupportOrigin, support != last {
            footPlanter?.shift(by: CGVector(dx: support.x - last.x, dy: 0))
            lastFeetX = lastFeetX.map { $0 + support.x - last.x }
        }
        lastSupportOrigin = support
        let moved = position.x - (lastFeetX ?? position.x)
        if abs(moved) > 90 { footPlanter?.reset() }
        lastFeetX = position.x

        footPlanter?.apply(FootPlanter.Situation(
            surface: position.y, yaw: characterNode.eulerAngles.y,
            velocity: abs(moved) > 90 ? 0 : moved / max(frameDelta, 0.001), spread: wantedSpread * scaleFactor,
            stride: stepLength,
            isLiftingFeet: [.runningUp, .backingUp, .kicking, .followingThrough].contains(kickPhase) || isWalking || isRunning || isSlowRunning,
            keepsFeetApart: ![.kicking, .followingThrough, .twirling, .throwingHook, .landing].contains(kickPhase),
            foldsLegs: Wardrobe.shared.figure.hasOwnBody,
            mark: kickReach, scale: scaleFactor, isGrounded: feetAreDown
        ), deltaTime: frameDelta)
        handleRope(scaleFactor: scaleFactor)
        let wardrobe = Wardrobe.shared, feet = characterNode.position.y
        wardrobe.advance(deltaTime: frameDelta, feet: feet, head: feet + 186 * characterNode.scale.x)
        // Looks down at the new clothes.
        let clothes = wardrobe.isAdmiring && feetAreDown ? CGPoint(x: characterNode.position.x, y: feet + 40) : nil
        gaze?.apply(target: isKicking ? gazeTarget : clothes ?? (isIdleBreathing && feetAreDown ? cursorToWatch : nil), facing: characterNode.eulerAngles.y, deltaTime: frameDelta)
        if abs(moved) > 90 { solidBody?.reset() }
        solidBody?.apply(
            scale: Float(scaleFactor),
            isHolding: ropeWork != nil || !handsAreFree || [.twirling, .throwingHook, .reelingIn, .pulling].contains(kickPhase),
            floor: feetAreDown ? Float(position.y) : nil, keepsFeet: kickReach != nil, deltaTime: frameDelta
        )
        wardrobe.flow(scale: characterNode.scale.x, floor: feet, deltaTime: frameDelta)
        if let hips = cachedHipsNode?.presentation.worldPosition, hips.y.isFinite {
            hipsHeight = (hips.y - position.y) / scaleFactor
        }
        #if DEBUG
        if let mark = kickMark {
            // Only now is the pose for the frame of the hit known.
            lastKickMiss = soleOffset(from: mark).map { hypot($0.dx, $0.dy) }
            print("KICK sole off by \(soleOffset(from: mark).map { "\(Int($0.dx.rounded())) across and \(Int($0.dy.rounded())) up" } ?? "?")")
            kickMark = nil
        }
        #endif
        lighting?.follow(CGPoint(x: position.x, y: position.y))
    }

    func refreshVisibleSpaces() {
        DispatchQueue.global(qos: .background).async {
            let map = MacPetEnvironment.shared.getVisibleSpacesMap()
            DispatchQueue.main.async {
                self.visibleSpacesByDisplay = map
            }
        }
    }
    
    func refreshVisibleWindows() {
        DispatchQueue.global(qos: .background).async { [weak self] in
            let windows = MacPetEnvironment.shared.getVisibleWindows()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.visibleWindowsLock.lock()
                self.visibleWindows = windows
                self.visibleWindowsLock.unlock()
                self.updateWindowNodes()
            }
        }
    }
    
    /// Shifts every world-X anchor and breadcrumb waypoint by `deltaX` whenever the display's
    /// Space strip remaps (e.g., opening or closing a Fullscreen Space), preventing phantom
    /// stand-ups, teleporting `positionBeforeSitToStand`, or shifted climb/path targets.
    private func shiftWorldXAnchors(by deltaX: CGFloat) {
        guard abs(deltaX) > 0.0001 else { return }
        if let v = sitStartTargetX { sitStartTargetX = v + deltaX }
        if let v = scriptedSitCornerX { scriptedSitCornerX = v + deltaX }
        if var saved = positionBeforeSitToStand {
            saved.x += deltaX
            positionBeforeSitToStand = saved
        }
        if let v = autonomousDestinationX { autonomousDestinationX = v + deltaX }
        if let v = activeJumpBoundaryX { activeJumpBoundaryX = v + deltaX }
        climbingBaseX += deltaX
        climbAlignStartPosition.x += deltaX
        climbAlignTargetPosition.x += deltaX
        pullUpStartPosition.x += deltaX
        pullUpTargetPosition.x += deltaX
        for i in mousePathWaypoints.indices {
            mousePathWaypoints[i].worldX += deltaX
        }
        for i in mousePositionHistory.indices {
            mousePositionHistory[i].position.x += deltaX
        }
    }

    /// Offsets the character's X position (e.g. when switching overlay to another Space or display).
    func offsetCharacterX(by delta: CGFloat) {
        let oldX = characterNode.position.x
        characterNode.position.x += delta
        clampCharacterWorldX()
        shiftWorldXAnchors(by: characterNode.position.x - oldX)
    }

    private func clampCharacterWorldX() {
        guard worldSize.width > 0 else { return }
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let spaceLeadMargin = isCompletingSpaceSprint ? 200.0 * scale : 0
        var minX: CGFloat = -spaceLeadMargin
        var maxX: CGFloat = worldSize.width + spaceLeadMargin
        if let departure = crossDisplayDepartureGeometry {
            minX = min(minX, departure.departureX - 20)
            maxX = max(maxX, departure.departureX + 20)
        }
        if let entry = crossDisplayEntryGeometry {
            minX = min(minX, entry.entryX - 20)
            maxX = max(maxX, entry.entryX + 20)
        }
        characterNode.position.x = max(minX, min(characterNode.position.x, maxX))
    }

    /// Starts Phase 1 of cross-display travel: the pet remains visible on the source display,
    /// descends from any window support, and travels to the physical bezel (`geometry.departureX`/`departureY`).
    func beginCrossDisplayDeparture(geometry: DisplayTraversalGeometry) {
        if isClimbingToUpperDisplay {
            climbingAnimation?.stop()
            climbingRopeAnimation?.stopClimb()
            isClimbingToUpperDisplay = false
        }
        if isClimbingToElevatedDisplay {
            climbingAnimation?.stop()
            isClimbingToElevatedDisplay = false
        }
        isDroppingThroughBottomSeam = false
        isLeapingToLowerDisplay = false
        crossDisplayDepartureGeometry = geometry
        crossDisplayEntryGeometry = nil
        clearMouseHistory()

        characterNode.removeAllActions()
        if isWalkingToSit {
            isWalkingToSit = false
            scriptedSitCornerX = nil
        }
        // Never snap out of sitting or wall-sitting: play the full stand-up animation back smoothly
        // before running toward the display bezel.
        let isStandingUpGracefully = requestGracefulStandUp(
            speedMultiplier: 1.5,
            descendWindowAfter: isOnWindowTop
        )
        if isClimbing {
            climbingAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
            isClimbTopReachedWaitingForCycle = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isClimbingRope {
            climbingRopeAnimation?.stop()
            isClimbingRope = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isJumping {
            jumpOverAnimation?.stop()
            isJumping = false
            activeJumpBoundaryX = nil
        }
        if !isStandingUpGracefully {
            if isOnWindowTop {
                isOnWindowTop = false
                currentSupportWindow = nil
                lastSupportWindowFrame = nil
                startFalling()
            } else if characterNode.position.y < 0 {
                characterNode.position.y = 0
                isFalling = false
                verticalVelocity = 0
            }
        }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
    }

    func cancelCrossDisplayDeparture() {
        if isClimbingToUpperDisplay {
            climbingAnimation?.stop()
            climbingRopeAnimation?.stopClimb()
            isClimbingToUpperDisplay = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isClimbingToElevatedDisplay {
            climbingAnimation?.stop()
            isClimbingToElevatedDisplay = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isDroppingThroughBottomSeam {
            isDroppingThroughBottomSeam = false
            if characterNode.position.y < 0 {
                characterNode.position.y = 0
            }
        }
        isLeapingToLowerDisplay = false
        crossDisplayDepartureGeometry = nil
    }

    /// Completes cross-display entry on the destination display after the pet's entire body has
    /// crossed the shared seam into `portalCameraNode`.
    ///
    /// Uses `geometry.mappedDestinationPosition(fromSourceWorldX:sourceY:)` inside an atomic
    /// `SCNTransaction` so that swapping from `portalCameraNode` to `overlayCameraNode` has
    /// zero sub-pixel shift on the destination screen.
    func completeCrossDisplayEntry(
        geometry: DisplayTraversalGeometry,
        destinationWorldSize: CGSize
    ) {
        let mapped = geometry.mappedDestinationPosition(
            fromSourceWorldX: characterNode.position.x,
            sourceY: characterNode.position.y
        )

        if isClimbingToUpperDisplay {
            climbingAnimation?.stop()
            climbingRopeAnimation?.stopClimb()
            isClimbingToUpperDisplay = false
        }
        if isClimbingToElevatedDisplay {
            climbingAnimation?.stop()
            isClimbingToElevatedDisplay = false
        }
        isDroppingThroughBottomSeam = false
        isLeapingToLowerDisplay = false
        crossDisplayDepartureGeometry = nil
        crossDisplayEntryGeometry = geometry
        clearMouseHistory()

        if destinationWorldSize.width > 0, destinationWorldSize.height > 0 {
            worldSize = destinationWorldSize
        }
        currentScreenSize = geometry.destination.size
        currentScreenFrame = geometry.destination
        activeDesktopIndex = geometry.destinationSpace
        cameraDesktopIndex = geometry.destinationSpace

        if isClimbing {
            characterNode.removeAllActions()
            climbingAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
            isClimbTopReachedWaitingForCycle = false
        }
        if isClimbingRope {
            characterNode.removeAllActions()
            climbingRopeAnimation?.stop()
            isClimbingRope = false
        }
        isSafetyJumping = false
        isOnWindowTop = false
        currentSupportWindow = nil
        lastSupportWindowFrame = nil

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        SCNTransaction.animationDuration = 0

        switch geometry.direction {
        case .below:
            // Entering a lower display (e.g. Monitor -> iPad below): continue the ongoing fall seamlessly
            // from the exact Y coordinate where the pet already is inside the iPad's portal view!
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            characterNode.position.x = mapped.x
            characterNode.position.y = mapped.y
            characterNode.eulerAngles.y = geometry.movingRight ? .pi / 2 : -.pi / 2
            isFalling = true
            verticalVelocity = max(verticalVelocity, 420.0)
            if !isJumping {
                jumpOverAnimation?.start()
                isJumping = true
            }

        case .left, .right:
            if geometry.isDepressedSeam {
                // Entering from an elevated display down to a lower display:
                // Arrive descending in mid-air from mapped.y, continuing fall down to floor!
                if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
                if isRunning { fastRunAnimation?.stop(); isRunning = false }
                characterNode.position.x = mapped.x
                characterNode.position.y = max(mapped.y, 160.0)
                characterNode.eulerAngles.y = geometry.movingRight ? .pi / 2 : -.pi / 2
                isFalling = true
                verticalVelocity = max(verticalVelocity, 320.0)
                isLeapingToLowerDisplay = true
                if !isJumping {
                    jumpOverAnimation?.start()
                    isJumping = true
                }
            } else {
                if isJumping {
                    jumpOverAnimation?.stop()
                    isJumping = false
                    activeJumpBoundaryX = nil
                }
                isFalling = false
                verticalVelocity = 0
                characterNode.position.x = mapped.x
                characterNode.position.y = 0
                characterNode.eulerAngles.y = geometry.movingRight ? .pi / 2 : -.pi / 2

                let isUsingPhone = isVoiceChatActive || isReadingAttention
                if !isUsingPhone {
                    if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                    if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
                    if !isRunning {
                        fastRunAnimation?.start()
                        isRunning = true
                    }
                }
            }

        case .above:
            if isJumping {
                jumpOverAnimation?.stop()
                isJumping = false
                activeJumpBoundaryX = nil
            }
            isFalling = false
            verticalVelocity = 0
            characterNode.position.x = mapped.x
            characterNode.position.y = 0
            characterNode.eulerAngles.y = geometry.movingRight ? .pi / 2 : -.pi / 2

            let isUsingPhone = isVoiceChatActive || isReadingAttention
            if !isUsingPhone {
                if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
                if !isRunning {
                    fastRunAnimation?.start()
                    isRunning = true
                }
            }
        }

        _ = getOrUpdateOverlayCamera(
            desktopIndex: geometry.destinationSpace,
            screenSize: geometry.destination.size
        )
        SCNTransaction.commit()

        lastUpdateTime = CACurrentMediaTime()
    }

    func beginSpaceTraversalSimulation(toward targetSpaceIndex: Int? = nil, screenSize: CGSize = .zero) {
        isSpaceTraversalSimulationActive = true
        clearMouseHistory()
        lastUpdateTime = CACurrentMediaTime()

        // The old Space's windows must not block an off-screen journey. Never snap out of
        // sitting or wall-sitting; play stand-up cleanly first, then continue on the ground.
        if isWalkingToSit {
            isWalkingToSit = false
            scriptedSitCornerX = nil
        }
        let isStandingUpGracefully = requestGracefulStandUp(
            speedMultiplier: 1.65,
            descendWindowAfter: isOnWindowTop
        )
        if isClimbing {
            characterNode.removeAllActions()
            climbingAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
            isClimbTopReachedWaitingForCycle = false
        }
        if isClimbingRope {
            characterNode.removeAllActions()
            climbingRopeAnimation?.stop()
            isClimbingRope = false
        }
        if isJumping {
            jumpOverAnimation?.stop()
            isJumping = false
            activeJumpBoundaryX = nil
        }
        if !isStandingUpGracefully {
            isFalling = false
            isSafetyJumping = false
            verticalVelocity = 0
            isOnWindowTop = false
            currentSupportWindow = nil
            lastSupportWindowFrame = nil
            if characterNode.position.y > 0 {
                startFalling()
            } else {
                characterNode.position.y = 0
            }
        }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()

        let effectiveWidth = screenSize.width > 0 ? screenSize.width : currentScreenSize.width
        if let targetSpace = targetSpaceIndex, effectiveWidth > 0 {
            let currentSpace = Int(floor(characterNode.position.x / max(effectiveWidth, 1)))
            let spacesCrossed = abs(targetSpace - currentSpace)
            isCompletingSpaceSprint = spacesCrossed > 0
            if spacesCrossed >= 3 {
                spaceSprintSpeedBoost = 1.38
            } else if spacesCrossed == 2 {
                spaceSprintSpeedBoost = 1.25
            } else if spacesCrossed == 1 {
                spaceSprintSpeedBoost = 1.15
            } else {
                spaceSprintSpeedBoost = 1.0
            }

            // Maintain true continuous world position; do not teleport across spaces
            clampCharacterWorldX()
            let targetMinX = CGFloat(targetSpace) * effectiveWidth
            let targetMaxX = CGFloat(targetSpace + 1) * effectiveWidth
            if !isStandingUpGracefully {
                if characterNode.position.x < targetMinX {
                    desiredYawAngle = .pi / 2
                } else if characterNode.position.x > targetMaxX {
                    desiredYawAngle = -.pi / 2
                }
            }

            let isUsingPhone = isVoiceChatActive || isReadingAttention
            if spacesCrossed > 0 && !isUsingPhone && !isStandingUpGracefully && !isFalling {
                if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
                if !isRunning {
                    fastRunAnimation?.start(blendInDuration: 0.22)
                    isRunning = true
                }
            }
        }
    }

    /// Stages a same-display Space transition (`Desktop 3 <-> 4 <-> 5` or `1 <-> 2`) while `overlayWindow`
    /// moves immediately onto `targetSpaceIndex` (masked during the 45ms camera refresh so no stale frame
    /// can ever flicker), letting `SCNView`'s native VSync render loop drive the entire entry and sprint.
    func beginSameDisplaySpaceEntry(
        from oldSpaceIndex: Int,
        to targetSpaceIndex: Int,
        screenSize: CGSize
    ) {
        isSpaceTraversalSimulationActive = false
        clearMouseHistory()
        lastUpdateTime = CACurrentMediaTime()

        characterNode.removeAllActions()
        if isWalkingToSit {
            isWalkingToSit = false
            scriptedSitCornerX = nil
        }
        // Preserve sitting / wall-sitting animations instead of snapping upright on Space/Fullscreen switch:
        // play the real stand-up animation first, then transition smoothly into running across the Space seam.
        let isStandingUpGracefully = requestGracefulStandUp(
            speedMultiplier: 1.65,
            descendWindowAfter: isOnWindowTop
        )
        if isClimbing {
            climbingAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
            isClimbTopReachedWaitingForCycle = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isClimbingRope {
            climbingRopeAnimation?.stop()
            isClimbingRope = false
            if characterNode.position.y > 0 {
                startFalling()
            }
        }
        if isJumping {
            jumpOverAnimation?.stop()
            isJumping = false
            activeJumpBoundaryX = nil
        }
        if !isStandingUpGracefully {
            if isOnWindowTop {
                // Smoothly descend from the previous Space's window instead of teleporting `y = 0` in 1 frame.
                isOnWindowTop = false
                currentSupportWindow = nil
                lastSupportWindowFrame = nil
                if characterNode.position.y > 0 {
                    startFalling()
                }
            } else if characterNode.position.y < 0 {
                characterNode.position.y = 0
                isFalling = false
                verticalVelocity = 0
            }
        }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()

        let effectiveWidth = max(screenSize.width > 0 ? screenSize.width : currentScreenSize.width, 1)
        let currentSpace = Int(floor(characterNode.position.x / effectiveWidth))
        let spacesCrossed = abs(targetSpaceIndex - currentSpace)
        let isChangingSpace = spacesCrossed > 0

        isCompletingSpaceSprint = isChangingSpace
        if spacesCrossed >= 3 {
            spaceSprintSpeedBoost = 1.20
        } else if spacesCrossed == 2 {
            spaceSprintSpeedBoost = 1.10
        } else {
            spaceSprintSpeedBoost = 1.0
        }
        activeDesktopIndex = targetSpaceIndex
        cameraDesktopIndex = targetSpaceIndex

        let targetMinX = CGFloat(targetSpaceIndex) * effectiveWidth
        let targetMaxX = CGFloat(targetSpaceIndex + 1) * effectiveWidth

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        SCNTransaction.animationDuration = 0

        // Never teleport the character: maintain its exact position in the unified continuous world
        // so it visibly runs across every Space (and across the half-view seam!) like one open track.
        clampCharacterWorldX()

        if !isStandingUpGracefully {
            if characterNode.position.x < targetMinX {
                desiredYawAngle = .pi / 2
            } else if characterNode.position.x > targetMaxX {
                desiredYawAngle = -.pi / 2
            }
        }
        _ = getOrUpdateOverlayCamera(desktopIndex: targetSpaceIndex, screenSize: screenSize)
        SCNTransaction.commit()

        // Let `update()` accelerate smoothly from current velocity through stride-locked gaits
        // (stand-up -> walk -> slowRun -> fastRun) so departure from the old Space is clearly visible.
    }

    func endSpaceTraversalSimulation() {
        isSpaceTraversalSimulationActive = false
        clearMouseHistory()
        lastUpdateTime = CACurrentMediaTime()
    }

    /// True while the pet is still actively moving toward its destination in `advanceSpaceTraversal`.
    var isMovingDuringSpaceTraversal: Bool {
        isWalking || isRunning || isSlowRunning
    }

    private func shortestAngleDelta(from current: CGFloat, to target: CGFloat) -> CGFloat {
        var diff = (target - current).truncatingRemainder(dividingBy: .pi * 2)
        if diff > .pi { diff -= .pi * 2 }
        if diff < -.pi { diff += .pi * 2 }
        return diff
    }

    /// Smoothly rotates character towards an arbitrary target yaw angle using shortest-arc exponential ease.
    private func smoothTurnTowardsAngle(_ targetAngle: CGFloat, deltaTime: TimeInterval, angularSpeed: CGFloat = 12.0) {
        var diff = shortestAngleDelta(from: characterNode.eulerAngles.y, to: targetAngle)
        if abs(diff) > 2.9 {
            // Half a turn can go either way. Turn towards the camera, not away from it.
            diff = shortestAngleDelta(from: 0, to: targetAngle) - shortestAngleDelta(from: 0, to: characterNode.eulerAngles.y)
        }
        // A body has weight: it takes a moment to start turning, and another to stop.
        let dt = CGFloat(deltaTime)
        if lastUpdateTime - lastTurnTime > 0.1 { turnSpeed = 0 }
        lastTurnTime = lastUpdateTime
        var topSpeed: CGFloat = 7.5
        let push: CGFloat = 60
        if !isKicking, currentHorizontalSpeed < 60 * characterNode.scale.x, let footPlanter {
            // On the spot, the body waits for the feet. Otherwise it would turn until the legs are crossed.
            let ahead = footPlanter.gap(facing: characterNode.eulerAngles.y + (diff > 0 ? 0.3 : -0.3)) / characterNode.scale.x
            topSpeed *= min(max((ahead + 1) / 9, 0.1), 1)
        }
        let wanted = min(max(diff * angularSpeed * 0.8, -topSpeed), topSpeed)
        turnSpeed += min(max(wanted - turnSpeed, -push * dt), push * dt)
        if abs(diff) <= 0.004 || abs(turnSpeed * dt) >= abs(diff) && turnSpeed * diff > 0 {
            characterNode.eulerAngles.y = targetAngle
            turnSpeed = 0
            return
        }
        characterNode.eulerAngles.y += turnSpeed * dt
    }

    /// Smoothly rotates character towards movement direction without 1-frame snapping
    private func smoothTurnTowardsMovement(dx: CGFloat, deltaTime: TimeInterval) {
        guard abs(dx) > 0.01 else { return }
        desiredYawAngle = nil
        let targetAngle: CGFloat = dx > 0 ? .pi / 2 : -.pi / 2
        smoothTurnTowardsAngle(targetAngle, deltaTime: deltaTime, angularSpeed: 14.0)
    }

    /// Walks, jogs or runs in the way that suits `speed`, in centimetres per second. Moving the pet along is up to
    /// the caller. `stride` is where to begin when setting off, and `hurry` makes the steps a little quicker.
    private func showGait(at speed: CGFloat, pace: Pace, startingAt stride: CGFloat = Footwork.rightFootFirst, hurry: CGFloat = 1) {
        let wasStepping = isStepping
        let next = pace.gait(at: speed, now: wasStepping ? gait : nil)
        if !wasStepping || next != gait {
            var start = (next.leftFootForward + stride).truncatingRemainder(dividingBy: 1)
            if start < 0 { start += 1 }
            // Getting up from low down takes longer than setting off from standing. A change on the way keeps in step.
            animationMixer.transition(
                to: next.clipID, blendDuration: wasStepping ? 0.28 : hipsHeight < 80 ? 0.4 : 0.2, rate: Double(next.tempo(at: speed)),
                startTime: wasStepping ? nil : Double(start * next.cycle), preservePhaseIfActive: true
            )
            gait = next
        }
        animationMixer.setRate(Double(next.tempo(at: speed) * hurry), for: next.clipID)
        stepLength = next.stepLength(at: speed)
    }

    private var isStepping: Bool { gait != nil && animationMixer.primaryClipID == gait?.clipID }

    /// Where the pet is in its stride, see `Footwork`.
    private var strideNow: CGFloat? {
        guard isStepping, let gait, let time = animationMixer.currentTime(of: gait.clipID) else { return nil }
        return CGFloat(time) / gait.cycle - gait.leftFootForward
    }

    /// Leans into a start, and back a little when slowing down. Speeds in centimetres per second.
    private func lean(from before: CGFloat, to speed: CGFloat) -> CGFloat {
        let push = (speed - before) / max(frameDelta, 0.004) / 981
        return min(max(push * (push > 0 ? 0.3 : 0.18), -0.12), 0.15)
    }

    /// Advances horizontal virtual-world travel along the display's continuous multi-desktop lane
    /// (e.g. Monitor Desktops 3 — 4 — 5) using the exact same distance-based gait and speed curve
    /// as `update(atTime:screenSize:)` so there is zero speed or animation pop across Space seams.
    func advanceSpaceTraversal(
        toward targetSpaceIndex: Int,
        atTime time: TimeInterval,
        screenSize: CGSize
    ) {
        guard isSpaceTraversalSimulationActive,
              screenSize.width > 0,
              screenSize.height > 0 else { return }

        currentScreenSize = screenSize
        activeDesktopIndex = targetSpaceIndex

        let elapsed = max(0, time - lastUpdateTime)
        guard elapsed >= 0.002 else { return }
        let deltaTime = min(elapsed, 0.05)
        lastUpdateTime = time
        lastActivityTime = time

        defer {
            animationMixer.step(deltaTime: deltaTime)
        }

        let rawScale = max(0.05, PetConfig.characterScale.x)
        characterNode.scale = SCNVector3(rawScale, rawScale, rawScale)
        let scaleFactor = CGFloat(rawScale)
        let isUsingPhone = isVoiceChatActive || isReadingAttention

        let screenWidth = screenSize.width
        let displayScreenFrame = activeScreenFrame
        let edgeMargin = min(24.0 * scaleFactor, screenWidth * 0.1)
        let rawLocalMouseX = safeMouseLocation().x - displayScreenFrame.minX
        let localMouseX = min(max(rawLocalMouseX, edgeMargin), max(screenWidth - edgeMargin, edgeMargin))
        let destinationX = CGFloat(targetSpaceIndex) * screenWidth + localMouseX
        let dx = destinationX - characterNode.position.x
        let effectiveDistance = abs(dx) / scaleFactor

        guard abs(dx) > 1.0 else {
            characterNode.position.x = destinationX
            currentHorizontalSpeed = 0
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if !isIdleBreathing {
                isIdleBreathing = true
                idleBreathingAnimation?.start(blendInDuration: 0.24)
            }
            return
        }

        if effectiveDistance > (isRunning ? 550 : 750) && !isUsingPhone {
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if !isRunning {
                fastRunAnimation?.start(blendInDuration: 0.22)
                isRunning = true
            }
        } else if effectiveDistance > (isSlowRunning ? 240 : 380) && !isUsingPhone {
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if !isSlowRunning {
                slowRunAnimation?.start(blendInDuration: 0.22)
                isSlowRunning = true
            }
        } else {
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if !isWalking {
                if isUsingPhone {
                    walkingAnimation?.stop()
                    textingAnimation?.stop()
                    textingWhileWalkingAnimation?.start(blendInDuration: 0.20)
                } else {
                    textingWhileWalkingAnimation?.stop()
                    walkingAnimation?.start(blendInDuration: 0.20)
                }
                isWalking = true
            }
        }

        smoothTurnTowardsMovement(dx: dx, deltaTime: deltaTime)

        let speedMultiplier = CGFloat(PetSettings.shared.movementSpeedMultiplier)
        let baseSpeed: CGFloat
        if isRunning {
            let multiSpaceBoost: CGFloat = abs(dx) > screenWidth * 1.15 ? 1.35 : 1.0
            baseSpeed = PetConfig.runSpeed * multiSpaceBoost
        } else if isSlowRunning {
            baseSpeed = PetConfig.slowRunSpeed
        } else if isUsingPhone {
            baseSpeed = SurfaceContactGeometry.textingWalkSpeed
        } else {
            baseSpeed = PetConfig.walkSpeed
        }

        let targetSpeed = baseSpeed * scaleFactor * speedMultiplier
        let rampRate = targetSpeed > currentHorizontalSpeed ? 12.0 : 10.0
        currentHorizontalSpeed += (targetSpeed - currentHorizontalSpeed) * CGFloat(1.0 - exp(-rampRate * deltaTime))
        let travelSpeed = max(currentHorizontalSpeed, targetSpeed * 0.25)

        if isWalking {
            if isUsingPhone {
                textingWhileWalkingAnimation?.matchTravelSpeed(travelSpeed)
            } else {
                walkingAnimation?.matchTravelSpeed(travelSpeed)
            }
        } else if isSlowRunning {
            slowRunAnimation?.matchTravelSpeed(travelSpeed)
        } else if isRunning {
            fastRunAnimation?.matchTravelSpeed(travelSpeed)
        }

        let moveDistance = travelSpeed * CGFloat(deltaTime)
        let step = min(abs(dx), moveDistance)
        characterNode.position.x += step * (dx > 0 ? 1 : -1)

        if worldSize.width > 0 {
            characterNode.position.x = max(0, min(characterNode.position.x, worldSize.width))
        }
    }
    
    /// Clears mouse position history and path breadcrumbs so velocity/path behaviors don't use stale data after display change.
    func clearMouseHistory() {
        mousePositionHistory.removeAll()
        mousePathWaypoints.removeAll()
    }
    
    /// Frame of the physical screen where the overlay currently resides (thread-safe).
    var currentScreenFrame: CGRect? {
        get {
            screenCacheLock.lock()
            let f = cachedCurrentScreenFrameStorage
            screenCacheLock.unlock()
            return f
        }
        set {
            screenCacheLock.lock()
            cachedCurrentScreenFrameStorage = newValue
            screenCacheLock.unlock()
        }
    }

    /// Helper to compare two screen frames with tolerance.
    func isScreenFrame(_ f1: CGRect, sameAs f2: CGRect) -> Bool {
        return abs(f1.minX - f2.minX) < 1 &&
               abs(f1.minY - f2.minY) < 1 &&
               abs(f1.width - f2.width) < 1 &&
               abs(f1.height - f2.height) < 1
    }

    /// Helper to compare two NSScreen frames with tolerance.
    func isScreen(_ s1: NSScreen, sameAs s2: NSScreen) -> Bool {
        return isScreenFrame(s1.frame, sameAs: s2.frame)
    }

    /// Render-thread-safe frame of the physical screen where the pet and overlay currently live.
    var activeScreenFrame: CGRect {
        let frames = cachedScreenFramesSnapshot()
        if let frame = currentScreenFrame {
            if let matched = frames.first(where: { abs($0.minX - frame.minX) < 1 && abs($0.minY - frame.minY) < 1 }) {
                return matched
            }
            if frame.width > 0 && frame.height > 0 {
                return frame
            }
        }
        let mouseLoc = safeMouseLocation()
        if let matched = frames.first(where: { $0.contains(mouseLoc) }) {
            return matched
        }
        screenCacheLock.lock()
        let mainFrame = cachedMainScreenFrame
        screenCacheLock.unlock()
        if let mainFrame, mainFrame.width > 0, mainFrame.height > 0 {
            return mainFrame
        }
        if let first = frames.first {
            return first
        }
        let fallbackW = currentScreenSize.width > 0 ? currentScreenSize.width : 1440
        let fallbackH = currentScreenSize.height > 0 ? currentScreenSize.height : 956
        return CGRect(x: 0, y: 0, width: fallbackW, height: fallbackH)
    }

    /// The physical NSScreen that the pet and overlay currently live on (MainActor callers).
    var activeScreen: NSScreen {
        if let frame = currentScreenFrame,
           let screen = NSScreen.screens.first(where: { abs($0.frame.minX - frame.minX) < 1 && abs($0.frame.minY - frame.minY) < 1 }) {
            return screen
        }
        let mouseLoc = safeMouseLocation()
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    }

    /// Primary screen height (index 0) which defines the Quartz (0, 0) coordinate space reference plane (thread-safe).
    var primaryScreenHeight: CGFloat {
        screenCacheLock.lock()
        let cached = cachedScreens.first?.frame.height ?? cachedPrimaryScreenHeightValue
        screenCacheLock.unlock()
        if cached > 0 {
            return cached
        }
        return currentScreenSize.height > 0 ? currentScreenSize.height : 956
    }

    /// Render-thread-safe frame of the physical screen containing this window in Quartz coordinates.
    func screenFrameForWindow(_ window: MacPetWindow) -> CGRect {
        let pHeight = primaryScreenHeight
        let frames = cachedScreenFramesSnapshot()
        let winCenter = CGPoint(x: window.frame.x + window.frame.w / 2, y: window.frame.y + window.frame.h / 2)
        for frame in frames {
            let qY = pHeight - (frame.origin.y + frame.height)
            let qBounds = CGRect(x: frame.origin.x, y: qY, width: frame.width, height: frame.height)
            if qBounds.contains(winCenter) {
                return frame
            }
        }
        let winRect = CGRect(x: window.frame.x, y: window.frame.y, width: window.frame.w, height: window.frame.h)
        for frame in frames {
            let qY = pHeight - (frame.origin.y + frame.height)
            let qBounds = CGRect(x: frame.origin.x, y: qY, width: frame.width, height: frame.height)
            if qBounds.intersects(winRect) {
                return frame
            }
        }
        return activeScreenFrame
    }

    /// Finds the physical NSScreen that contains this window in Quartz coordinates (MainActor callers).
    func screenForWindow(_ window: MacPetWindow) -> NSScreen {
        let targetFrame = screenFrameForWindow(window)
        if let screen = NSScreen.screens.first(where: { isScreenFrame($0.frame, sameAs: targetFrame) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first ?? NSScreen()
    }

    /// Distance in points from the top of the window's screen to the window's top title bar.
    func windowDistanceFromScreenTop(_ window: MacPetWindow) -> CGFloat {
        let screenFrame = screenFrameForWindow(window)
        let screenQuartzTop = primaryScreenHeight - (screenFrame.origin.y + screenFrame.height)
        return window.frame.y - screenQuartzTop
    }

    /// Returns the horizontal world coordinate for a window, aligned with the character's virtual coordinate space.
    func windowWorldX(_ window: MacPetWindow) -> CGFloat {
        let screenFrame = screenFrameForWindow(window)
        let screenW = currentScreenSize.width > 0 ? currentScreenSize.width : screenFrame.width
        let localX = window.frame.x - screenFrame.origin.x
        let positiveLocalX = max(0, min(localX, screenW))
        return CGFloat(activeDesktopIndex) * screenW + positiveLocalX
    }

    /// Returns the vertical SceneKit coordinate for a window's top edge (where character's feet stand).
    func windowTopSceneY(_ window: MacPetWindow) -> CGFloat {
        let screenFrame = screenFrameForWindow(window)
        return primaryScreenHeight - window.frame.y - screenFrame.origin.y
    }

    /// Returns the vertical SceneKit coordinate for a window's bottom edge.
    func windowBottomSceneY(_ window: MacPetWindow) -> CGFloat {
        return windowTopSceneY(window) - window.frame.h
    }

    /// Returns true if the window covers substantially the entire screen (maximized or full-screen directly on the desktop).
    /// Apps opened on full screen directly on a desktop (without having their own separate Mission Control desktop)
    /// act as background app canvases. They must not become obstacle boxes spanning the entire screen that
    /// block floor walking or trap the character when moving between desktops.
    func isFullScreenOrMaximizedWindow(_ window: MacPetWindow) -> Bool {
        let screenFrame = screenFrameForWindow(window)
        let screenW = currentScreenSize.width > 0 ? currentScreenSize.width : screenFrame.width
        let screenH = currentScreenSize.height > 0 ? currentScreenSize.height : screenFrame.height
        return window.frame.w >= screenW * 0.85 && window.frame.h >= screenH * 0.70
    }

    private func updateWindowNodes() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let currentScreenFrameVal = self.activeScreenFrame
        let windows = visibleWindowsSnapshot()
        
        var activeWindowIDs: Set<Int> = []
        
        for window in windows {
            // Ignore own application windows (overlay, attention panel, settings)
            if window.pid == myPID { continue }
            
            // MULTI-MONITOR ISOLATION:
            // Only register windows that are physically on the current screen where the pet lives!
            // Windows on another monitor must NOT become phantom invisible obstacles on this monitor.
            let winScreenFrame = screenFrameForWindow(window)
            if !isScreenFrame(winScreenFrame, sameAs: currentScreenFrameVal) {
                continue
            }
            
            // Skip tiny utility windows, tooltips, or popups
            if window.frame.w < 120 || window.frame.h < 60 { continue }
            
            // Skip windows that lack sufficient headroom above their top edge for the character
            // to perch comfortably without clipping above the menu bar / top screen bezel:
            let scaleFactor = CGFloat(max(0.05, characterNode.scale.y))
            let requiredHeadroom = requiredWindowTopHeadroom(scaleFactor: scaleFactor)
            if windowDistanceFromScreenTop(window) < requiredHeadroom { continue }

            // Skip full-screen or maximized desktop windows:
            // Apps opened on full screen directly on the desktop (not having their separate Mission Control desktop)
            // act as background canvases. Skipping them prevents invisible walls that block floor movement
            // and allows smooth, unobstructed continuous running between desktops.
            if isFullScreenOrMaximizedWindow(window) { continue }
            
            // Top of window in SceneKit coords = exact top edge of window title bar
            let topY = windowTopSceneY(window)
            let targetHeight = window.frame.h
            
            activeWindowIDs.insert(window.id)
            
            // Calculate Virtual Position on the active desktop
            let winWorldX = windowWorldX(window)
            let centerX = winWorldX + window.frame.w / 2
            let centerY = topY - (targetHeight / 2)
            
            // Find or Create Node
            let node: SCNNode
            if let existing = windowNodes[window.id] {
                node = existing
            } else {
                node = SCNNode()
                node.name = "window_\(window.id)"
                
                // Add Static Physics Body (Rigid Body)
                node.physicsBody = SCNPhysicsBody(type: .static, shape: nil)
                node.physicsBody?.categoryBitMask = 2 // Category 2: Windows
                node.physicsBody?.collisionBitMask = 1 // Collides with Character (1)
                
                scene.rootNode.addChildNode(node)
                windowNodes[window.id] = node
            }
            
            // Update Geometry and Position
            if let box = node.geometry as? SCNBox {
                if box.width != window.frame.w || box.height != targetHeight {
                    box.width = window.frame.w
                    box.height = targetHeight
                    // Update physics shape
                    node.physicsBody?.physicsShape = SCNPhysicsShape(geometry: box, options: nil)
                }
            } else {
                let box = SCNBox(width: window.frame.w, height: targetHeight, length: 100, chamferRadius: 0)
                // Invisible material
                let mat = SCNMaterial()
                mat.diffuse.contents = NSColor.clear // Invisible
                box.materials = [mat]
                node.geometry = box
                
                node.physicsBody?.physicsShape = SCNPhysicsShape(geometry: box, options: nil)
            }
            
            node.position = SCNVector3(centerX, centerY, 0)
        }
        
        // Remove nodes for closed/hidden windows OR windows that became hollow (if logic changed)
        for (id, node) in windowNodes {
            if !activeWindowIDs.contains(id) {
                node.removeFromParentNode()
                windowNodes.removeValue(forKey: id)
            }
        }
    }
    
    // Check if a proposed position collides with any rigid window
    // Returns the Window ID if collision detected, nil otherwise
    private func checkCollision(at position: SCNVector3) -> Int? {
        // Use the calibrated hand-reach width so side collision stops right at the window vertical edge
        // (zero walk-into-window-then-jump-back), and use reachable body height so floating windows
        // above the Dock trigger Type 1 wall-edge climbing instead of being walked straight through.
        let scaleX = CGFloat(max(0.05, characterNode.scale.x))
        let scaleY = CGFloat(max(0.05, characterNode.scale.y))
        let charWidth: CGFloat = max(PetConfig.collisionWidth, PetConfig.climbingAlignmentOffset * 2.0) * scaleX
        let charHeight: CGFloat = PetConfig.characterHeight * 0.88 * scaleY

        // Character bounds (centered on X; raise bottom slightly by 6pt so standing ON a window top never self-collides)
        let charMinX = position.x - charWidth / 2
        let charMaxX = position.x + charWidth / 2
        let charMinY = position.y + 6.0
        let charMaxY = position.y + charHeight
        
        // Collect all collision candidates from a lock-safe window snapshot
        let windows = visibleWindowsSnapshot()
        var collisions: [MacPetWindow] = []
        
        for window in windows {
            guard let node = windowNodes[window.id],
                  let box = node.geometry as? SCNBox else { continue }
            
            // Node position is center
            let boxW = box.width
            let boxH = box.height
            
            let boxMinX = node.position.x - boxW/2
            let boxMaxX = node.position.x + boxW/2
            let boxMinY = node.position.y - boxH/2
            let boxMaxY = node.position.y + boxH/2
            
            // Buffer to allow touching
            let buffer: CGFloat = 2.0
            
            // Intersection Check
            if charMaxX > boxMinX + buffer && charMinX < boxMaxX - buffer &&
               charMaxY > boxMinY + buffer && charMinY < boxMaxY - buffer {
                collisions.append(window)
            }
        }
        
        // No collisions?
        if collisions.isEmpty { return nil }
        
        // Sort collisions by Z-order (Index in windows snapshot represents stack order, 0 is top)
        let sortedCollisions = collisions.sorted { w1, w2 in
            let idx1 = windows.firstIndex(where: { $0.id == w1.id }) ?? Int.max
            let idx2 = windows.firstIndex(where: { $0.id == w2.id }) ?? Int.max
            return idx1 < idx2 // Lower index = Higher Z-order (Top)
        }
        
        // If we are currently standing on a window, we should ignore any window that is BEHIND it.
        if isOnWindowTop, let supportWindow = currentSupportWindow {
            let supportIndex = windows.firstIndex(where: { $0.id == supportWindow.id }) ?? Int.max
            
            for window in sortedCollisions {
                let index = windows.firstIndex(where: { $0.id == window.id }) ?? Int.max
                
                // If this window is BEHIND or SAME level as support, ignore it as an obstacle?
                // Actually, if it is SAME level, it IS the support window (or same layer).
                // Usually we shouldn't collide with the thing we are standing on unless we hit a "wall" part of it?
                // But our windows are simple boxes. Colliding with support window usually means we are 'inside' it?
                // No, checkCollision is called with `nextX`. If we walk INTO the support window's bounds? 
                // Since we are ON TOP, we are logically 'above' it. `checkCollision` checks 3D intersection.
                // If `isOnWindowTop`, our Y is `supportWindow.topY`. 
                // The box extends down. So our feet touch the top. 
                // Strictly speaking, we might intersect the top edge slightly.
                
                if index >= supportIndex {
                     // This window is behind or equal to support.
                     // It shouldn't block us.
                     continue
                }
                
                // If we found a window strictly in front (lower index), that's a blocker!
                return window.id
            }
            
            return nil // No valid blockers found in front
            
        } else {
            // Not on any window (Ground or falling)
            // Return the top-most collision
            return sortedCollisions.first?.id
        }
    }
    
    private var worldSize: CGSize = .zero
    private var currentScreenSize: CGSize = .zero

    func configure(with size: CGSize) {
        guard !isConfigured else { return }
        isConfigured = true
        self.worldSize = size
        
        print(" [PetController] Configured with World Size: \(size)")
        
        // Setup shared logic (animations, etc)
        // Note: Camera is now set up per-view
        setupAnimations()
        playIdleBreathing()
        
        // Initial Position; visibility from Settings (show pet on launch or not)
        characterNode.position = PetConfig.groundPos(for: size)
        characterNode.isHidden = false
    }

    /// Updates world size when the user adds or removes Mission Control spaces.
    /// Clamps the character to the new bounds so it stays valid.
    func updateWorldSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let oldWidth = worldSize.width
        worldSize = size
        if oldWidth > 0, crossDisplayDepartureGeometry == nil, crossDisplayEntryGeometry == nil {
            characterNode.position.x = max(0, min(characterNode.position.x, size.width))
        }
        print(" [PetController] World size updated to \(size) (spaces count changed)")
    }

    /// Applies a full topology reconciliation (e.g. when Spaces are added/removed or displays change).
    func applyWorldReconciliation(_ reconciliation: WorldTopologyReconciliation) {
        worldSize = reconciliation.worldSize
        currentScreenSize = reconciliation.display.frame.size
        currentScreenFrame = reconciliation.display.frame
        activeDesktopIndex = reconciliation.spaceIndex
        cameraDesktopIndex = reconciliation.spaceIndex

        if reconciliation.didChangeDisplay {
            // Detach any window support belonging to the previous display.
            if isClimbing {
                characterNode.removeAllActions()
                climbingAnimation?.stop()
                isClimbing = false
                isAligningToClimbEdge = false
                isPullingUpOverLedge = false
                pullUpAnchorHandIndex = nil
            }
            if isClimbingRope {
                characterNode.removeAllActions()
                climbingRopeAnimation?.stop()
                    isClimbingRope = false
            }
            if isWallSitting || isPlayingWallSitTransition {
                wallSitAnimation?.stop()
                isWallSitting = false
                isPlayingWallSitTransition = false
            }
            isOnWindowTop = false
            currentSupportWindow = nil
            lastSupportWindowFrame = nil
            isFalling = false
            isSafetyJumping = false
            verticalVelocity = 0
            characterNode.position.y = 0
            clearMouseHistory()
            refreshVisibleWindows()
        } else if reconciliation.didRemapSpace {
            characterNode.position.y = reconciliation.characterY
        }

        if crossDisplayDepartureGeometry == nil && crossDisplayEntryGeometry == nil {
            let oldX = characterNode.position.x
            characterNode.position.x = reconciliation.characterWorldX
            if !reconciliation.didChangeDisplay && reconciliation.didRemapSpace {
                shiftWorldXAnchors(by: reconciliation.characterWorldX - oldX)
            }
        }
    }

    func update(atTime time: TimeInterval, screenSize: CGSize) {
        // Avoid zero-size (e.g. during overlay move) to prevent CAMetalLayer "invalid setDrawableSize 0x0" and lag
        let safeSize = (screenSize.width > 0 && screenSize.height > 0) ? screenSize : currentScreenSize
        guard safeSize.width > 0, safeSize.height > 0 else { return }
        currentScreenSize = safeSize
        if lastUpdateTime == 0 {
            lastUpdateTime = time
            return
        }
        let rawDelta = time - lastUpdateTime
        guard rawDelta > 0.0001 else { return }
        // Clamp deltaTime so macOS hitches, Space transitions, or sleep wake never teleport the pet.
        let deltaTime = min(rawDelta, 1.0 / 20.0)
        lastUpdateTime = time
        frameDelta = CGFloat(deltaTime)

        kickEffects.update(deltaTime: CGFloat(deltaTime))
        wreckage.removeAll { $0.update(deltaTime: CGFloat(deltaTime)) }

        // Pet hidden: pause mixer work and drop FPS to save power until summoned.
        if characterNode.isHidden {
            preferredFramesPerSecond = PetController.hiddenFramesPerSecond
            return
        }

        // Smooth frame pacing: full native refresh rate (60/120Hz ProMotion) during any motion,
        // transition, turn, gesture, story, chat, sit/stand, dance, climb, or fall; steady 60 FPS
        // when calmly idling (divides 60Hz & 120Hz evenly — zero 25 FPS pulldown judder or wake lag).
        let isCrossingSeam = crossDisplayDepartureGeometry != nil
            || crossDisplayEntryGeometry != nil
            || isSpaceTraversalSimulationActive
            || isClimbingToUpperDisplay
            || isDroppingThroughBottomSeam
            || isClimbingToElevatedDisplay
            || isLeapingToLowerDisplay
        let isTurning = desiredYawAngle != nil
        let isActive = isCrossingSeam
            || isWalking || isRunning || isSlowRunning || isJumping
            || isClimbing || isClimbingRope || isFalling
            || isPerformingMouseBehavior || isPerformingLongIdle || isLookingAround
            || activeIdleStory != nil || isDancing || isPetDropInProgress || isKicking || isWindowFlying
            || isPlayingSitDown || isStandingUp || isPlayingWallSitTransition
            || isVoiceChatActive || isReadingAttention || isEndingAttentionReading
            || animationMixer.hasActiveTransition || isTurning
        let idleDuration = time - lastActivityTime
        let nativeRefreshRate = cachedDisplayRefreshRate()
        if isActive {
            preferredFramesPerSecond = nativeRefreshRate
        } else if idleDuration >= PetController.idleThreshold {
            preferredFramesPerSecond = min(nativeRefreshRate, PetController.idleFramesPerSecond)
        } else {
            preferredFramesPerSecond = nativeRefreshRate
        }

        // Apply current scale with clamping
        settleSize(deltaTime: frameDelta)
        let rawScale = max(0.05, PetConfig.characterScale.x)
        characterNode.scale = SCNVector3(rawScale, rawScale, rawScale)

        let scaleFactor = CGFloat(rawScale)
        let physicsScale = sqrt(scaleFactor) // Froude scaling for dynamics
        let isUsingPhone = isVoiceChatActive || isReadingAttention

        // Guarantee smooth yaw turning and frame-exact mixer evaluation run on EVERY frame,
        // regardless of which early-return state branch handles this tick.
        defer {
            if let targetYaw = desiredYawAngle {
                smoothTurnTowardsAngle(targetYaw, deltaTime: deltaTime, angularSpeed: 10.5)
                if abs(shortestAngleDelta(from: characterNode.eulerAngles.y, to: targetYaw)) < 0.005 {
                    characterNode.eulerAngles.y = targetYaw
                    desiredYawAngle = nil
                }
            }
            animationMixer.step(deltaTime: deltaTime)
        }

        // A kick replaces every other kind of movement until the pet is back on its feet.
        if updateKick(deltaTime: CGFloat(deltaTime), time: time, scaleFactor: scaleFactor) {
            return
        }

        // Pin position during ground sit-to-stand so animation root motion never slides the character
        if isStandingUp, let saved = positionBeforeSitToStand {
            characterNode.position = saved
        }

        // Pet drop in progress: drive easeIn descent in-loop synced 1:1 with mixer & audio
        if isPetDropInProgress {
            currentHorizontalSpeed = 0
            if petDropIsFallingPhase {
                petDropElapsed += deltaTime
                let fallDuration = max(0.08, PetConfig.petDropFallDuration)
                let t = min(max(petDropElapsed / fallDuration, 0), 1)
                let eased = t * t // Gravity ease-in curve
                characterNode.position.y = petDropStartY * CGFloat(1.0 - eased)
                if t >= 1.0 {
                    characterNode.position.y = 0
                    petDropIsFallingPhase = false
                    triggerLandingImpact(playAudio: true)

                    let standSpeed = 1.0 / sqrt(Double(max(0.05, characterNode.scale.x)))
                    animationMixer.transition(
                        to: petDropStandingClipID,
                        blendDuration: 0.14,
                        rate: standSpeed,
                        startTime: 0,
                        completionLeadOut: 0.28
                    ) { [weak self] in
                        guard let self, self.isPetDropInProgress else { return }
                        self.isPetDropInProgress = false
                        self.lastActivityTime = CACurrentMediaTime()
                        self.playIdleBreathing(blendInDuration: 0.30)
                    }
                }
            }
            return
        }

        // The notification panel follows the pet, so pending/expanded attention
        // must not pin the character. Only finish putting the phone away before
        // resuming regular movement.
        if isEndingAttentionReading {
            currentHorizontalSpeed = 0
            desiredYawAngle = 0
            return
        }

        // Mouse following. The pet tracks the pointer unless a notification hover,
        // a screen handoff, or a scripted sit-corner walk is in progress.
        let mouseLoc = safeMouseLocation()
        let petScreenFrame = self.activeScreenFrame
        let localMouseY = mouseLoc.y - petScreenFrame.minY
        let automationActive = isAgentWorking
        let stepAsideProtected = isStepAsideMoveActive && (automationActive || CACurrentMediaTime() < stepAsideProtectedUntil)

        let mouseDelta = hypot(
            mouseLoc.x - lastObservedMouseScreenPoint.x,
            mouseLoc.y - lastObservedMouseScreenPoint.y
        )
        if lastObservedMouseScreenPoint == .zero {
            lastObservedMouseScreenPoint = mouseLoc
            lastUserMouseMoveTime = time
        } else if mouseDelta > 4.0 {
            lastObservedMouseScreenPoint = mouseLoc
            if !automationActive {
                lastUserMouseMoveTime = time
            }
            // Prevent MacPet's own synthetic mouse glides (or a protected step-aside) from cancelling `stepAsideFromCocoaRect`'s target!
            if mouseDelta > 22.0, autonomousDestinationX != nil, !automationActive, !stepAsideProtected, !isObeyingMove {
                autonomousDestinationX = nil
                autonomousTargetWindowID = nil
                autonomousWallSitOnArrival = false
                isStepAsideMoveActive = false
            }
        }

        // Find which screen the mouse is currently on (use safe size for all downstream logic)
        let screenWidth = safeSize.width
        var localX: CGFloat = 0
        var targetSpaceIndex: Int = activeDesktopIndex // Default fallback
        let targetX: CGFloat

        if time - lastWindowUpdateTime > windowUpdateInterval {
            lastWindowUpdateTime = time
            refreshVisibleWindows()
        }

        let screenFrames = cachedScreenFramesSnapshot()
        if let departure = crossDisplayDepartureGeometry {
            // Phase 1 of cross-display travel: run directly into the source display's connecting bezel.
            targetSpaceIndex = departure.sourceSpace
            targetX = departure.departureX
        } else if let mouseScreenFrame = screenFrames.first(where: { $0.contains(mouseLoc) }) {
            if isScreenFrame(mouseScreenFrame, sameAs: petScreenFrame) {
                // Cursor is on the same physical screen as the pet.
                // Always follow `activeDesktopIndex` (coordinated atomically with `overlayWindow` by AppDelegate)
                // so out-of-band Space refreshes can never send the pet into a new Fullscreen Space ahead of the
                // overlay and make her pop into the middle of the screen.
                localX = min(max(mouseLoc.x - mouseScreenFrame.minX, 0), screenWidth)
                targetSpaceIndex = activeDesktopIndex
                let worldOffsetX = CGFloat(targetSpaceIndex) * screenWidth
                targetX = worldOffsetX + localX
            } else {
                // Cursor is on another physical monitor: notify AppDelegate immediately so even a 1-frame
                // mouse flick across screens is never missed by event throttling, and target `preview.departureX`
                // directly so the pet never stops short at the screen border!
                let preview = DisplayTraversalGeometry(
                    source: petScreenFrame,
                    destination: mouseScreenFrame,
                    sourceSpace: activeDesktopIndex,
                    destinationSpace: 0,
                    scale: scaleFactor,
                    preferredGlobalPoint: mouseLoc
                )
                targetSpaceIndex = activeDesktopIndex
                targetX = preview.departureX
                if time - lastCrossScreenNotifyTime > 0.02 {
                    lastCrossScreenNotifyTime = time
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.crossDisplayDepartureGeometry == nil else { return }
                        self.onMouseDetectedOnDifferentScreen?()
                    }
                }
            }
        } else {
            // Fallback if cursor is temporarily between screen rects
            localX = min(max(mouseLoc.x - petScreenFrame.minX, 0), screenWidth)
            targetX = CGFloat(targetSpaceIndex) * screenWidth + localX
        }

        // Clear entry corridor protection once the pet has arrived inside the destination screen.
        if let entry = crossDisplayEntryGeometry,
           !entry.isInEntryCorridor(
               characterWorldX: characterNode.position.x,
               characterY: characterNode.position.y
           ) {
            crossDisplayEntryGeometry = nil
        }

        // Check if a notification is showing and the user's cursor is in the pet's neck/head
        // region or the notification message bubble/card region.
        let inAttentionZone = checkMouseInAttentionInteractionZone(
            mouseScreenLocation: mouseLoc,
            petScreenFrame: petScreenFrame,
            screenWidth: screenWidth,
            scaleFactor: scaleFactor
        )
        isMouseInAttentionZone = inAttentionZone

        if inAttentionZone {
            // Freeze pet movement and suppress all mouse reactions while the user is hovering
            // or clicking in the neck region or notification / chat message bubble!
            if isWalkingToSit {
                isWalkingToSit = false
                scriptedSitCornerX = nil
            }
            if autonomousDestinationX != nil && !automationActive {
                autonomousDestinationX = nil
                autonomousTargetWindowID = nil
                autonomousWallSitOnArrival = false
                isStepAsideMoveActive = false
            }
            if isPerformingMouseBehavior {
                stopAllMouseBehaviors()
            }
            clearMouseHistory()
            lastActivityTime = time
        }

        // Freeze mouse-chasing when user's cursor is interacting inside the Quick Chat panel
        // so the pet never runs on top of the chat input box or confirmation buttons!
        let inQuickChatPanel: Bool = {
            guard let chatRect = quickChatPanelScreenFrame, chatRect.width > 10, chatRect.height > 10 else {
                return false
            }
            return chatRect.insetBy(dx: -16, dy: -16).contains(mouseLoc)
        }()

        // Update mouse position history for velocity tracking (PRIORITY 2 system) and record
        // smoothed breadcrumb waypoints so the pet follows the path the mouse draws across windows.
        if !inAttentionZone && !isAgentWorking && !inQuickChatPanel {
            updateMouseHistory(position: CGPoint(x: targetX, y: localMouseY), time: time)
            if crossDisplayDepartureGeometry == nil && !isCompletingSpaceSprint && !isWalkingToSit && !isReadingAttention {
                recordMousePathWaypoint(worldX: targetX, localY: localMouseY, time: time, scaleFactor: scaleFactor)
            }
        }

        // Critical: when departing across displays or walking to the exact desktop-edge sit spot,
        // do NOT stop at the 20*scale mouse deadzone (which left a +34px floating gap from the edge!).
        let threshold: CGFloat
        if crossDisplayDepartureGeometry != nil {
            threshold = 0.5
        } else if isWalkingToSit {
            threshold = 1.5
        } else {
            threshold = PetConfig.mouseDeadZoneRadius * scaleFactor
        }

        let effectiveTargetX: CGFloat
        let activePathTargetY: CGFloat
        let hasIntermediateWaypoint: Bool
        if inAttentionZone || (isReadingAttention && crossDisplayDepartureGeometry == nil) {
            effectiveTargetX = characterNode.position.x
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else if crossDisplayDepartureGeometry != nil {
            effectiveTargetX = targetX
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else if isDancing || isHoldingForReaction || (isObeyingSit && (isSitting || isPlayingSitDown)) {
            // Finish what the user asked for before following the cursor again.
            effectiveTargetX = characterNode.position.x
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else if isWalkingToSit, let corner = scriptedSitCornerX {
            effectiveTargetX = corner
            activePathTargetY = 0
            hasIntermediateWaypoint = false
        } else if let autoX = autonomousDestinationX, !isCompletingSpaceSprint {
            effectiveTargetX = autoX
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else if isAgentWorking || inQuickChatPanel {
            // Stay calm and out of the way while an agent works or while user interacts with Quick Chat!
            effectiveTargetX = characterNode.position.x
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else if isCompletingSpaceSprint {
            effectiveTargetX = targetX
            activePathTargetY = localMouseY
            hasIntermediateWaypoint = false
        } else {
            let resolved = resolveActiveMousePathTarget(
                liveWorldX: targetX,
                liveLocalY: localMouseY,
                time: time,
                scaleFactor: scaleFactor,
                threshold: threshold
            )
            effectiveTargetX = resolved.targetX
            activePathTargetY = resolved.targetY
            hasIntermediateWaypoint = resolved.hasIntermediateWaypoint
        }

        let currentX = characterNode.position.x
        let dx = effectiveTargetX - currentX
        
        // Normalize distance for logic checks (use full remaining distance to the live cursor when
        // trailing intermediate waypoints so gait choice never stutters down to slow walk mid-path).
        let remainingPathDistance = hasIntermediateWaypoint ? max(abs(dx), abs(targetX - currentX)) : abs(dx)
        let effectiveDistance = remainingPathDistance / scaleFactor
        
        // Edge Detection - Check if character walked off window top
        // This must run EVERY frame, not just when moving
        // Edge Detection - Check if character walked off window top
        // This must run EVERY frame, not just when moving
        if isOnWindowTop, let window = currentSupportWindow {
            // 1. Poll for Window Movement
            if time - lastWindowPollTime > windowPollInterval {
                lastWindowPollTime = time
                
                let winID = window.id
                // Use a dedicated serial queue or check if we are already polling?
                // For simplicity, just dispatch. Throttling handles overload.
                DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                    let fetched = MacPetEnvironment.shared.getWindow(id: winID)
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.isOnWindowTop,
                              self.currentSupportWindow?.id == winID,
                              let lastFrame = self.lastSupportWindowFrame else { return }

                        guard let newWindow = fetched,
                              newWindow.isVisible && !newWindow.isMinimized && !newWindow.isHidden,
                              self.windowTopAllowsClimbing(newWindow) else {
                            // Support window was closed, minimized, maximized/fullscreened, or moved to another Space:
                            // release cleanly into gravity fall instead of teleporting up into the menu bar.
                            if self.isWallSitting || self.isPlayingWallSitTransition {
                                self.wallSitAnimation?.stop()
                                self.isWallSitting = false
                                self.isPlayingWallSitTransition = false
                                self.isStandingUp = false
                            }
                            self.isOnWindowTop = false
                            self.currentSupportWindow = nil
                            self.lastSupportWindowFrame = nil
                            self.startFalling()
                            return
                        }

                        // Check for movement
                        let dx = newWindow.frame.x - lastFrame.x
                        let dy = newWindow.frame.y - lastFrame.y

                        if hypot(dx, dy) > 260.0 {
                            // Window jumped dramatically (e.g. snapped, tiled, or maximized): release cleanly
                            // into a fall instead of teleporting the pet across the screen.
                            if self.isWallSitting || self.isPlayingWallSitTransition {
                                self.wallSitAnimation?.stop()
                                self.isWallSitting = false
                                self.isPlayingWallSitTransition = false
                                self.isStandingUp = false
                            }
                            self.isOnWindowTop = false
                            self.currentSupportWindow = nil
                            self.lastSupportWindowFrame = nil
                            self.startFalling()
                            return
                        }

                        if dx != 0 || dy != 0 {
                            // Apply delta to character
                            // Native window Y increases downward; SceneKit Y increases upward.
                            // If window moves DOWN (+dy), Character should move DOWN (-dy)
                            self.characterNode.position.x += dx
                            self.characterNode.position.y -= dy

                            // Update tracking
                            self.lastSupportWindowFrame = newWindow.frame
                            // Update current window reference so edge detection uses new frame
                            self.currentSupportWindow = newWindow
                        }
                    }
                }
            }

            // 2. Edge Detection (use updated window frame if available)
            // We use the latest known frame from currentSupportWindow
            let winScreenFrame = screenFrameForWindow(window)
            if !isScreenFrame(winScreenFrame, sameAs: activeScreenFrame) {
                // Window belongs to a different physical screen: detach cleanly
                isOnWindowTop = false
                currentSupportWindow = nil
                lastSupportWindowFrame = nil
                startFalling()
            } else {
                let currentX = characterNode.position.x
                let winWorldX = windowWorldX(window)
                let winW = window.frame.w
                
                // Allow small buffer
                let buffer: CGFloat = 10.0 
                
                if currentX < winWorldX - buffer || currentX > winWorldX + winW + buffer {
                    // Walked off!
                    // If moving significantly, perform a safety jump
                    if abs(dx) > PetConfig.mouseDeadZoneRadius * scaleFactor {
                        performSafetyJump()
                    } else {
                        startFalling()
                    }
                }
            }
        }
        
        // Wall-sit vertical offset: frame-locked 1:1 to mixer progress & live window top Y (zero drift/slide)
        if isOnWindowTop,
           (isWallSitting || isPlayingWallSitTransition || isStandingUp),
           let window = currentSupportWindow,
           let wallOffset = wallSitAnimation?.updateVerticalOffset(deltaTime: deltaTime, scaleFactor: scaleFactor) {
            characterNode.position.y = windowTopSceneY(window) + wallOffset
        }

        // Climbing edge alignment: smoothly settle into exact vertical edge contact while turning
        // toward the wall and blending into the climb pose (eliminates SCNAction vs physics race).
        if isClimbing && isAligningToClimbEdge {
            climbAlignElapsed += deltaTime
            let t = CGFloat(min(max(climbAlignElapsed / max(climbAlignDuration, 0.001), 0), 1))
            let eased = 1.0 - (1.0 - t) * (1.0 - t)
            characterNode.position.x = climbAlignStartPosition.x + (climbAlignTargetPosition.x - climbAlignStartPosition.x) * eased
            characterNode.position.y = climbAlignStartPosition.y + (climbAlignTargetPosition.y - climbAlignStartPosition.y) * eased
            characterNode.position.z = 0
            if t >= 1.0 {
                characterNode.position = climbAlignTargetPosition
                isAligningToClimbEdge = false
                beginActiveWallClimbLoop()
            }
        }

        // Climbing pull-up: drive characterNode directly from exact mixer progress on the same frame
        // so hands and feet remain 1:1 locked to the window sill with zero SCNAction drift.
        if isClimbing && isPullingUpOverLedge {
            let p = CGFloat(climbingAnimation?.pullUpProgress ?? 0)
            let liftRatio = ClimbMotionGeometry.sampleLift(at: p)
            let forwardRatio = ClimbMotionGeometry.sampleForward(at: p)
            characterNode.position.x = pullUpStartPosition.x + (pullUpTargetPosition.x - pullUpStartPosition.x) * forwardRatio
            characterNode.position.y = pullUpStartPosition.y + (pullUpTargetPosition.y - pullUpStartPosition.y) * liftRatio
            characterNode.position.z = 0
        }

        // Climbing: physics update & window polling
        if isClimbing && !isPullingUpOverLedge && !isAligningToClimbEdge {
            updateClimbingPhysics(deltaTime: deltaTime, time: time)
        }

        // Rope climbing: frame-driven vertical travel locked 1:1 to `SurfaceContactGeometry.ropeClipSpeed`.
        if isClimbingRope {
            currentHorizontalSpeed = 0
            desiredYawAngle = 0
            if let win = currentSupportWindow {
                ropeClimbTargetY = windowTopSceneY(win)
            }
            if time >= ropeClimbSlipPauseUntil {
                let scaledRopeSpeed = PetConfig.ropeClimbSpeed * physicsScale
                let matchedRate = Float(SurfaceContactGeometry.playbackRate(
                    travelSpeed: scaledRopeSpeed,
                    clipSpeed: SurfaceContactGeometry.ropeClipSpeed,
                    scale: scaleFactor
                ))
                climbingRopeAnimation?.updateSpeed(matchedRate)
                characterNode.position.y += scaledRopeSpeed * CGFloat(deltaTime)
                if characterNode.position.y >= ropeClimbTargetY {
                    characterNode.position.y = ropeClimbTargetY
                    stopRopeClimbing()
                }
            } else {
                climbingRopeAnimation?.updateSpeed(0.12)
            }
        }
        
        // Climbing: poll for window movement or disappearance
        if isClimbing, let window = currentSupportWindow, time - lastWindowPollTime > windowPollInterval {
            lastWindowPollTime = time
            let winID = window.id
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let fetched = MacPetEnvironment.shared.getWindow(id: winID)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.isClimbing, self.currentSupportWindow?.id == winID,
                          let lastFrame = self.lastSupportWindowFrame else { return }
                    guard let newWindow = fetched,
                          newWindow.isVisible && !newWindow.isMinimized && !newWindow.isHidden,
                          self.windowTopAllowsClimbing(newWindow) else {
                        self.climbingAnimation?.stop()
                        self.isClimbing = false
                        self.isAligningToClimbEdge = false
                        self.isPullingUpOverLedge = false
                        self.isClimbTopReachedWaitingForCycle = false
                        self.pullUpAnchorHandIndex = nil
                        self.startFalling()
                        return
                    }
                    let dx = newWindow.frame.x - lastFrame.x
                    let dy = newWindow.frame.y - lastFrame.y
                    if hypot(dx, dy) > 260.0 {
                        self.climbingAnimation?.stop()
                        self.isClimbing = false
                        self.isAligningToClimbEdge = false
                        self.isPullingUpOverLedge = false
                        self.isClimbTopReachedWaitingForCycle = false
                        self.pullUpAnchorHandIndex = nil
                        self.startFalling()
                        return
                    }
                    if dx != 0 || dy != 0 {
                        self.handleWindowMovedWhileClimbing(newWindow: newWindow)
                    }
                }
            }
        }
        
        // Rope climbing: poll for window movement or disappearance
        if isClimbingRope, let window = currentSupportWindow, time - lastWindowPollTime > windowPollInterval {
            lastWindowPollTime = time
            let winID = window.id
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                let fetched = MacPetEnvironment.shared.getWindow(id: winID)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.isClimbingRope, self.currentSupportWindow?.id == winID,
                          let lastFrame = self.lastSupportWindowFrame else { return }
                    guard let newWindow = fetched,
                          newWindow.isVisible && !newWindow.isMinimized && !newWindow.isHidden,
                          self.windowTopAllowsClimbing(newWindow) else {
                        self.climbingRopeAnimation?.stopClimb()
                        self.isClimbingRope = false
                        self.startFalling()
                        return
                    }
                    let dx = newWindow.frame.x - lastFrame.x
                    let dy = newWindow.frame.y - lastFrame.y
                    if hypot(dx, dy) > 260.0 {
                        self.climbingRopeAnimation?.stopClimb()
                        self.isClimbingRope = false
                        self.startFalling()
                        return
                    }
                    if dx != 0 || dy != 0 {
                        self.handleWindowMovedWhileRopeClimbing(newWindow: newWindow)
                    }
                }
            }
        }
        
        // Gravity Logic
        if isFalling {
            // Apply gravity
            verticalVelocity += PetConfig.gravity * CGFloat(deltaTime)
            verticalVelocity = min(verticalVelocity, PetConfig.maxFallSpeed)
            
            let fallDist = verticalVelocity * CGFloat(deltaTime)
            let newY = characterNode.position.y - fallDist
            
            // Check for landing on windows
            var landingY: CGFloat? = nil
            var landingWindow: MacPetWindow? = nil
            
            let charWidth: CGFloat = PetConfig.collisionWidth * CGFloat(characterNode.scale.x)
            let charMinX = characterNode.position.x - charWidth/2
            let charMaxX = characterNode.position.x + charWidth/2
            
            for (id, node) in windowNodes {
                guard let box = node.geometry as? SCNBox else { continue }
                
                // Get absolute top Y of the physical surface
                let nodeTopY = node.position.y + box.height/2
                let nodeMinX = node.position.x - box.width/2
                let nodeMaxX = node.position.x + box.width/2
                
                // Horizontal buffer
                let buffer: CGFloat = 15.0
                
                if charMaxX > nodeMinX - buffer && charMinX < nodeMaxX + buffer {
                    // Check if we crossed the top edge
                    let oldY = characterNode.position.y
                    
                    // Interaction logic:
                    // 1. We must be falling (velocity > 0 downwards, handled by isFalling)
                    // 2. Prior Position >= Surface (or very close)
                    // 3. New Position <= Surface
                    if oldY >= nodeTopY - 5.0 && newY <= nodeTopY + 5.0 {
                        // We found a landing candidate
                        // Pick the highest one if multiple overlap (though rare for standard windows)
                        if landingY == nil || nodeTopY > landingY! {
                            landingY = nodeTopY
                            landingWindow = visibleWindowsSnapshot().first(where: { $0.id == id })
                        }
                    }
                }
            }
            
            if let targetY = landingY, let window = landingWindow {
                // Landed on window
                characterNode.position.y = targetY
                isFalling = false
                isSafetyJumping = false
                if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
                verticalVelocity = 0.0

                isOnWindowTop = true
                currentSupportWindow = window
                lastSupportWindowFrame = window.frame
            } else if isDroppingThroughBottomSeam, let departure = crossDisplayDepartureGeometry, departure.direction == .below {
                // Dropping through the bottom bezel into a lower display (e.g. Monitor -> iPad below):
                // do not clamp at y = 0; continue falling until departureY and then hand off!
                characterNode.position.y = newY
                if departure.hasDepartedSource(
                    characterWorldX: characterNode.position.x,
                    characterY: characterNode.position.y
                ) {
                    isDroppingThroughBottomSeam = false
                    isFalling = false
                    let completed = departure
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.crossDisplayDepartureGeometry == completed else { return }
                        self.onCrossDisplayDepartureCompleted?(completed)
                    }
                }
            } else if newY <= 0 {
                // Landed on ground
                let wasDropping = isDroppingThroughBottomSeam
                    || isLeapingToLowerDisplay
                    || (crossDisplayEntryGeometry?.direction == .below)
                    || (crossDisplayEntryGeometry?.isDepressedSeam == true)
                    || verticalVelocity > 350.0

                characterNode.position.y = 0
                isFalling = false
                isSafetyJumping = false
                isLeapingToLowerDisplay = false
                if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
                verticalVelocity = 0.0

                isOnWindowTop = false
                currentSupportWindow = nil
                lastSupportWindowFrame = nil

                // Superman landing impact (shockwave explosion + thunder audio impact)
                // when falling through a lower display seam or jumping down from an elevated monitor!
                if wasDropping {
                    triggerLandingImpact(playAudio: true)
                }
            } else {
                characterNode.position.y = newY
            }
        }

        // Vertical Cross-Display Departure (Upward climb to upper display or downward drop to lower display)
        if let departure = crossDisplayDepartureGeometry,
           departure.direction.isVertical,
           (departure.direction == .above || !isOnWindowTop),
           !isFalling,
           abs(dx) <= 1.0 {
            characterNode.position.x = departure.departureX
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }

            if departure.direction == .below {
                // Step off the bottom bezel of the upper display to fall into the lower display (e.g. Monitor -> iPad below).
                isDroppingThroughBottomSeam = true
                isFalling = true
                verticalVelocity = max(verticalVelocity, 340.0)
                if !isJumping {
                    jumpOverAnimation?.start()
                    isJumping = true
                }
                return
            } else if departure.direction == .above {
                // Climb continuously from the pet's current Y up to the top bezel in side profile,
                // with `climbingRopeAnimation` playback speed phase-locked 1:1 to `climbRate` so
                // every hand-pull matches the vertical travel distance (zero flying/gliding).
                isOnWindowTop = false
                currentSupportWindow = nil
                lastSupportWindowFrame = nil
                if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
                let speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
                let climbRate = 175.0 * physicsScale * speedMult
                let matchedAnimSpeed = Float(SurfaceContactGeometry.playbackRate(
                    travelSpeed: climbRate,
                    clipSpeed: SurfaceContactGeometry.ropeClipSpeed,
                    scale: scaleFactor
                ))

                if !isClimbingToUpperDisplay {
                    isClimbingToUpperDisplay = true
                    desiredYawAngle = 0
                    climbingRopeAnimation?.updateSpeed(matchedAnimSpeed)
                    climbingRopeAnimation?.startClimb(overlap: 0.22)
                } else {
                    climbingRopeAnimation?.updateSpeed(matchedAnimSpeed)
                }

                characterNode.position.y += climbRate * CGFloat(deltaTime)

                if departure.hasDepartedSource(
                    characterWorldX: characterNode.position.x,
                    characterY: characterNode.position.y
                ) {
                    climbingRopeAnimation?.stopClimb()
                    isClimbingToUpperDisplay = false
                    let completed = departure
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.crossDisplayDepartureGeometry == completed else { return }
                        self.onCrossDisplayDepartureCompleted?(completed)
                    }
                }
                return
            }
        }

        // Wall-Climb Departure to Elevated "Half-Up" Display
        if let departure = crossDisplayDepartureGeometry,
           departure.isElevatedSeam,
           !isOnWindowTop,
           !isFalling {
            let distToBezel = abs(characterNode.position.x - departure.departureX)
            if distToBezel <= 6.0 || isClimbingToElevatedDisplay {
                characterNode.position.x = departure.departureX
                if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                if isRunning { fastRunAnimation?.stop(); isRunning = false }
                if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }

                let speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
                let climbRate = 185.0 * physicsScale * speedMult

                if !isClimbingToElevatedDisplay {
                    isClimbingToElevatedDisplay = true
                    characterNode.eulerAngles.y = departure.movingRight ? .pi / 2 : -.pi / 2
                    climbingAnimation?.startLoop()
                    climbingAnimation?.updateClimbSpeed(travelSpeed: climbRate)
                } else {
                    climbingAnimation?.updateClimbSpeed(travelSpeed: climbRate)
                }

                characterNode.position.y += climbRate * CGFloat(deltaTime)

                if departure.hasDepartedSource(
                    characterWorldX: characterNode.position.x,
                    characterY: characterNode.position.y
                ) {
                    climbingAnimation?.stopLoop()
                    climbingAnimation?.playPullUp { }
                    isClimbingToElevatedDisplay = false
                    let completed = departure
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.crossDisplayDepartureGeometry == completed else { return }
                        self.onCrossDisplayDepartureCompleted?(completed)
                    }
                }
                return
            }
        }

        // Jump Departure from Elevated Display Down to Lower Display
        if let departure = crossDisplayDepartureGeometry,
           departure.isDepressedSeam,
           !isOnWindowTop,
           !isFalling {
            let distToBezel = abs(characterNode.position.x - departure.departureX)
            if distToBezel <= 16.0 {
                isLeapingToLowerDisplay = true
                isFalling = true
                verticalVelocity = max(verticalVelocity, 320.0)
                if !isJumping {
                    jumpOverAnimation?.start()
                    isJumping = true
                }
            }
        }
        
        // A runner needs a few steps to stop, also when the cursor is suddenly right here.
        let isSlowingDown = (isWalking || isSlowRunning || isRunning) && currentHorizontalSpeed > 55 * scaleFactor
            && !isPerformingMouseBehavior && !isHoldingForReaction && !isDancing && !isUsingPhone && !isMouseInAttentionZone
        // Small moves of the cursor are not worth walking for. The pet follows those with its eyes.
        let isJustFollowing = autonomousDestinationX == nil && !isWalkingToSit && !isCompletingSpaceSprint && !hasIntermediateWaypoint
            && crossDisplayDepartureGeometry == nil && crossDisplayEntryGeometry == nil && !isSafetyJumping
        let isOnItsWay = isUnderWay && heading * dx > 0
        if abs(dx) > (isJustFollowing && !isOnItsWay ? max(threshold, 50 * scaleFactor) : threshold) || isSlowingDown {
            isUnderWay = true
            // If standing up from sitting or wall-sitting, always finish the full stand-up animation first.
            if isStandingUp { return }

            // If halfway through sitting down and the user moves the mouse meaningfully, smoothly reverse
            // back to standing from the exact current pose instead of snapping or stalling.
            if isPlayingSitDown {
                let mouseMovedWhileSittingDown = sitStartTargetX == nil
                    || abs(targetX - sitStartTargetX!) > threshold * 1.35
                if mouseMovedWhileSittingDown {
                    _ = requestGracefulStandUp()
                }
                return
            }

            // If sitting or wall-sitting, play the real stand-up animation when mouse has moved
            // or when departing to another Space/display or roaming autonomously.
            if isSitting || isWallSitting || isPlayingWallSitTransition {
                let isDeparting = isCompletingSpaceSprint || crossDisplayDepartureGeometry != nil || autonomousDestinationX != nil
                let mouseMoved = isDeparting || sitStartTargetX == nil || abs(targetX - sitStartTargetX!) > threshold
                if mouseMoved {
                    _ = requestGracefulStandUp(
                        speedMultiplier: isDeparting ? 1.5 : 1.0,
                        descendWindowAfter: isDeparting && isOnWindowTop
                    )
                } else if isSitting {
                    sitStandAnimation?.holdSitPose()
                }
                return
            }
            
            let isAutonomousCasualWalk = autonomousDestinationX != nil
                && !isCompletingSpaceSprint
                && crossDisplayDepartureGeometry == nil
                && crossDisplayEntryGeometry == nil

            // First frame after stand-up: clear flag and fall straight through to normal movement so
            // gait selection, velocity ramping, and smooth crossfades run with zero double-start.
            if justStoodUp {
                justStoodUp = false
                justStoodUpFramesLeft = 0
                stopAllIdleAnimations(blendOutDuration: 0.15)
                stopAllMouseBehaviors(blendOutDuration: 0.15)
                lastActivityTime = time
                longIdleTriggered = false
                sitIdleTriggered = false
            }

            // PRIORITY 1: MOVEMENT ANIMATIONS - Always override idle animations

            // STRICT PRIORITY CHECK: If Climbing or Falling, IGNORE horizontal movement requests
            // This prevents "stuck at mid" issues where walk animation tries to override climb animation
            // EXCEPTION: Allow movement if Safety Jumping or departing across displays while descending from a window
            let allowFallingHorizontalTravel = isSafetyJumping
                || (crossDisplayDepartureGeometry != nil && !isDroppingThroughBottomSeam)
            guard !isClimbing && !isClimbingRope && (!isFalling || allowFallingHorizontalTravel) else {
                return
            }

            // Stop idle animations or mouse behaviors when beginning movement
            if isDancing {
                stopDance()
            }
            if isIdleBreathing || isLookingAround || isPerformingLongIdle || activeIdleStory != nil {
                stopAllIdleAnimations(blendOutDuration: 0.15)
            }
            if isPerformingMouseBehavior {
                stopAllMouseBehaviors(blendOutDuration: 0.15)
            }

            // Reset idle timers when this is ordinary user-driven movement.
            if !isWalkingToSit {
                lastActivityTime = time
                longIdleTriggered = false
                sitIdleTriggered = false
            }

            // Jump Logic: only jump when performing a window-ledge safety jump.
            // Desktop/Space and cross-display boundaries use continuous running/walking stride.
            let shouldBeJumping = isSafetyJumping
            if !shouldBeJumping {
                activeJumpBoundaryX = nil
            }
            
            // Clear `isCompletingSpaceSprint` once the pet gets within close deceleration range (`85 * scale`)
            // of the cursor on the destination desktop, or if the user starts walking to the sit corner.
            if isCompletingSpaceSprint && (isWalkingToSit || effectiveDistance <= 85) {
                isCompletingSpaceSprint = false
                spaceSprintSpeedBoost = 1.0
            }

            if shouldBeJumping {
                // JUMP OVER
                if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
                if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
                if isRunning { fastRunAnimation?.stop(); isRunning = false }
                
                if !isJumping {
                    jumpOverAnimation?.start(blendInDuration: 0.16)
                    isJumping = true
                }
            } else if isJumping {
                jumpOverAnimation?.stop()
                isJumping = false
                activeJumpBoundaryX = nil
            }

            // How much of a hurry there is depends on how far it is. Once under way the pet only ever picks up speed,
            // and slowing down is left to the last stretch.
            let isCalm = isWalkingToSit || isAutonomousCasualWalk
            let isCrossingDisplays = crossDisplayDepartureGeometry != nil || crossDisplayEntryGeometry != nil
            let wantedSpeed: CGFloat
            if isCalm {
                wantedSpeed = PetConfig.walkSpeed * 0.85
            } else if isUsingPhone {
                wantedSpeed = SurfaceContactGeometry.textingWalkSpeed
            } else if isCompletingSpaceSprint && effectiveDistance > 160 {
                wantedSpeed = PetConfig.runSpeed * spaceSprintSpeedBoost
            } else if isCrossingDisplays || effectiveDistance > 560 {
                wantedSpeed = PetConfig.runSpeed
            } else {
                wantedSpeed = effectiveDistance > 300 ? PetConfig.slowRunSpeed : PetConfig.walkSpeed
            }
            cruiseSpeed = isCalm || isUsingPhone ? wantedSpeed : max(cruiseSpeed, wantedSpeed)

            // Nobody turns round at full speed: stop first, then turn, then go.
            let speedBefore = currentHorizontalSpeed / scaleFactor, speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
            if speedBefore < 45 || isJumping { heading = dx > 0 ? 1 : -1 }
            let isGoingThere = heading * dx > 0 && abs(dx) > threshold
            smoothTurnTowardsMovement(dx: heading, deltaTime: deltaTime)
            if isJumping {
                currentHorizontalSpeed = PetConfig.jumpSpeed * scaleFactor * speedMult
            } else {
                // No slowing down at places the cursor only passed through, or at the edge of the screen.
                let isPassingThrough = crossDisplayDepartureGeometry != nil || isCompletingSpaceSprint || hasIntermediateWaypoint
                let room = isPassingThrough ? CGFloat.greatestFiniteMagnitude : max(abs(dx) - threshold, 0) / scaleFactor
                let facing = min(max((sin(characterNode.eulerAngles.y) * heading - 0.55) / 0.35, 0), 1)
                let pace = isOnWindowTop ? Pace.careful : .relaxed
                let speed = pace.speed(
                    after: CGFloat(deltaTime), from: speedBefore, top: isGoingThere ? cruiseSpeed * speedMult * facing : 0,
                    distance: room, endSpeed: 40
                )
                currentHorizontalSpeed = speed * scaleFactor
                wantedLean = lean(from: speedBefore, to: speed)
                if isUsingPhone {
                    if !isWalking {
                        textingAnimation?.stop()
                        textingWhileWalkingAnimation?.start(blendInDuration: 0.22)
                    }
                    textingWhileWalkingAnimation?.matchTravelSpeed(currentHorizontalSpeed)
                    stepLength = 1
                    gait = nil
                    isWalking = true
                    isSlowRunning = false
                    isRunning = false
                } else if speed < 8, facing < 0.5 {
                    // Turning on the spot: stand, and move the feet round one at a time.
                    if animationMixer.primaryClipID != "idle_breathing" { idleBreathingAnimation?.start(blendInDuration: 0.25) }
                    gait = nil
                    stepLength = 1
                    isWalking = false
                    isSlowRunning = false
                    isRunning = false
                } else {
                    showGait(at: speed, pace: pace)
                    isWalking = gait == .walk
                    isSlowRunning = gait == .jog
                    isRunning = gait == .run
                }
            }
            let moveDistance = currentHorizontalSpeed * CGFloat(deltaTime)

            // Check collision for next position.
            // During cross-display bezel departure/entry or same-display Space sprints across desktops,
            // bypass side-window collisions so windows on intermediate or destination desktops never trap the pet.
            let nextX = characterNode.position.x + moveDistance * heading
            let proposedPosition = SCNVector3(nextX, characterNode.position.y, characterNode.position.z)
            let isDepartingOnGround = crossDisplayDepartureGeometry != nil && !isOnWindowTop && !isFalling
            let isInBezelEntryCorridor = crossDisplayEntryGeometry?.isInEntryCorridor(
                characterWorldX: characterNode.position.x
            ) ?? false
            let bypassWindowSideCollision = isDepartingOnGround || isInBezelEntryCorridor || isCompletingSpaceSprint || isWalkingToSit
            let collisionWindowID = bypassWindowSideCollision ? nil : checkCollision(at: proposedPosition)

            if collisionWindowID == nil {
                if isGoingThere, moveDistance >= abs(dx) {
                    // Arrived
                    characterNode.position.x = effectiveTargetX
                } else {
                    characterNode.position.x += moveDistance * heading
                }
            } else if isWalkingToSit, let corner = scriptedSitCornerX, abs(characterNode.position.x - corner) <= threshold {
                // Within threshold of sit corner; snap to corner so next frame we hit the else branch and play sit-down
                characterNode.position.x = corner
            } else if let hitWindowID = collisionWindowID {
                // Blocked by rigid body — trigger Type 1 Wall-Edge Climbing when approaching a reachable side edge from outside.
                if !isWalkingToSit && !isCompletingSpaceSprint, let window = visibleWindowsSnapshot().first(where: { $0.id == hitWindowID }) {
                    let winWorldX = windowWorldX(window)
                    let winRightX = winWorldX + window.frame.w
                    let facingRight = dx > 0 // Face right (+X) to climb the left edge; face left (-X) to climb the right edge
                    let edgeTolerance = 26.0 * scaleFactor
                    let isOutsideApproachedEdge = facingRight
                        ? (characterNode.position.x <= winWorldX + edgeTolerance)
                        : (characterNode.position.x >= winRightX - edgeTolerance)

                    if !isOutsideApproachedEdge {
                        // Pet is already inside this window's horizontal footprint (e.g., window was dragged onto her):
                        // let her walk freely out instead of snapping backward to the far edge.
                        if moveDistance < abs(dx) {
                            characterNode.position.x += moveDistance * (dx > 0 ? 1 : -1)
                        } else {
                            characterNode.position.x = effectiveTargetX
                        }
                    } else {
                        // User intent check: Cursor must be directed at or past the window obstacle
                        let wantsToClimb = facingRight ? (effectiveTargetX >= winWorldX - 15) : (effectiveTargetX <= winRightX + 15)

                        if !isClimbing && !isCompletingSpaceSprint && climbingStamina > 10 && wantsToClimb && windowEdgeAllowsClimbing(window, facingRight: facingRight) {
                            let shouldWallSitAfter = self.autonomousWallSitOnArrival
                            self.autonomousDestinationX = nil
                            self.autonomousTargetWindowID = nil
                            self.autonomousWallSitOnArrival = false
                            self.isStepAsideMoveActive = false
                            startClimbing(window: window, facingRight: facingRight) { [weak self] in
                                guard let self else { return }
                                if shouldWallSitAfter, self.isOnWindowTop {
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                                        guard let self, self.isOnWindowTop, !self.isWalking, !self.isRunning else { return }
                                        self.triggerWallSit()
                                    }
                                }
                            }
                        } else {
                            currentHorizontalSpeed = 0
                        }
                    }
                } else {
                    // Hit an un-climbable obstacle while roaming autonomously; clear autonomous target
                    autonomousDestinationX = nil
                    autonomousTargetWindowID = nil
                    autonomousWallSitOnArrival = false
                    isStepAsideMoveActive = false
                }
            }

            // Rope Climbing Trigger Logic
            // Check if there is a window directly above us within reach (disabled during space sprints)
            if !bypassWindowSideCollision && !isCompletingSpaceSprint && !isClimbing && !isClimbingRope && !isJumping && !isFalling {
                checkForOverheadWindow(preferredLocalY: activePathTargetY)
            }

            // Clamp to world bounds (respecting cross-display departure/entry or Space entry lead-in margins)
            clampCharacterWorldX()

            // Update chat bubble direction based on character position

            // If we have finished running into the source display's horizontal bezel, notify AppDelegate to hand off.
            if let departure = crossDisplayDepartureGeometry,
               departure.direction.isHorizontal,
               !isOnWindowTop && !isFalling,
               departure.hasDepartedSource(
                   characterWorldX: characterNode.position.x,
                   characterY: characterNode.position.y
               ) {
                let completed = departure
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.crossDisplayDepartureGeometry == completed else { return }
                    self.onCrossDisplayDepartureCompleted?(completed)
                }
            }
        } else {
            // If cross-display horizontal departure already reached the bezel, complete handoff immediately.
            if let departure = crossDisplayDepartureGeometry,
               departure.direction.isHorizontal,
               !isOnWindowTop && !isFalling,
               departure.hasDepartedSource(
                   characterWorldX: characterNode.position.x,
                   characterY: characterNode.position.y
               ) {
                let completed = departure
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.crossDisplayDepartureGeometry == completed else { return }
                    self.onCrossDisplayDepartureCompleted?(completed)
                }
                return
            }

            // Not moving - check for mouse behaviors and idle animations
            currentHorizontalSpeed = 0
            cruiseSpeed = 0
            stepLength = 1
            gait = nil
            isUnderWay = false
            isCompletingSpaceSprint = false
            spaceSprintSpeedBoost = 1.0
            if autonomousDestinationX != nil {
                autonomousDestinationX = nil
                autonomousTargetWindowID = nil
                isStepAsideMoveActive = false
                if autonomousWallSitOnArrival, isOnWindowTop, !isWallSitting {
                    autonomousWallSitOnArrival = false
                    triggerWallSit(targetX: targetX)
                    return
                }
                autonomousWallSitOnArrival = false
            }
            // Clear movement state flags (leave clips alive in mixer so the incoming idle/phone/sit clip crossfades cleanly)
            let wasMoving = isWalking || isRunning || isSlowRunning || isJumping
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if isJumping { jumpOverAnimation?.stop(); isJumping = false }
            
            // Double-check: If any movement animation is still active or falling, don't play other animations
            if isWalking || isRunning || isSlowRunning || isJumping || isClimbing || isClimbingRope || isFalling {
                return
            }

            // CRITICAL: Never let `holdSitPose()` interrupt an in-progress stand-up when the cursor
            // moves back within `threshold` of the pet, or `isStandingUp` would deadlock!
            if isStandingUp { return }
            if justStoodUp {
                justStoodUp = false
                justStoodUpFramesLeft = 0
            }

            // Playing sit-down animation (rotate + stand→sit); smoothly reverse if user moves mouse
            if isPlayingSitDown {
                let mouseMovedWhileSittingDown = !isObeyingSit && sitStartTargetX != nil
                    && abs(targetX - sitStartTargetX!) > threshold * 1.35
                if mouseMovedWhileSittingDown {
                    _ = requestGracefulStandUp()
                }
                return
            }
            
            // Arrived at sit corner: settle to the exact head-on-edge X (<= 1.5px), turn into room while sitting down
            if isWalkingToSit, let corner = scriptedSitCornerX, abs(characterNode.position.x - corner) <= threshold {
                scriptedSitCornerX = nil
                isWalkingToSit = false
                isPlayingSitDown = true
                characterNode.position.x = corner
                if isIdleBreathing { idleBreathingAnimation?.stop(); isIdleBreathing = false }
                sitStartTargetX = targetX
                desiredYawAngle = CGFloat.pi / 2
                sitStandAnimation?.startStandToSit { [weak self] in
                    guard let self = self, self.isPlayingSitDown else { return }
                    self.isSitting = true
                    self.isPlayingSitDown = false
                }
                return
            }
            
            // While sitting, keep seated pose cleanly without spamming SceneKit
            if isSitting {
                sitStandAnimation?.holdSitPose()
                return
            }
            
            // While wall-sitting, keep re-applying the wall-sit pose and skip other idle animations
            if isWallSitting {
                return
            }
            if isPlayingWallSitTransition { return }
            
            // PRIORITY 1.5: PHONE INTERACTION
            if isUsingPhone {
                 // Smoothly turn front-facing when stationary with the phone, and resume texting pose if we just stopped walking.
                 desiredYawAngle = 0
                 if wasMoving {
                     textingAnimation?.performRandom(blendInDuration: 0.24)
                 }
                 return
            }

            // PRIORITY 1.6: DANCE ANIMATIONS
            if isDancing {
                desiredYawAngle = 0
                return
            }

            // PRIORITY 1.8: NOTIFICATION NECK / MESSAGE BUBBLE INTERACTION ZONE
            if isMouseInAttentionZone {
                if !isIdleBreathing && !isLookingAround && !isPerformingLongIdle {
                    isIdleBreathing = true
                    idleBreathingAnimation?.start(blendInDuration: 0.28)
                }
                return
            }

            // PRIORITY 2: MOUSE BEHAVIORS & OVERHEAD ROPE CLIMBING
            // Allow triggering Type 2 rope climbing even while standing underneath a high floating window
            // when the user points the cursor up onto/above that overhead window.
            if !isMouseInAttentionZone && !isReadingAttention && !isVoiceChatActive && !isDancing
                && !isSitting && !isWallSitting && !isWalkingToSit && !isCompletingSpaceSprint
                && crossDisplayDepartureGeometry == nil && crossDisplayEntryGeometry == nil {
                checkForOverheadWindow(preferredLocalY: activePathTargetY)
                if isClimbingRope {
                    return
                }
            }

            if !isPerformingMouseBehavior {
                checkMouseBehaviors(mousePos: CGPoint(x: targetX, y: localMouseY), time: time, screenSize: safeSize)
            }
            
            // PRIORITY 3: IDLE ANIMATIONS - Only play when not moving and no mouse behaviors
            if isPerformingMouseBehavior {
                return
            }
            
            let idleTime = time - lastActivityTime
            updateIdleBreathingEnergy(for: idleTime)

            // Start idle breathing if not already playing and no other idle animation is active
            if !isIdleBreathing && !isLookingAround && !isPerformingLongIdle {
                isIdleBreathing = true
                idleBreathingAnimation?.start(blendInDuration: wasMoving ? 0.26 : PetConfig.transitionDuration)
            }

            if nextIdleStoryTime == 0 {
                scheduleNextIdleStory(after: time)
            }
            
            // Check for sit idle (user-configurable): walk smoothly to the exact head-leaning-on-edge X
            let sitTimeout = PetSettings.shared.sitIdleTimeoutSeconds
            if idleTime >= sitTimeout && !sitIdleTriggered && !isSitting && !isWalkingToSit
                && !isOnWindowTop && !isClimbing && !isFalling {
                sitIdleTriggered = true
                isWalkingToSit = true
                let currentSpaceIndex = Int(floor(characterNode.position.x / max(screenWidth, 1)))
                let sitOffset = PetConfig.sitDistanceFromLeftEdge * scaleFactor
                scriptedSitCornerX = CGFloat(currentSpaceIndex) * screenWidth + min(sitOffset, screenWidth * 0.25)
                if isIdleBreathing { idleBreathingAnimation?.stop(); isIdleBreathing = false }
                longIdleTriggered = true // Prevent stretch/yawn from firing this cycle
                return
            }
            
            // Check for wall sit (10s): transition from standing on window top to sit
            if idleTime >= PetConfig.wallSitTimeout && isOnWindowTop && !isWallSitting && !isPlayingWallSitTransition && !isClimbing && !isFalling && currentSupportWindow != nil {
                triggerWallSit(targetX: targetX)
                return
            }
            
            // Connected idle stories advance via exact mixer completion callbacks (zero timer drift).
            if activeIdleStory == nil && time >= nextIdleStoryTime && !sitIdleTriggered && !isWalkingToSit && !isSitting {
                beginIdleStory(at: time)
            }
        }
        
        // Always update chat bubble position to keep it aligned with character
        
        // Recover stamina when not climbing
        recoverStamina(deltaTime: deltaTime)
    }
    
    private func loadAssetImage(_ fileName: String) -> NSImage? {
        if let image = NSImage(named: fileName) { return image }
        let nsName = fileName as NSString
        let path = Bundle.main.path(
            forResource: nsName.deletingPathExtension,
            ofType: nsName.pathExtension,
            inDirectory: PetConfig.assetsDirectory
        )
        guard let path else { return nil }
        return NSImage(contentsOfFile: path)
    }

    private func applyCharacterMaterial(_ material: SCNMaterial) {
        if let diffuse = loadAssetImage(PetConfig.diffuseTexture) ?? loadAssetImage(PetConfig.originalDiffuseTexture) {
            material.diffuse.contents = diffuse
        }
        material.multiply.contents = nil
        // Mixamo DAE marks the color map as RGB_ZERO transparency and also
        // binds spec/bump. Clear those or she renders as a cyan ghost.
        material.transparent.contents = nil
        material.transparency = 1
        material.specular.contents = nil
        material.emission.contents = nil
        material.normal.contents = loadAssetImage(PetConfig.normalTexture)
        material.normal.intensity = 0.8
        material.metalness.contents = NSNumber(value: 0)
        material.roughness.contents = loadAssetImage(PetConfig.roughnessTexture) ?? NSNumber(value: 0.74)
        material.ambient.contents = NSColor.white
        material.lightingModel = .physicallyBased
        material.blendMode = .replace
        material.isDoubleSided = true
        material.writesToDepthBuffer = true
        Wardrobe.shared.attach(to: material, of: .jackie)
    }

    private func setupSceneContent() {
        // Force texture binding and add to characterNode
        scene.rootNode.enumerateChildNodes { node, _ in
            if let material = node.geometry?.firstMaterial {
                applyCharacterMaterial(material)
            }
            node.castsShadow = true
        }
        
        // Move all character geometry/skeleton children into `characterVisualNode` inside `characterNode`
        // so pixel-perfect foot grounding & Hips XZ stabilization never fight world physics coordinates.
        let children = scene.rootNode.childNodes
        for child in children {
            characterVisualNode.addChildNode(child)
        }
        characterNode.addChildNode(characterVisualNode)
        scene.rootNode.addChildNode(characterNode)

        // Calibrate bind-pose sole contact points & Hips reference before any animations attach.
        characterVisualNode.enumerateChildNodes { node, _ in node.removeAllAnimations() }
        if let hips = characterVisualNode.childNode(withName: "mixamorig_Hips", recursively: true)
            ?? characterVisualNode.childNode(withName: "Hips", recursively: true) {
            cachedHipsNode = hips
            let bindHips = hips.convertPosition(SCNVector3Zero, to: characterVisualNode)
            bindHipsXZ = CGPoint(x: CGFloat(bindHips.x), y: CGFloat(bindHips.z))
        }
        bodyParts = [("mixamorig_Head", 14), ("mixamorig_Hips", 10), ("mixamorig_Spine2", 10)].compactMap { name, radius in
            characterVisualNode.childNode(withName: name, recursively: true).map { ($0, radius) }
        }
        gaze = Gaze(body: characterVisualNode)
        characterVisualNode.enumerateChildNodes { node, stop in
            guard node.skinner != nil else { return }
            Wardrobe.shared.attachAccessories(to: node)
            cast = Cast(first: node)
            solidBody = cast?.solid(.jackie)
            if Wardrobe.shared.figure.hasOwnBody {
                // Someone else was on last time.
                node.isHidden = true
                DispatchQueue.main.async { Wardrobe.shared.choose(Wardrobe.shared.figure, hurries: true) }
            }
            stop.pointee = true
        }
        if let right = Limb(in: characterVisualNode, upper: "mixamorig_RightArm", lower: "mixamorig_RightForeArm", end: "mixamorig_RightHand"),
           let left = Limb(in: characterVisualNode, upper: "mixamorig_LeftArm", lower: "mixamorig_LeftForeArm", end: "mixamorig_LeftHand") {
            arms = (right, left)
        }
        soleSamples.removeAll()
        for name in ["mixamorig_LeftFoot", "mixamorig_LeftToe_End", "mixamorig_RightFoot", "mixamorig_RightToe_End"] {
            guard let bone = characterVisualNode.childNode(withName: name, recursively: true) else { continue }
            var projected = bone.convertPosition(SCNVector3Zero, to: characterVisualNode)
            projected.y = 0
            let localSolePoint = bone.convertPosition(projected, from: characterVisualNode)
            soleSamples.append((bone: bone, localSolePoint: localSolePoint))
        }
        firstSoles = soleSamples
        footPlanter = FootPlanter(body: characterVisualNode, soles: soleSamples)
        cachedClimbHands = ["mixamorig_LeftHandMiddle1", "mixamorig_RightHandMiddle1"].compactMap {
            characterVisualNode.childNode(withName: $0, recursively: true)
        }
        
        // Add Kinematic Physics Body to Character
        let charShape = SCNPhysicsShape(geometry: SCNCapsule(capRadius: 16, height: 80), options: nil)
        characterNode.physicsBody = SCNPhysicsBody(type: .kinematic, shape: charShape)
        characterNode.physicsBody?.categoryBitMask = 1 // Category 1: Character
        characterNode.physicsBody?.collisionBitMask = 2 | 4 // Collides with Windows (2) and Floor (4 if set)
        
        lighting = PetLighting(scene: scene)

        // --- Floor Setup ---
        // --- Floor Setup ---
        // Replaced SCNFloor with SCNPlane to avoid "Pass FloorPass is not linked to the rendering graph" error
        // Using SCNPlane + Lambert material is much lighter than SCNFloor
        let floorGeometry = SCNPlane(width: 50000, height: 50000)
        let floorMaterial = SCNMaterial()
        floorMaterial.diffuse.contents = NSColor.white.withAlphaComponent(0.2)
        floorMaterial.isDoubleSided = true
        floorMaterial.lightingModel = .lambert
        floorMaterial.specular.contents = NSColor.black // No specular reflection
        floorGeometry.materials = [floorMaterial]
        
        let floorNode = SCNNode(geometry: floorGeometry)
        floorNode.eulerAngles.x = -.pi / 2
        floorNode.position = SCNVector3(0, 0, 0)
        
        // Mark as rigid surface for physics interactions
        floorNode.name = "rigidSurface"
        floorNode.physicsBody = SCNPhysicsBody(type: .static, shape: nil)
        
        scene.rootNode.addChildNode(floorNode)
    }

    /// Single reusable overlay camera; updating position/scale avoids creating nodes on every desktop switch (reduces lag).
    private var overlayCameraNode: SCNNode?
    /// Dedicated orthographic cameras per native `ManagedSpaceID` so every Space on the active display
    /// (regular Desktops AND native Fullscreen Spaces) renders its own slice `[i * W, (i + 1) * W]`
    /// of the shared continuous 3D scene simultaneously — turning all Spaces into one continuous open track.
    private var spaceCameraNodes: [Int: SCNNode] = [:]

    /// Returns or updates a dedicated orthographic camera anchored to `desktopIndex`'s slice
    /// `[desktopIndex * W, (desktopIndex + 1) * W]` for `spaceID`.
    func getOrUpdateSpaceCamera(spaceID: Int, desktopIndex: Int, screenSize: CGSize) -> SCNNode {
        let w = max(1, screenSize.width)
        let h = max(1, screenSize.height)
        let centerX = (w * CGFloat(desktopIndex)) + (w / 2)
        if let existing = spaceCameraNodes[spaceID] {
            existing.position = SCNVector3(centerX, h / 2, 400)
            if let cam = existing.camera {
                cam.orthographicScale = Double(h / 2)
            }
            return existing
        }
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = Double(h / 2)
        camera.zNear = 1
        camera.zFar = 2000
        let node = SCNNode()
        node.camera = camera
        node.position = SCNVector3(centerX, h / 2, 400)
        node.name = "spaceCamera_\(spaceID)"
        scene.rootNode.addChildNode(node)
        spaceCameraNodes[spaceID] = node
        return node
    }

    func removeSpaceCamera(spaceID: Int) {
        if let node = spaceCameraNodes.removeValue(forKey: spaceID) {
            node.removeFromParentNode()
        }
    }

    func removeAllSpaceCameras() {
        for (_, node) in spaceCameraNodes {
            node.removeFromParentNode()
        }
        spaceCameraNodes.removeAll()
    }

    /// Returns the overlay camera node, creating it once and updating position/scale for the current desktop/size.
    /// Reusing one node avoids leaking cameras on every space change and keeps transitions smooth.
    func getOrUpdateOverlayCamera(desktopIndex: Int, screenSize: CGSize) -> SCNNode {
        cameraDesktopIndex = desktopIndex
        let w = max(1, screenSize.width)
        let h = max(1, screenSize.height)
        if let existing = overlayCameraNode {
            existing.position = SCNVector3((w * CGFloat(desktopIndex)) + (w / 2), h / 2, 400)
            if let cam = existing.camera {
                cam.orthographicScale = Double(h / 2)
            }
            return existing
        }
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = Double(h / 2)
        camera.zNear = 1
        camera.zFar = 2000
        let node = SCNNode()
        node.camera = camera
        let centerX = (w * CGFloat(desktopIndex)) + (w / 2)
        node.position = SCNVector3(centerX, h / 2, 400)
        node.name = "overlayCamera"
        scene.rootNode.addChildNode(node)
        overlayCameraNode = node
        return node
    }

    // Factory method for per-desktop cameras (kept for any non-overlay use; overlay should use getOrUpdateOverlayCamera).
    func makeCameraNode(for desktopIndex: Int, screenSize: CGSize) -> SCNNode {
        return getOrUpdateOverlayCamera(desktopIndex: desktopIndex, screenSize: screenSize)
    }

    /// Reusable secondary camera node for `portalOverlayWindow` on the destination display/Space.
    /// Views `scene` from directly across the active seam so the emerging half of the pet renders
    /// on the destination screen/Space at the exact same instant the departing half renders on the source.
    private var portalCameraNode: SCNNode?

    func getOrUpdatePortalCamera(centerX: CGFloat, centerY: CGFloat, screenSize: CGSize) -> SCNNode {
        let h = max(1, screenSize.height)
        if let existing = portalCameraNode {
            existing.position = SCNVector3(centerX, centerY, 400)
            if let cam = existing.camera {
                cam.orthographicScale = Double(h / 2)
            }
            return existing
        }
        let camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = Double(h / 2)
        camera.zNear = 1
        camera.zFar = 2000
        let node = SCNNode()
        node.camera = camera
        node.position = SCNVector3(centerX, centerY, 400)
        node.name = "portalOverlayCamera"
        scene.rootNode.addChildNode(node)
        portalCameraNode = node
        return node
    }
    
    private func setupAnimations() {
        let mixer = animationMixer
        let groundedOneShot = PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)

        walkingAnimation = WalkingAnimation.setup(for: characterVisualNode, mixer: mixer)
        fastRunAnimation = FastRunAnimation.setup(for: characterVisualNode, mixer: mixer)
        slowRunAnimation = SlowRunAnimation.setup(for: characterVisualNode, mixer: mixer)
        lookAroundAnimation = LookAroundAnimation.setup(for: characterVisualNode, mixer: mixer)
        idleBreathingAnimation = IdleBreathingAnimation.setup(for: characterVisualNode, mixer: mixer)
        armStretchAnimation = ArmStretchAnimation.setup(for: characterVisualNode, mixer: mixer)
        neckStretchAnimation = NeckStretchAnimation.setup(for: characterVisualNode, mixer: mixer)
        yawnAnimation = YawnAnimation.setup(for: characterVisualNode, mixer: mixer)

        idleLookingPlayers = mixer.registerClip(id: idleLookingClipID, fileName: PetConfig.idleLookingAnimationFile, config: groundedOneShot)
        neutralIdlePlayers = mixer.registerClip(id: neutralIdleClipID, fileName: PetConfig.neutralIdleAnimationFile, config: groundedOneShot)
        boredIdlePlayers = mixer.registerClip(id: boredIdleClipID, fileName: PetConfig.boredIdleAnimationFile, config: groundedOneShot)
        thinkingIdlePlayers = mixer.registerClip(id: thinkingIdleClipID, fileName: PetConfig.thinkingIdleAnimationFile, config: groundedOneShot)

        sitStandAnimation = SitStandAnimation.setup(for: characterVisualNode, mixer: mixer)
        jumpOverAnimation = JumpOverAnimation.setup(for: characterVisualNode, mixer: mixer)

        // Mouse Behavior Animations
        angryEmotionAnimation = AngryEmotionAnimation.setup(for: characterVisualNode, mixer: mixer)
        doubleHandWaveAnimation = DoubleHandWaveAnimation.setup(for: characterVisualNode, mixer: mixer)
        oneHandWaveAnimation = OneHandWaveAnimation.setup(for: characterVisualNode, mixer: mixer)
        pointingGestureAnimation = PointingGestureAnimation.setup(for: characterVisualNode, mixer: mixer)
        surpriseAnimation = SurpriseAnimation.setup(for: characterVisualNode, mixer: mixer)
        thoughtfulHeadNodPlayers = mixer.registerClip(id: thoughtfulHeadNodClipID, fileName: PetConfig.thoughtfulHeadNodAnimationFile, config: groundedOneShot)

        // Climbing & Wall-Sit Animations
        climbingAnimation = ClimbingAnimation.setup(for: characterVisualNode, mixer: mixer)
        climbingRopeAnimation = ClimbingRopeAnimation.setup(for: characterVisualNode, mixer: mixer)
        wallSitAnimation = WallSitAnimation.setup(for: characterVisualNode, mixer: mixer)

        // Chatting Animations
        bringPhoneToHandsAnimation = BringPhoneToHandsAnimation.setup(for: characterVisualNode, mixer: mixer)
        bringPhoneToPocketAnimation = BringPhoneToPocketAnimation.setup(for: characterVisualNode, mixer: mixer)
        textingAnimation = TextingAnimation.setup(for: characterVisualNode, mixer: mixer)
        textingWhileWalkingAnimation = WalkingAnimation.setup(
            for: characterVisualNode,
            mixer: mixer,
            animationFile: PetConfig.textingWhileWalkingAnimationFile,
            isFrontFacing: false
        )

        // Pet drop: falling crouch pose and standing recovery
        petDropFallingPlayers = mixer.registerClip(
            id: petDropFallingClipID,
            fileName: PetConfig.fallingFlatFreeAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .none, stabilizeHipsXZ: false)
        )
        petDropStandingPlayers = mixer.registerClip(
            id: petDropStandingClipID,
            fileName: PetConfig.afterFallingStandingAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )

        // These carry the body along, so they play on the spot while the controller moves the pet.
        for (id, file, grounding) in (KickClip.grounded + [.flying]).map({ ($0.id, $0.file, ClipGroundingMode.full) }) + [
            // In these the floor is where it should be, also while the feet are in the air.
            (LandingMove.roll.id, PetConfig.rollAnimationFile, .antiPenetrationOnly),
            (LandingMove.crouch.id, PetConfig.jumpLandingAnimationFile, .antiPenetrationOnly),
            (reelInClipID, PetConfig.reelInAnimationFile, .full),
            (Stomp.clipID, PetConfig.stompAnimationFile, .full),
            (hookReadyClipID, PetConfig.hookThrowAnimationFile, .full),
            (hookThrowClipID, PetConfig.hookThrowAnimationFile, .full),
        ] {
            _ = mixer.registerClip(
                id: id,
                fileName: file,
                config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: grounding, stabilizeHipsXZ: true)
            )
        }

        // Pre-warm landing impact frames and audio so playback is instant
        _ = LandingImpactAnimation.shared
    }
    
    private func startSequence(size: CGSize) {
        // This function is currently disabled and not used
        // Mouse following logic is used instead
    }
    
    // MARK: - Climbing Logic

    /// Shared minimum headroom above a window's titlebar so normal desktop windows are climbable
    /// while menu-bar-touching or maximized windows are skipped cleanly.
    private func requiredWindowTopHeadroom(scaleFactor: CGFloat) -> CGFloat {
        min(PetConfig.characterHeight * scaleFactor * 0.62, 128.0) + 32.0
    }
    
    /// `true` when the window top has sufficient headroom below the top edge of the device (screen / menu bar)
    /// so the character can climb and stand visibly on top without clipping off the menu bar.
    func windowTopAllowsClimbing(_ window: MacPetWindow) -> Bool {
        // Full-screen desktop windows cannot be climbed as their sides are the monitor bezels
        guard !isFullScreenOrMaximizedWindow(window) else { return false }

        let scaleFactor = CGFloat(max(0.05, characterNode.scale.y))
        let requiredHeadroom = requiredWindowTopHeadroom(scaleFactor: scaleFactor)

        let distFromTop = windowDistanceFromScreenTop(window)
        guard distFromTop >= requiredHeadroom else { return false }

        guard window.isVisible && !window.isMinimized && !window.isHidden else { return false }
        guard window.frame.w >= 120.0 && window.frame.h >= 60.0 else { return false }
        return true
    }

    /// `true` when the window edge has sufficient clearance from physical screen bezels / desktop seams
    /// so the pet only climbs on accessible window tabs / edges, never against device bezels or desktop seams.
    func windowEdgeAllowsClimbing(_ window: MacPetWindow, facingRight: Bool) -> Bool {
        guard windowTopAllowsClimbing(window) else { return false }
        let screenFrame = screenFrameForWindow(window)
        let minEdgeMargin: CGFloat = 24.0

        if facingRight {
            let leftBezelDistance = window.frame.x - screenFrame.origin.x
            guard leftBezelDistance >= minEdgeMargin else { return false }
        } else {
            let rightBezelDistance = (screenFrame.origin.x + screenFrame.width) - (window.frame.x + window.frame.w)
            guard rightBezelDistance >= minEdgeMargin else { return false }
        }
        return true
    }
    
    func startClimbing(window: MacPetWindow, facingRight: Bool, completion: @escaping () -> Void) {
        guard !isClimbing else { return }
        guard !isCompletingSpaceSprint else { return }
        guard windowEdgeAllowsClimbing(window, facingRight: facingRight) else { return }
        
        if isDancing { stopDance() }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
        if isClimbingRope { climbingRopeAnimation?.stopClimb(); isClimbingRope = false }
        
        autonomousClimbingCompletion = completion
        isClimbing = true
        isPullingUpOverLedge = false
        pullUpAnchorHandIndex = nil
        climbingCycleElapsed = 0.0
        isClimbTopReachedWaitingForCycle = false
        isFalling = false
        isSafetyJumping = false
        isOnWindowTop = false
        verticalVelocity = 0.0
        currentHorizontalSpeed = 0
        currentSupportWindow = window
        lastSupportWindowFrame = window.frame
        climbingFacingRight = facingRight
        climbingStartTime = CACurrentMediaTime()
        lastClimbingUpdate = climbingStartTime
        currentClimbHeight = 0
        
        // Orient smoothly towards the vertical window wall:
        // Left edge -> facing right (+pi/2); Right edge -> facing left (-pi/2)
        desiredYawAngle = facingRight ? .pi / 2 : -.pi / 2
        
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let winWorldX = windowWorldX(window)
        let scaledAlignmentOffset = PetConfig.climbingAlignmentOffset * scaleFactor
        let windowEdgeX = facingRight ? (winWorldX - scaledAlignmentOffset) : (winWorldX + window.frame.w + scaledAlignmentOffset)
        climbingBaseX = windowEdgeX
        
        // Keep vertical start smooth from current Y (never teleport upward to floating window bottom!)
        let targetStartY = characterNode.position.y + (PetConfig.climbStartYOffset * scaleFactor)
        let targetPosition = SCNVector3(windowEdgeX, targetStartY, 0)
        let distance = hypot(characterNode.position.x - windowEdgeX, characterNode.position.y - targetStartY)
        let targetYaw: CGFloat = facingRight ? .pi / 2 : -.pi / 2
        let yawDelta = abs(shortestAngleDelta(from: characterNode.eulerAngles.y, to: targetYaw))
        let posAlignDuration = distance < 2.0 ? 0.0 : min(0.12, TimeInterval(distance / 1100.0))
        let yawAlignDuration = yawDelta < 0.15 ? 0.0 : min(0.10, TimeInterval(yawDelta / 14.0))
        let alignDuration = max(posAlignDuration, yawAlignDuration)

        // Begin blending into the wall-grip pose immediately while sliding cleanly into exact edge contact.
        let windowTopY = windowTopSceneY(window)
        let scaledPullUpOffset = PetConfig.climbingPullUpOffset * scaleFactor
        let climbDistance = max(0, windowTopY - targetStartY - scaledPullUpOffset)
        totalClimbHeight = climbDistance

        if alignDuration <= 0.001 {
            characterNode.position = targetPosition
            isAligningToClimbEdge = false
            beginActiveWallClimbLoop()
        } else {
            isAligningToClimbEdge = true
            climbAlignStartPosition = characterNode.position
            climbAlignTargetPosition = targetPosition
            climbAlignElapsed = 0
            climbAlignDuration = alignDuration
            if climbDistance > 0 && !PetConfig.enableClimbStartAnimation {
                climbingState = .steady
                climbingAnimation?.startLoop(blendInDuration: 0.16)
            }
        }
    }

    private func beginActiveWallClimbLoop() {
        guard isClimbing, let window = currentSupportWindow else { return }
        let windowTopY = windowTopSceneY(window)
        let currentY = characterNode.position.y
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let scaledPullUpOffset = PetConfig.climbingPullUpOffset * scaleFactor
        let climbDistance = max(0, windowTopY - currentY - scaledPullUpOffset)

        totalClimbHeight = climbDistance
        currentClimbHeight = 0
        climbingStartTime = CACurrentMediaTime()
        lastClimbingUpdate = climbingStartTime

        if climbDistance <= 0 {
            stopClimbing { [weak self] in
                self?.autonomousClimbingCompletion?()
                self?.autonomousClimbingCompletion = nil
            }
            return
        }

        if PetConfig.enableClimbStartAnimation {
            climbingState = .starting
            climbingAnimation?.startClimb(
                overlap: PetConfig.climbStartOverlap,
                playbackSpeed: PetConfig.climbStartPlaybackSpeed
            ) { [weak self] in
                guard let self = self, self.isClimbing else { return }
                self.climbingState = .steady
                self.climbingAnimation?.startLoop(blendInDuration: PetConfig.climbStartOverlap)
            }
        } else {
            climbingState = .steady
            if animationMixer.primaryClipID != climbingAnimation?.midClipID {
                climbingAnimation?.startLoop(blendInDuration: 0.16)
            }
        }
    }
    
    func stopClimbing(completion: @escaping () -> Void) {
        guard isClimbing, let window = currentSupportWindow else { completion(); return }
        guard !isPullingUpOverLedge else { return }
        
        isAligningToClimbEdge = false
        isPullingUpOverLedge = true
        pullUpAnchorHandIndex = nil
        isClimbTopReachedWaitingForCycle = false
        climbingState = .pullingUp
        
        climbingAnimation?.stopLoop(fadeDuration: PetConfig.climbingPullUpBlendDuration)
        
        let winWorldX = windowWorldX(window)
        let isLeftEdge = climbingFacingRight
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        
        // Clamp landing depth safely inside narrow windows so she never overshoots off the opposite edge.
        let desiredDepth = PetConfig.climbingTopLandingDepth * scaleFactor
        let landingDepth = min(desiredDepth, max(24.0 * scaleFactor, window.frame.w * 0.42))
        let targetX = isLeftEdge ? (winWorldX + landingDepth) : (winWorldX + window.frame.w - landingDepth)
        let targetY = windowTopSceneY(window) + (PetConfig.climbingTopLandingYOffset * scaleFactor)
        
        pullUpStartPosition = characterNode.position
        pullUpTargetPosition = SCNVector3(targetX, targetY, 0)
        desiredYawAngle = isLeftEdge ? .pi / 2 : -.pi / 2
        
        // Drive `climbing-end-in-place.dae` through the mixer; `update()` samples `pullUpProgress`
        // every frame to apply `ClimbMotionGeometry` 1:1 with live hand-to-sill-to-foot contact.
        climbingAnimation?.endClimb(blendInDuration: PetConfig.climbingPullUpBlendDuration) { [weak self] in
            guard let self = self, self.isPullingUpOverLedge else { return }
            self.characterNode.position = self.pullUpTargetPosition
            self.isPullingUpOverLedge = false
            self.pullUpAnchorHandIndex = nil
            self.isClimbing = false
            self.isOnWindowTop = true
            self.climbingState = .none
            
            if let win = self.currentSupportWindow {
                self.lastSupportWindowFrame = win.frame
            }
            
            if !self.isWalking && !self.isRunning && !self.isSlowRunning {
                self.playIdleBreathing(blendInDuration: 0.30)
                self.desiredYawAngle = PetConfig.climbingWindowTopFacingAngle
            }
            
            completion()
        }
    }
    
    // MARK: - Rope Climbing Logic (Type 2: High Floating Overhead Windows)
    
    func checkForOverheadWindow(preferredLocalY: CGFloat? = nil) {
        // Never trigger rope climbing while shifting between desktops or already climbing
        guard !isCompletingSpaceSprint, !isClimbing, !isClimbingRope, !isFalling, !isJumping else { return }

        let mouseLoc = safeMouseLocation()
        let currentScreenFrameVal = self.activeScreenFrame
        guard currentScreenFrameVal.contains(mouseLoc) else { return }
        let localMouseY = preferredLocalY ?? (mouseLoc.y - currentScreenFrameVal.minY)
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        // Type 2 rope climbing is strictly for high floating windows ABOVE the pet's upper body
        // (lower reachable windows are handled by Type 1 vertical wall-edge climbing).
        let overheadMinBottomY = characterNode.position.y + PetConfig.characterHeight * 0.72 * scaleFactor
        let reachDistance: CGFloat = 560.0 * scaleFactor
        let charX = characterNode.position.x
        let myPID = ProcessInfo.processInfo.processIdentifier
        let windows = visibleWindowsSnapshot()
        
        for window in windows {
            if window.pid == myPID { continue }
            
            let winScreenFrame = screenFrameForWindow(window)
            if !isScreenFrame(winScreenFrame, sameAs: currentScreenFrameVal) { continue }
            guard windowTopAllowsClimbing(window) else { continue }
            
            let winWorldX = windowWorldX(window)
            let winW = window.frame.w
            let buffer = min(24.0 * scaleFactor, winW * 0.25)
            
            // Pet must be cleanly underneath the floating overhead window
            guard charX > winWorldX + buffer && charX < winWorldX + winW - buffer else { continue }
            
            let winBottomY = windowBottomSceneY(window)
            let winTopY = windowTopSceneY(window)
            // User intent: cursor must be pointing clearly up at/above this overhead window
            guard localMouseY > winBottomY + 20.0 else { continue }
            guard winBottomY >= overheadMinBottomY && winTopY > characterNode.position.y + 40.0 else { continue }
            
            let distance = winBottomY - overheadMinBottomY
            if distance < reachDistance {
                startRopeClimbing(window: window, targetY: winTopY)
                return
            }
        }
    }
    
    func startRopeClimbing(window: MacPetWindow, targetY: CGFloat) {
        guard !isClimbingRope else { return }
        guard windowTopAllowsClimbing(window) else { return }
        
        if isDancing { stopDance() }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
        if isClimbing {
            climbingAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
        }
        
        currentHorizontalSpeed = 0
        // Face front (yaw = 0) so both hands stay centered on the vertical rope centerline with zero sideways flail.
        desiredYawAngle = 0
        isClimbingRope = true
        isFalling = false
        isSafetyJumping = false
        isOnWindowTop = false
        currentSupportWindow = window
        lastSupportWindowFrame = window.frame
        ropeClimbTargetY = windowTopSceneY(window)
        ropeClimbSlipPauseUntil = 0
        
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let physicsScale = sqrt(scaleFactor)
        let scaledRopeSpeed = PetConfig.ropeClimbSpeed * physicsScale
        let matchedRate = Float(SurfaceContactGeometry.playbackRate(
            travelSpeed: scaledRopeSpeed,
            clipSpeed: SurfaceContactGeometry.ropeClipSpeed,
            scale: scaleFactor
        ))
        climbingRopeAnimation?.updateSpeed(matchedRate)
        climbingRopeAnimation?.startClimb(overlap: 0.24)
    }
    
    /// Called when the window we're rope-climbing is moved: track window, slip slightly, brief pause, then continue.
    private func handleWindowMovedWhileRopeClimbing(newWindow: MacPetWindow) {
        guard isClimbingRope, currentSupportWindow?.id == newWindow.id,
              let lastFrame = lastSupportWindowFrame else { return }
        
        let dx = newWindow.frame.x - lastFrame.x
        let dy = newWindow.frame.y - lastFrame.y
        characterNode.position.x += dx
        characterNode.position.y -= dy
        
        currentSupportWindow = newWindow
        lastSupportWindowFrame = newWindow.frame
        ropeClimbTargetY = windowTopSceneY(newWindow)
        
        characterNode.position.y -= PetConfig.slipDistance
        ropeClimbSlipPauseUntil = CACurrentMediaTime() + 0.25
    }
    
    func stopRopeClimbing() {
        guard isClimbingRope else { return }
        
        climbingRopeAnimation?.stopClimb()
        isClimbingRope = false
        isOnWindowTop = true
        ropeClimbSlipPauseUntil = 0
        
        if let win = currentSupportWindow {
            lastSupportWindowFrame = win.frame
            characterNode.position.y = windowTopSceneY(win)
        }
        if !isWalking && !isRunning && !isSlowRunning {
            playIdleBreathing(blendInDuration: 0.28)
            desiredYawAngle = PetConfig.climbingWindowTopFacingAngle
        }
    }
    
    private func performSafetyJump() {
        guard !isFalling else { return }
        
        if isDancing { stopDance() }
        if isWallSitting || isPlayingWallSitTransition {
            wallSitAnimation?.stop()
            isWallSitting = false
            isPlayingWallSitTransition = false
        }
        if isSitting || isPlayingSitDown || isStandingUp {
            sitStandAnimation?.stop()
            isSitting = false
            isPlayingSitDown = false
            isStandingUp = false
        }
        stopAllIdleAnimations()
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        
        isOnWindowTop = false
        currentSupportWindow = nil
        lastSupportWindowFrame = nil
        isFalling = true
        isSafetyJumping = true
        isJumping = true
        climbingState = .none
        
        // Initial upward velocity
        verticalVelocity = -400.0
        
        jumpOverAnimation?.start()
    }
    
    func startFalling() {
        guard !isFalling else { return }
        
        if isDancing { stopDance() }
        if isWallSitting || isPlayingWallSitTransition {
            wallSitAnimation?.stop()
            isWallSitting = false
            isPlayingWallSitTransition = false
        }
        if isSitting || isPlayingSitDown || isStandingUp {
            sitStandAnimation?.stop()
            isSitting = false
            isPlayingSitDown = false
            isStandingUp = false
        }
        stopAllIdleAnimations()
        
        isOnWindowTop = false
        currentSupportWindow = nil
        lastSupportWindowFrame = nil
        isFalling = true
        verticalVelocity = 0.0 // Reset velocity
        
        // Reset climbing state
        climbingState = .none
        climbingStamina = min(PetConfig.maxStamina, climbingStamina + 20.0) // Small stamina boost from rest
    }
    
    // MARK: - Climbing Physics
    
    /// Update climbing physics - called every frame while climbing
    private func updateClimbingPhysics(deltaTime: TimeInterval, time: TimeInterval) {
        guard isClimbing, !isPullingUpOverLedge, let window = currentSupportWindow else { return }
        
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let physicsScale = sqrt(scaleFactor)
        
        // Window top SceneKit Y coordinate and trigger height
        let windowTopY = windowTopSceneY(window)
        let scaledPullUpOffset = PetConfig.climbingPullUpOffset * scaleFactor
        let triggerY = windowTopY - scaledPullUpOffset
        
        // Exact stroke phase straight from the mixer (zero desync between clock and animation).
        // Frame 23 of climbing-mid is an exact sub-0.1mm match to Frame 0 of climbing-end.
        let cyclePhase = climbingAnimation?.midStrokeProgress ?? 0
        let isAtStrokeBoundary = cyclePhase >= 0.88 || cyclePhase <= 0.12
        let phaseSnapWindow = 22.0 * scaleFactor

        // Trigger pull-up cleanly: if within one short stroke of `triggerY` at the natural stroke
        // boundary, start immediately with zero seam; if `triggerY` is reached off-boundary, start
        // immediately using the mixer's zero-T-pose crossfade instead of freezing on a treadmill.
        if characterNode.position.y >= triggerY
            || (characterNode.position.y >= triggerY - phaseSnapWindow && isAtStrokeBoundary) {
            isClimbTopReachedWaitingForCycle = false
            characterNode.position.x = climbingBaseX
            characterNode.position.z = 0
            stopClimbing { [weak self] in
                self?.autonomousClimbingCompletion?()
                self?.autonomousClimbingCompletion = nil
            }
            return
        }
        
        // Progress through climb (0.0 to 1.0)
        let totalHeight = max(1.0, totalClimbHeight)
        let progress = min(1.0, max(0.0, currentClimbHeight / totalHeight))
        
        // Update stamina
        if PetConfig.enableClimbingStamina {
            updateClimbingStamina(deltaTime: deltaTime)
        }
        
        // Check for slip events (unless already slipping or resting)
        if PetConfig.enableClimbingSlips && climbingState != .slipping && climbingState != .resting {
            let shouldSlip = ClimbingPhysics.shouldSlip(
                stamina: climbingStamina,
                deltaTime: deltaTime,
                heightClimbed: currentClimbHeight,
                totalHeight: totalHeight
            )
            
            if shouldSlip {
                handleClimbingSlip()
                return // Skip upward movement this frame
            }
        }
        
        // Check for rest events (unless already resting or slipping)
        if PetConfig.enableClimbingRests && climbingState != .resting && climbingState != .slipping {
            let timeClimbing = time - climbingStartTime
            let shouldRest = ClimbingPhysics.shouldRest(
                stamina: climbingStamina,
                timeClimbing: timeClimbing,
                deltaTime: deltaTime
            )
            
            if shouldRest {
                initiateClimbingRest()
                return // Skip upward movement this frame
            }
        }
        
        // Update climbing state
        let newState = ClimbingPhysics.determineNextState(
            currentState: climbingState,
            stamina: climbingStamina,
            progress: progress,
            isSlipping: false,
            shouldRest: false
        )
        
        if newState != climbingState && climbingState != .resting && climbingState != .slipping {
            transitionClimbingState(to: newState)
        }
        
        // Multi-window climbing: Check for overlapping windows
        checkForClimbingTransition()
        
        // If resting, don't move
        if climbingState == .resting {
            climbingAnimation?.updateClimbSpeed(travelSpeed: 0)
            return
        }
        
        // Calculate climbing speed based on physics (acceleration, deceleration, stamina, difficulty)
        let baseSpeed = ClimbingPhysics.calculateSpeed(
            stamina: climbingStamina,
            heightClimbed: currentClimbHeight,
            totalHeight: totalHeight,
            state: climbingState
        )
        let physicalSpeed = baseSpeed * physicsScale
        
        // Calculate upward movement for this frame
        let verticalMovement = physicalSpeed * CGFloat(deltaTime)
        
        // Match clip playback to actual vertical travel (during a brief slip, slow forward grip
        // recovery rather than playing the climbing animation backwards).
        if climbingState == .slipping {
            climbingAnimation?.updateClimbSpeed(travelSpeed: PetConfig.climbSpeed * 0.35 * physicsScale)
        } else {
            climbingAnimation?.updateClimbSpeed(travelSpeed: max(0, physicalSpeed))
        }
        
        // Depth sway for realism (perpendicular to wall, keeping hand contact locked to wall edge)
        let sway: CGFloat
        if PetConfig.enableClimbingSway {
            let timeClimbing = time - climbingStartTime
            sway = ClimbingPhysics.calculateSway(
                timeClimbing: timeClimbing,
                stamina: climbingStamina,
                heightClimbed: currentClimbHeight
            ) * scaleFactor
        } else {
            sway = 0.0
        }
        
        // Apply upward climb movement:
        // characterNode.position.x is strictly locked to climbingBaseX for pixel-perfect hand grip on the window edge.
        characterNode.position.y = max(0, characterNode.position.y + verticalMovement)
        characterNode.position.x = climbingBaseX
        characterNode.position.z = sway
        currentClimbHeight = max(0, currentClimbHeight + verticalMovement)
        
        // Check if reached top
        if characterNode.position.y >= triggerY {
            characterNode.position.y = triggerY
            characterNode.position.x = climbingBaseX
            characterNode.position.z = 0
            isClimbTopReachedWaitingForCycle = false
            stopClimbing { [weak self] in
                self?.autonomousClimbingCompletion?()
                self?.autonomousClimbingCompletion = nil
            }
        }
    }
    
    /// Update stamina based on climbing state
    private func updateClimbingStamina(deltaTime: TimeInterval) {
        let drainRate = ClimbingPhysics.calculateStaminaDrain(
            climbSpeed: PetConfig.climbSpeed,
            windowHeight: totalClimbHeight,
            state: climbingState
        )
        
        climbingStamina -= drainRate * Float(deltaTime)
        climbingStamina = max(0, min(PetConfig.maxStamina, climbingStamina))
        
        // Update animation to reflect tiredness
        climbingAnimation?.setTiredState(isTired: climbingStamina < PetConfig.tiredThreshold)
    }
    
    /// Handle slip event. Pass `onSlipComplete` to run custom logic after recovery (e.g. resume climb after window move).
    private func handleClimbingSlip(onSlipComplete: (() -> Void)? = nil) {
        guard climbingState != .slipping else { return }
        
        climbingState = .slipping
        
        // Play slip recovery animation
        climbingAnimation?.playSlipRecovery { [weak self] in
            guard let self = self else { return }
            if let onSlipComplete = onSlipComplete {
                onSlipComplete()
            } else {
                // Return to previous state after recovery
                self.climbingState = self.climbingStamina > PetConfig.tiredThreshold ? .steady : .tired
            }
        }
        
        // Slide down smoothly via `climbingState == .slipping` (no sudden position pop)
        climbingStamina -= 5.0
        climbingStamina = max(0, climbingStamina)
    }
    
    /// Called when the window we're climbing is moved: track smoothly during pull-up, or re-anchor and slip on vertical wall.
    private func handleWindowMovedWhileClimbing(newWindow: MacPetWindow) {
        guard isClimbing, currentSupportWindow?.id == newWindow.id else { return }

        // If already pulling up over the top ledge, shift the pull-up trajectory with the window
        // instead of ripping her back down to the side wall.
        if isPullingUpOverLedge, let lastFrame = lastSupportWindowFrame {
            let dx = newWindow.frame.x - lastFrame.x
            let dy = newWindow.frame.y - lastFrame.y
            pullUpStartPosition.x += dx
            pullUpStartPosition.y -= dy
            pullUpTargetPosition.x += dx
            pullUpTargetPosition.y -= dy
            characterNode.position.x += dx
            characterNode.position.y -= dy
            currentSupportWindow = newWindow
            lastSupportWindowFrame = newWindow.frame
            return
        }
        
        let winWorldX = windowWorldX(newWindow)
        let scaleFactor = CGFloat(characterNode.scale.x)
        let scaledAlignmentOffset = PetConfig.climbingAlignmentOffset * scaleFactor
        let newBaseX = climbingFacingRight ? (winWorldX - scaledAlignmentOffset) : (winWorldX + newWindow.frame.w + scaledAlignmentOffset)
        
        // If already slipping (e.g. user moved window again), just snap to new edge and update refs
        if climbingState == .slipping {
            currentSupportWindow = newWindow
            lastSupportWindowFrame = newWindow.frame
            climbingBaseX = newBaseX
            characterNode.position.x = climbingBaseX
            return
        }
        
        characterNode.removeAllActions()
        
        currentSupportWindow = newWindow
        lastSupportWindowFrame = newWindow.frame
        
        climbingBaseX = newBaseX
        characterNode.position.x = climbingBaseX
        
        let windowBottomY = windowBottomSceneY(newWindow)
        currentClimbHeight = characterNode.position.y - windowBottomY
        
        handleClimbingSlip(onSlipComplete: { [weak self] in
            self?.resumeClimbAfterWindowMove()
        })
    }
    
    /// After a window-move slip, resume climbing the rest of the way to the top.
    private func resumeClimbAfterWindowMove() {
        guard isClimbing, let window = currentSupportWindow else { return }
        
        climbingState = climbingStamina > PetConfig.tiredThreshold ? .steady : .tired
        
        let windowTopY = windowTopSceneY(window)
        let scaleFactor = CGFloat(characterNode.scale.x)
        let scaledPullUpOffset = PetConfig.climbingPullUpOffset * scaleFactor
        let currentY = characterNode.position.y
        let remainingDistance = windowTopY - currentY - scaledPullUpOffset
        
        if remainingDistance <= 0 {
            stopClimbing { [weak self] in
                self?.autonomousClimbingCompletion?()
                self?.autonomousClimbingCompletion = nil
            }
            return
        }
        
        totalClimbHeight = remainingDistance
        currentClimbHeight = 0
        climbingAnimation?.startLoop()
    }
    
    /// Initiate rest period
    private func initiateClimbingRest() {
        guard climbingState != .resting else { return }
        
        climbingState = .resting
        isClimbingResting = true
        
        let restDuration = ClimbingPhysics.getRestDuration(stamina: climbingStamina)
        
        climbingAnimation?.playRest(duration: restDuration) { [weak self] in
            guard let self = self else { return }
            self.isClimbingResting = false
            // Return to appropriate state after rest
            self.climbingState = self.climbingStamina > PetConfig.tiredThreshold ? .steady : .tired
        }
    }
    
    /// Transition between climbing states
    private func transitionClimbingState(to newState: ClimbingState) {
        let oldState = climbingState
        climbingState = newState
        
        // Handle state-specific animations
        switch newState {
        case .reaching:
            // Just slow down animation, don't stop climbing
            climbingAnimation?.playReaching { }
        case .pullingUp:
            // Wait for `updateClimbingPhysics` to reach `triggerY` at the exact stroke boundary
            // so `stopClimbing` starts `climbing-end` phase-locked 1:1 with `ClimbMotionGeometry`.
            break
        case .tired:
            climbingAnimation?.setTiredState(isTired: true)
        case .steady:
            if oldState == .tired {
                climbingAnimation?.setTiredState(isTired: false)
            }
        default:
            break
        }
    }
    
    /// Recover stamina when on ground or window top
    private func recoverStamina(deltaTime: TimeInterval) {
        if !isClimbing && !isClimbingRope && !isFalling {
            climbingStamina += PetConfig.staminaRecoveryRate * Float(deltaTime)
            climbingStamina = min(PetConfig.maxStamina, climbingStamina)
        }
    }
    
    /// Checks if the pet should transition to a different overlapping window while climbing
    private func checkForClimbingTransition() {
        guard isClimbing, let currentWindow = currentSupportWindow else { return }

        let position = characterNode.position
        let currentScreenFrameVal = self.activeScreenFrame
        let windows = visibleWindowsSnapshot()

        // Iterate through visible windows to find a better support
        // visibleWindows is sorted by z-order (0 is top)
        for window in windows {
            // Stop if we reach current (only transition to windows in front)
            if window.id == currentWindow.id { return }

            let winScreenFrame = screenFrameForWindow(window)
            if !isScreenFrame(winScreenFrame, sameAs: currentScreenFrameVal) { continue }

            // Skip hollow/invalid (must be rigid surface)
            guard let node = windowNodes[window.id],
                  node.physicsBody?.type == .static else { continue }

            // Get bounds in current world/SceneKit space
            let winBottomY = windowBottomSceneY(window)
            let winTopY = windowTopSceneY(window)
            let winLeft = windowWorldX(window)
            let winRight = winLeft + window.frame.w
            
            // Check vertical overlap first
            if position.y > winBottomY && position.y < winTopY {
                // Check distance to edges
                let distLeft = abs(position.x - winLeft)
                let distRight = abs(position.x - winRight)
                let minEdgeDist = min(distLeft, distRight)
                
                // Only transition if we are close enough to an edge to grab it
                let transitionReach: CGFloat = 44.0 * CGFloat(max(0.05, characterNode.scale.x))
                
                if minEdgeDist < transitionReach {
                    // Transition!
                    let newFacingRight = distLeft < distRight
                    
                    guard self.windowTopAllowsClimbing(window) else { continue }
                    
                    print("Climb Transition: Window \(currentWindow.id) -> \(window.id)")
                    
                    // Force restart climbing on the new window
                    self.isClimbing = false
                    self.isAligningToClimbEdge = false
                    self.isPullingUpOverLedge = false
                    self.pullUpAnchorHandIndex = nil
                    
                    self.startClimbing(window: window, facingRight: newFacingRight) {
                         // Completion block
                    }
                    
                    return // Stop
                }
            }
        }
    }
    
    // MARK: - Helper Methods

    /// Smoothly transitions out of any sitting, sit-down, or wall-sitting state by playing the
    /// real stand-up animation back (or reversing sit-down cleanly from its current pose) instead
    /// of snapping upright. Returns `true` if a stand-up animation is now running.
    @discardableResult
    private func requestGracefulStandUp(
        speedMultiplier: Double = 1.0,
        descendWindowAfter: Bool = false
    ) -> Bool {
        if isStandingUp {
            if descendWindowAfter && isOnWindowTop {
                pendingWindowDescentAfterStandUp = true
            }
            return true
        }
        if isSitting {
            triggerStandUp(speedMultiplier: speedMultiplier)
            return true
        }
        if isPlayingSitDown {
            isPlayingSitDown = false
            isSitting = true
            isStandingUp = true
            sitStartTargetX = nil
            positionBeforeSitToStand = characterNode.position
            stopAllIdleAnimations()
            sitStandAnimation?.reverseStandToSitMidway(speedMultiplier: speedMultiplier) { [weak self] in
                guard let self = self, self.isStandingUp else { return }
                self.sitStandAnimation?.stop()
                if let saved = self.positionBeforeSitToStand {
                    self.characterNode.position = saved
                }
                self.positionBeforeSitToStand = nil
                self.isSitting = false
                self.isStandingUp = false
                self.justStoodUp = true
                self.justStoodUpFramesLeft = 0
                self.deliverPendingVoicePhoneAfterStandUp()
            }
            return true
        }
        if isWallSitting || isPlayingWallSitTransition {
            if descendWindowAfter {
                pendingWindowDescentAfterStandUp = true
            }
            triggerWallSitToStand()
            return true
        }
        return false
    }

    private func deliverPendingVoicePhoneAfterStandUp() {
        guard pendingVoicePhoneAfterStandUp else { return }
        pendingVoicePhoneAfterStandUp = false
        guard isVoiceChatActive else { return }
        desiredYawAngle = 0
        bringPhoneToHandsAnimation?.start { [weak self] in
            guard let self, self.isVoiceChatActive else { return }
            if !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isJumping && !self.isClimbing && !self.isClimbingRope && !self.isFalling {
                self.textingAnimation?.performRandom(blendInDuration: 0.26)
            }
        }
    }

    /// If sitting, starts the stand-up animation. Used by both mouse-move, Space transitions, and explicit standUp().
    private func triggerStandUp(speedMultiplier: Double = 1.0) {
        isObeyingSit = false
        guard isSitting, !isStandingUp else { return }
        isStandingUp = true
        sitStartTargetX = nil
        positionBeforeSitToStand = characterNode.position
        stopAllIdleAnimations()
        sitStandAnimation?.startSitToStand(speedMultiplier: speedMultiplier) { [weak self] in
            guard let self = self, self.isStandingUp else { return }
            self.sitStandAnimation?.stop()
            if let saved = self.positionBeforeSitToStand {
                self.characterNode.position = saved
            }
            self.positionBeforeSitToStand = nil
            self.isSitting = false
            self.isStandingUp = false
            self.justStoodUp = true
            self.justStoodUpFramesLeft = 0
            self.deliverPendingVoicePhoneAfterStandUp()
        }
    }

    /// Explicitly start a wall sit if supported
    func triggerWallSit(targetX: CGFloat? = nil) {
        guard isOnWindowTop && !isWallSitting && !isPlayingWallSitTransition && !isClimbing && !isFalling && currentSupportWindow != nil else { return }
        
        isPlayingWallSitTransition = true
        sitIdleTriggered = true
        sitStartTargetX = targetX ?? self.characterNode.position.x
        if isIdleBreathing { idleBreathingAnimation?.stop(); isIdleBreathing = false }
        longIdleTriggered = true
        currentHorizontalSpeed = 0
        
        // Smoothly rotate front-facing while simultaneously crossfading into wall-sit (zero frozen mannequin pause)
        desiredYawAngle = 0
        wallSitAnimation?.startWallSit { [weak self] in
            guard let self = self, self.isPlayingWallSitTransition else { return }
            self.isWallSitting = true
            self.isPlayingWallSitTransition = false
        }
    }

    /// Triggers standing up from a wall-sit (or an in-progress wall-sit transition) when mouse moves or departing.
    func triggerWallSitToStand() {
        guard (isWallSitting || isPlayingWallSitTransition), !isStandingUp else { return }
        isPlayingWallSitTransition = false
        isWallSitting = true
        isStandingUp = true
        sitStartTargetX = nil
        isIdleBreathing = false
        isLookingAround = false
        isPerformingLongIdle = false
        currentHorizontalSpeed = 0
        
        wallSitAnimation?.startSitToStand { [weak self] in
            guard let self = self, self.isStandingUp else { return }
            self.wallSitAnimation?.stop()
            if let currentWindow = self.currentSupportWindow {
                self.characterNode.position.y = self.windowTopSceneY(currentWindow)
            }
            self.isWallSitting = false
            self.isPlayingWallSitTransition = false
            self.isStandingUp = false
            if self.pendingWindowDescentAfterStandUp {
                self.pendingWindowDescentAfterStandUp = false
                if self.isOnWindowTop {
                    self.isOnWindowTop = false
                    self.currentSupportWindow = nil
                    self.lastSupportWindowFrame = nil
                    if self.characterNode.position.y > 0 {
                        self.startFalling()
                    }
                }
            }
            self.justStoodUp = true
            self.justStoodUpFramesLeft = 0
            self.deliverPendingVoicePhoneAfterStandUp()
        }
    }

    private var canPerformIdleStory: Bool {
        !isWalking && !isRunning && !isSlowRunning && !isJumping && !isClimbing
            && !isClimbingRope && !isFalling && !isSitting && !isWalkingToSit
            && !isPerformingMouseBehavior && !isDancing && !isVoiceChatActive && !isReadingAttention
    }

    private func idleEnergyStage(for idleDuration: TimeInterval) -> IdleEnergyStage {
        if idleDuration >= PetConfig.drowsyIdleAfter { return .drowsy }
        if idleDuration >= PetConfig.relaxedIdleAfter { return .relaxed }
        return .attentive
    }

    private func updateIdleBreathingEnergy(for idleDuration: TimeInterval) {
        guard isIdleBreathing else { return }
        let scaleSpeed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let energyMultiplier: Double
        switch idleEnergyStage(for: idleDuration) {
        case .attentive: energyMultiplier = 1.0
        case .relaxed: energyMultiplier = 0.88
        case .drowsy: energyMultiplier = 0.72
        }
        // Phase-continuous rate update via mixer (zero animation phase jump!)
        idleBreathingAnimation?.setEnergyRate(scaleSpeed * energyMultiplier)
    }

    private func scheduleNextIdleStory(after time: TimeInterval) {
        let idleDuration = max(0, time - lastActivityTime)
        let interval: ClosedRange<TimeInterval>
        switch idleEnergyStage(for: idleDuration) {
        case .attentive: interval = PetConfig.attentiveStoryInterval
        case .relaxed: interval = PetConfig.relaxedStoryInterval
        case .drowsy: interval = PetConfig.drowsyStoryInterval
        }
        nextIdleStoryTime = time + Double.random(in: interval)
    }

    private func chooseIdleStory(for idleDuration: TimeInterval) -> IdleStory? {
        let weighted: [(story: IdleStory, weight: Double)]
        switch idleEnergyStage(for: idleDuration) {
        case .attentive:
            weighted = [(.curious, 0.60), (.bored, 0.10), (.loosenUp, 0.30)]
        case .relaxed:
            weighted = [(.curious, 0.15), (.bored, 0.40), (.loosenUp, 0.30), (.sleepy, 0.15)]
        case .drowsy:
            weighted = [(.curious, 0.05), (.bored, 0.25), (.loosenUp, 0.15), (.sleepy, 0.55)]
        }

        let candidates = weighted.filter { $0.story != previousIdleStory }
        let total = candidates.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return weighted.first?.story }
        var roll = Double.random(in: 0..<total)
        for candidate in candidates {
            roll -= candidate.weight
            if roll <= 0 { return candidate.story }
        }
        return candidates.last?.story
    }

    private func beginIdleStory(at time: TimeInterval) {
        guard canPerformIdleStory, activeIdleStory == nil else { return }

        let idleDuration = max(0, time - lastActivityTime)
        guard let story = chooseIdleStory(for: idleDuration) else { return }

        activeIdleStory = story
        idleStoryPhase = 0
        isPerformingLongIdle = true
        isLookingAround = story == .curious
        idleStoryStepEndsAt = .greatestFiniteMagnitude
        if isIdleBreathing {
            idleBreathingAnimation?.stop()
            isIdleBreathing = false
        }

        // Smoothly turn front-facing while immediately blending into beat 0 (zero mannequin pause)
        desiredYawAngle = 0
        playCurrentIdleStoryBeat(at: time)
    }

    private func playCurrentIdleStoryBeat(at time: TimeInterval) {
        guard let story = activeIdleStory, canPerformIdleStory else {
            finishIdleStory(at: time, resumeBreathing: false)
            return
        }

        let blend = PetConfig.idleStoryBlendDuration
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let onBeatComplete: () -> Void = { [weak self] in
            guard let self, self.activeIdleStory == story else { return }
            self.advanceIdleStory(at: CACurrentMediaTime())
        }

        switch (story, idleStoryPhase) {
        case (.curious, 0):
            animationMixer.transition(to: thinkingIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.curious, 1):
            lookAroundAnimation?.start(blendInDuration: blend, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.curious, 2):
            animationMixer.transition(to: neutralIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.bored, 0):
            animationMixer.transition(to: boredIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.bored, 1):
            neckStretchAnimation?.start(blendInDuration: blend, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.bored, 2):
            animationMixer.transition(to: neutralIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.loosenUp, 0):
            armStretchAnimation?.start(blendInDuration: blend, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.loosenUp, 1):
            neckStretchAnimation?.start(blendInDuration: blend, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.loosenUp, 2):
            animationMixer.transition(to: neutralIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.sleepy, 0):
            yawnAnimation?.start(blendInDuration: blend, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.sleepy, 1):
            animationMixer.transition(to: idleLookingClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        case (.sleepy, 2):
            animationMixer.transition(to: neutralIdleClipID, blendDuration: blend, rate: speed, startTime: 0, completionLeadOut: blend, onComplete: onBeatComplete)
        default:
            finishIdleStory(at: time, resumeBreathing: true)
            return
        }
    }

    private func advanceIdleStory(at time: TimeInterval) {
        idleStoryPhase += 1
        playCurrentIdleStoryBeat(at: time)
    }

    private func stopCurrentIdleStoryBeat() {
        lookAroundAnimation?.stop()
        armStretchAnimation?.stop()
        neckStretchAnimation?.stop()
        yawnAnimation?.stop()
        animationMixer.cancelCompletion(for: idleLookingClipID)
        animationMixer.cancelCompletion(for: neutralIdleClipID)
        animationMixer.cancelCompletion(for: boredIdleClipID)
        animationMixer.cancelCompletion(for: thinkingIdleClipID)
    }

    private func finishIdleStory(at time: TimeInterval, resumeBreathing: Bool) {
        let finishedStory = activeIdleStory
        stopCurrentIdleStoryBeat()
        activeIdleStory = nil
        previousIdleStory = finishedStory
        idleStoryPhase = 0
        idleStoryStepEndsAt = 0
        isLookingAround = false
        isPerformingLongIdle = false
        scheduleNextIdleStory(after: time)

        if resumeBreathing && canPerformIdleStory && !isIdleBreathing {
            isIdleBreathing = true
            idleBreathingAnimation?.start(blendInDuration: PetConfig.idleStoryBlendDuration)
        }
    }

    /// Stops all idle animations cleanly (cancels pending story callbacks while keeping the current
    /// pose live in the mixer so the incoming movement/reaction clip crossfades seamlessly).
    private func stopAllIdleAnimations(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        if !isWallSitting && !isPlayingWallSitTransition && !isStandingUp {
            wallSitAnimation?.stop()
            isWallSitting = false
            isPlayingWallSitTransition = false
        }

        let wasActive = isIdleBreathing || isLookingAround || isPerformingLongIdle || activeIdleStory != nil
        if wasActive {
            idleBreathingAnimation?.stop(blendOutDuration: blendOutDuration)
            stopCurrentIdleStoryBeat()
            isIdleBreathing = false
            isLookingAround = false
            isPerformingLongIdle = false
            activeIdleStory = nil
            idleStoryPhase = 0
            idleStoryStepEndsAt = 0
            nextIdleStoryTime = 0
        }
    }
    
    func updateSpotlightPosition(width: CGFloat, height: CGFloat) {
        // Optional: Update spotlight to center of the total view if needed
        if let spotNode = scene.rootNode.childNodes.first(where: { $0.light?.type == .spot }) {
             spotNode.position = SCNVector3(width / 2, height + 200, 200)
             spotNode.look(at: SCNVector3(width / 2, 0, 0))
        }
    }
    
    // MARK: - Mouse Behavior Helper Methods
    
    /// Stops all mouse behavior animations cleanly (cancels pending completion callbacks while
    /// preserving the active pose in the mixer for seamless crossfading into the incoming animation).
    private func stopAllMouseBehaviors(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        if isPerformingMouseBehavior {
            angryEmotionAnimation?.stop(blendOutDuration: blendOutDuration)
            doubleHandWaveAnimation?.stop(blendOutDuration: blendOutDuration)
            oneHandWaveAnimation?.stop(blendOutDuration: blendOutDuration)
            pointingGestureAnimation?.stop(blendOutDuration: blendOutDuration)
            surpriseAnimation?.stop(blendOutDuration: blendOutDuration)
            animationMixer.cancelCompletion(for: thoughtfulHeadNodClipID)
            isPerformingMouseBehavior = false
            isHoldingForReaction = false
            mouseHoverStartTime = nil
        }
    }
    
    /// Updates mouse position history for velocity tracking
    private func updateMouseHistory(position: CGPoint, time: TimeInterval) {
        mousePositionHistory.append((position: position, time: time))
        
        // Keep only recent history
        if mousePositionHistory.count > PetConfig.mouseHistorySize {
            mousePositionHistory.removeFirst()
        }
    }

    /// Records smoothed mouse breadcrumb waypoints so the pet follows the cursor's trajectory across
    /// windows (e.g. Window A -> Window B) instead of cutting abruptly or teleporting.
    private func recordMousePathWaypoint(
        worldX: CGFloat,
        localY: CGFloat,
        time: TimeInterval,
        scaleFactor: CGFloat
    ) {
        let maxAge: TimeInterval = 5.5
        if !mousePathWaypoints.isEmpty {
            mousePathWaypoints.removeAll { time - $0.timestamp > maxAge }
        }

        let minSpacing = max(78.0 * scaleFactor, 72.0)
        let petX = characterNode.position.x

        // If the cursor backtracks toward the pet past trailing waypoints, trim superseded tail
        // points so the pet stays responsive and never runs away from the user into an abandoned corner.
        while let tail = mousePathWaypoints.last {
            let tailDir = tail.worldX - petX
            let cursorDir = worldX - petX
            let sameSide = (tailDir >= 0 && cursorDir >= 0) || (tailDir <= 0 && cursorDir <= 0)
            let cursorCloserThanTail = sameSide && abs(cursorDir) + minSpacing * 0.45 < abs(tailDir)
            let reversedAcrossPet = !sameSide && abs(cursorDir) > minSpacing * 0.5
            if cursorCloserThanTail || reversedAcrossPet {
                mousePathWaypoints.removeLast()
            } else {
                break
            }
        }

        if let last = mousePathWaypoints.last {
            let dist = hypot(worldX - last.worldX, localY - last.localY)
            guard dist >= minSpacing else { return }
        } else {
            // Only start a trail once the cursor is meaningfully separated from the pet.
            guard abs(worldX - petX) >= minSpacing else { return }
        }

        mousePathWaypoints.append(MousePathWaypoint(worldX: worldX, localY: localY, timestamp: time))
        if mousePathWaypoints.count > 16 {
            mousePathWaypoints.removeFirst(mousePathWaypoints.count - 16)
        }
    }

    /// Resolves the next active waypoint along the mouse's recorded path, popping reached or
    /// passed waypoints cleanly so traversal across windows stays fluid with zero pauses.
    private func resolveActiveMousePathTarget(
        liveWorldX: CGFloat,
        liveLocalY: CGFloat,
        time: TimeInterval,
        scaleFactor: CGFloat,
        threshold: CGFloat
    ) -> (targetX: CGFloat, targetY: CGFloat, hasIntermediateWaypoint: Bool) {
        let maxAge: TimeInterval = 5.5
        if !mousePathWaypoints.isEmpty {
            mousePathWaypoints.removeAll { time - $0.timestamp > maxAge }
        }

        let petX = characterNode.position.x
        let arrivalRadius = max(46.0 * scaleFactor, threshold * 1.35)

        while let front = mousePathWaypoints.first {
            let distToFront = abs(petX - front.worldX)
            let nextX = mousePathWaypoints.count > 1 ? mousePathWaypoints[1].worldX : liveWorldX
            let passedFront = (front.worldX - petX) * (nextX - front.worldX) < 0 && distToFront < arrivalRadius * 2.2
            let closeToLiveCursor = abs(front.worldX - liveWorldX) <= arrivalRadius * 0.85
                && abs(front.localY - liveLocalY) <= 80.0 * scaleFactor

            if distToFront <= arrivalRadius || passedFront || closeToLiveCursor {
                mousePathWaypoints.removeFirst()
            } else {
                return (front.worldX, front.localY, true)
            }
        }

        return (liveWorldX, liveLocalY, false)
    }
    
    /// Calculates current mouse velocity in points per second
    private func calculateMouseVelocity() -> CGFloat {
        guard mousePositionHistory.count >= 2 else { return 0 }
        
        let recent = mousePositionHistory.suffix(3)
        guard let first = recent.first, let last = recent.last else { return 0 }
        
        let dx = last.position.x - first.position.x
        let dy = last.position.y - first.position.y
        let distance = sqrt(dx * dx + dy * dy)
        let timeDelta = last.time - first.time
        
        return timeDelta > 0 ? distance / CGFloat(timeDelta) : 0
    }
    
    /// Calculates distance between mouse and pet
    private func distanceToPet(mousePos: CGPoint) -> CGFloat {
        let petX = characterNode.position.x
        let petY = characterNode.position.y
        let dx = mousePos.x - petX
        let dy = mousePos.y - petY
        return sqrt(dx * dx + dy * dy)
    }
    
    /// Checks if enough time has passed since last behavior (cooldown)
    private func canTriggerBehavior(_ behaviorName: String, cooldown: TimeInterval, currentTime: TimeInterval) -> Bool {
        guard let lastTime = lastMouseBehaviorTimes[behaviorName] else { return true }
        return currentTime - lastTime >= cooldown
    }
    
    /// Shared implementation for triggering a mouse behavior via the centralized mixer.
    /// Smoothly turns front-facing while immediately blending into the reaction (zero mannequin pause,
    /// zero hardcoded mid-wave cutoffs, and zero stale asyncAfter watchdogs).
    private func performMouseBehavior(
        name: String,
        currentTime: TimeInterval,
        holdsPosition: Bool = false,
        startClip: (@escaping () -> Void) -> Void
    ) {
        guard !isKicking else { return }
        if isDancing { stopDance() }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        isPerformingMouseBehavior = true
        isHoldingForReaction = holdsPosition
        lastMouseBehaviorTimes[name] = currentTime
        desiredYawAngle = 0

        let onComplete: () -> Void = { [weak self] in
            guard let self, self.isPerformingMouseBehavior else { return }
            self.isPerformingMouseBehavior = false
            self.isHoldingForReaction = false
            self.mouseHoverStartTime = nil
            guard !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isJumping
                && !self.isClimbing && !self.isClimbingRope && !self.isFalling
                && !self.isDancing && !self.isVoiceChatActive && !self.isReadingAttention else {
                return
            }
            if !self.isIdleBreathing && !self.isLookingAround && !self.isPerformingLongIdle {
                self.isIdleBreathing = true
                self.idleBreathingAnimation?.start(blendInDuration: 0.30)
            }
        }
        startClip(onComplete)
    }

    /// Detects and triggers mouse behaviors based on mouse state
    private func checkMouseBehaviors(mousePos: CGPoint, time: TimeInterval, screenSize: CGSize) {
        guard !isMouseInAttentionZone && !isReadingAttention else { return }
        guard !isPerformingMouseBehavior && !isWalking && !isRunning && !isSlowRunning && !isJumping else { return }
        
        let scaleFactor = CGFloat(PetConfig.characterScale.x)
        let scaledProximityNear = PetConfig.mouseProximityNear * scaleFactor
        let scaledProximityClose = PetConfig.mouseProximityClose * scaleFactor
        
        let distance = distanceToPet(mousePos: mousePos)
        let velocity = calculateMouseVelocity()
        
        // BEHAVIOR 1: Surprise - Sudden mouse jump/teleport
        if velocity > PetConfig.mouseVelocitySudden && distance < scaledProximityClose {
            if canTriggerBehavior("surprise", cooldown: PetConfig.surpriseCooldown, currentTime: time) {
                performMouseBehavior(name: "surprise", currentTime: time) { [weak self] done in
                    self?.surpriseAnimation?.start(onComplete: done)
                }
                return
            }
        }
        
        // BEHAVIOR 2: Angry - Rapid erratic movement near pet
        if velocity > PetConfig.mouseVelocityRapid && distance < scaledProximityNear {
            if canTriggerBehavior("angry", cooldown: PetConfig.angryEmotionCooldown, currentTime: time) {
                performMouseBehavior(name: "angry", currentTime: time) { [weak self] done in
                    self?.angryEmotionAnimation?.start(onComplete: done)
                }
                return
            }
        }
        
        // BEHAVIOR 3: Double Wave - Mouse enters proximity zone
        if distance < scaledProximityNear && distance > scaledProximityClose {
            if canTriggerBehavior("doubleWave", cooldown: PetConfig.doubleWaveCooldown, currentTime: time) {
                performMouseBehavior(name: "doubleWave", currentTime: time) { [weak self] done in
                    self?.doubleHandWaveAnimation?.start(onComplete: done)
                }
                return
            }
        }
        
        // BEHAVIOR 4: One Hand Wave - Mouse hovers near pet
        if distance < scaledProximityNear {
            if mouseHoverStartTime == nil {
                mouseHoverStartTime = time
            } else if let hoverStart = mouseHoverStartTime, time - hoverStart >= PetConfig.hoverDuration {
                if canTriggerBehavior("oneWave", cooldown: PetConfig.oneHandWaveCooldown, currentTime: time) {
                    performMouseBehavior(name: "oneWave", currentTime: time) { [weak self] done in
                        self?.oneHandWaveAnimation?.start(onComplete: done)
                    }
                    mouseHoverStartTime = nil
                    return
                }
            }
        } else {
            mouseHoverStartTime = nil
        }
    }
    
    /// Converts a global AppKit click into the pet's continuous desktop-world coordinates.
    func handleGlobalMouseClick(at screenPosition: CGPoint, time: TimeInterval) {
        let screenFrame = activeScreenFrame
        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : screenFrame.width
        guard screenWidth > 0 else { return }
        let localX = min(max(screenPosition.x - screenFrame.minX, 0), screenWidth)
        let localY = screenPosition.y - screenFrame.minY
        let worldX = CGFloat(activeDesktopIndex) * screenWidth + localX
        handleMouseClick(at: CGPoint(x: worldX, y: localY), time: time)
    }

    /// Handles a click near the pet with an energy-aware acknowledgement.
    func handleMouseClick(at position: CGPoint, time: TimeInterval) {
        guard !isMouseInAttentionZone && !isReadingAttention else { return }
        let distance = distanceToPet(mousePos: position)
        guard distance < PetConfig.mouseProximityNear * CGFloat(PetConfig.characterScale.x) else { return }

        let wasDrowsy = time - lastActivityTime >= PetConfig.drowsyIdleAfter
        let isDoubleClick = lastMouseClickTime > 0 && time - lastMouseClickTime <= PetConfig.doubleClickInterval
        lastMouseClickTime = time
        lastActivityTime = time

        if isSitting {
            triggerStandUp()
            return
        }
        if isWallSitting {
            triggerWallSitToStand()
            return
        }
        if isWalkingToSit {
            isWalkingToSit = false
            scriptedSitCornerX = nil
            sitIdleTriggered = false
            longIdleTriggered = false
            return
        }

        if wasDrowsy && canTriggerBehavior("wakeSurprise", cooldown: PetConfig.surpriseCooldown, currentTime: time) {
            performMouseBehavior(name: "wakeSurprise", currentTime: time) { [weak self] done in
                self?.surpriseAnimation?.start(onComplete: done)
            }
        } else if isDoubleClick && canTriggerBehavior("clickWave", cooldown: PetConfig.oneHandWaveCooldown, currentTime: time) {
            performMouseBehavior(name: "clickWave", currentTime: time) { [weak self] done in
                self?.doubleHandWaveAnimation?.start(onComplete: done)
            }
        } else if canTriggerBehavior("acknowledge", cooldown: PetConfig.acknowledgementCooldown, currentTime: time) {
            let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
            performMouseBehavior(name: "acknowledge", currentTime: time) { [weak self] done in
                guard let self else { return }
                self.animationMixer.transition(
                    to: self.thoughtfulHeadNodClipID,
                    blendDuration: 0.25,
                    rate: speed,
                    startTime: 0,
                    completionLeadOut: 0.28,
                    onComplete: done
                )
            }
        }
    }
    
    // MARK: - Programmatic Animation API
    
    /// Play surprise reaction (e.g. sudden movement near pet). Programmatic trigger.
    func playSurprise() {
        performMouseBehavior(name: "surprise", currentTime: CACurrentMediaTime(), holdsPosition: true) { [weak self] done in
            self?.surpriseAnimation?.start(onComplete: done)
        }
    }
    
    /// Play angry reaction. Programmatic trigger.
    func playAngry() {
        performMouseBehavior(name: "angry", currentTime: CACurrentMediaTime(), holdsPosition: true) { [weak self] done in
            self?.angryEmotionAnimation?.start(onComplete: done)
        }
    }
    
    /// Play double hand wave. Programmatic trigger.
    func playDoubleHandWave() {
        performMouseBehavior(name: "doubleWave", currentTime: CACurrentMediaTime(), holdsPosition: true) { [weak self] done in
            self?.doubleHandWaveAnimation?.start(onComplete: done)
        }
    }
    
    /// Play one hand wave. Programmatic trigger.
    func playOneHandWave() {
        performMouseBehavior(name: "oneWave", currentTime: CACurrentMediaTime(), holdsPosition: true) { [weak self] done in
            self?.oneHandWaveAnimation?.start(onComplete: done)
        }
    }
    
    /// Play pointing gesture. Programmatic trigger.
    func playPointing() {
        performMouseBehavior(name: "pointing", currentTime: CACurrentMediaTime(), holdsPosition: true) { [weak self] done in
            self?.pointingGestureAnimation?.start(onComplete: done)
        }
    }
    
    /// Start idle breathing animation. Programmatic trigger.
    func playIdleBreathing(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        isIdleBreathing = true
        idleBreathingAnimation?.start(blendInDuration: blendInDuration)
    }

    private func performProgrammaticIdleGesture(
        marksLookingAround: Bool = false,
        startClip: (@escaping () -> Void) -> Void
    ) {
        if isDancing { stopDance() }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        lastActivityTime = CACurrentMediaTime()
        if marksLookingAround {
            isLookingAround = true
        } else {
            isPerformingLongIdle = true
        }
        desiredYawAngle = 0

        startClip { [weak self] in
            guard let self else { return }
            if marksLookingAround {
                self.isLookingAround = false
            } else {
                self.isPerformingLongIdle = false
            }
            guard !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isJumping
                && !self.isClimbing && !self.isClimbingRope && !self.isFalling
                && !self.isDancing && !self.isVoiceChatActive && !self.isReadingAttention else {
                return
            }
            if !self.isIdleBreathing && !self.isLookingAround && !self.isPerformingLongIdle {
                self.isIdleBreathing = true
                self.idleBreathingAnimation?.start(blendInDuration: PetConfig.idleStoryBlendDuration)
            }
        }
    }
    
    /// Play look-around animation. Programmatic trigger.
    func playLookAround() {
        performProgrammaticIdleGesture(marksLookingAround: true) { [weak self] done in
            self?.lookAroundAnimation?.start(onComplete: done)
        }
    }
    
    /// Play arm stretch animation. Programmatic trigger.
    func playArmStretch() {
        performProgrammaticIdleGesture { [weak self] done in
            self?.armStretchAnimation?.start(onComplete: done)
        }
    }
    
    /// Play neck stretch animation. Programmatic trigger.
    func playNeckStretch() {
        performProgrammaticIdleGesture { [weak self] done in
            self?.neckStretchAnimation?.start(onComplete: done)
        }
    }
    
    /// Play yawn animation. Programmatic trigger.
    func playYawn() {
        performProgrammaticIdleGesture { [weak self] done in
            self?.yawnAnimation?.start(onComplete: done)
        }
    }

    /// If the pet is sitting or wall-sitting (or mid sit-down), smoothly play the stand-up animation back.
    func standUp() {
        _ = requestGracefulStandUp()
    }

    /// Trigger walk-to-corner and sit (same as automatic sit after 45s idle). No-op if already sitting, walking to sit, climbing, or falling.
    func goSit() {
        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : activeScreenFrame.width
        guard screenWidth > 0 else { return }
        guard !isSitting && !isWalkingToSit && !isOnWindowTop && !isClimbing && !isFalling && !isKicking else { return }
        if isDancing { stopDance() }
        stopAllMouseBehaviors()
        isObeyingSit = true
        sitIdleTriggered = true
        isWalkingToSit = true
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let currentSpaceIndex = Int(floor(characterNode.position.x / max(screenWidth, 1)))
        let sitOffset = PetConfig.sitDistanceFromLeftEdge * scaleFactor
        scriptedSitCornerX = CGFloat(currentSpaceIndex) * screenWidth + min(sitOffset, screenWidth * 0.25)
        stopAllIdleAnimations()
        longIdleTriggered = true
    }

    // MARK: - Direct Animation Access (For completeness)
    
    func playWalkAnimation() {
        stopAllIdleAnimations()
        walkingAnimation?.start()
    }
    func stopWalkAnimation() { walkingAnimation?.stop() }
    
    func playFastRunAnimation() {
        stopAllIdleAnimations()
        fastRunAnimation?.start()
    }
    func stopFastRunAnimation() { fastRunAnimation?.stop() }
    
    func playSlowRunAnimation() {
        stopAllIdleAnimations()
        slowRunAnimation?.start()
    }
    func stopSlowRunAnimation() { slowRunAnimation?.stop() }
    
    func playJumpOverAnimation() { jumpOverAnimation?.start() }
    func stopJumpOverAnimation() { jumpOverAnimation?.stop() }
    
    func playTextingWhileWalkingAnimation() { textingWhileWalkingAnimation?.start() }
    func stopTextingWhileWalkingAnimation() { textingWhileWalkingAnimation?.stop() }

    func playTextingStyle1() { textingAnimation?.performStyle1() }
    func playTextingStyle2() { textingAnimation?.performStyle2() }
    func playTextingStyle3() { textingAnimation?.performStyle3() }

    // MARK: - Voice Chat Animations

    func setAttentionPending(_ pending: Bool) {
        guard isAttentionPending != pending else { return }
        isAttentionPending = pending
        if !pending {
            isMouseInAttentionZone = false
            attentionBubbleScreenFrame = nil
            mousePositionHistory.removeAll()
        }
    }

    // MARK: - Cooperative Working & Step-Aside Pet Behavior

    /// Enters calm working posture while an agent works:
    /// pauses random wandering/mouse chasing and politely walks out of `avoidCocoaRect` if overlapping it.
    func beginAgentWorkBehavior(avoiding avoidCocoaRect: CGRect? = nil) {
        isAgentWorking = true
        stopAllMouseBehaviors()
        clearMouseHistory()
        if let rect = avoidCocoaRect, rect.width > 20, rect.height > 20 {
            stepAsideFromCocoaRect(rect, preferEdge: true)
        }
    }

    /// Releases working posture once the agent finishes or stops.
    func endAgentWorkBehavior(celebrate: Bool = false) {
        isAgentWorking = false
        if celebrate && !characterNode.isHidden && !isReadingAttention && !isAttentionPending && !isVoiceChatActive {
            playOneHandWave()
        }
    }

    /// Politely walks the pet just outside a floating panel (such as Quick Chat) if her body overlaps it,
    /// so she stands cleanly alongside the window instead of covering the input bar or buttons.
    func stepAsideFromCocoaRect(_ cocoaRect: CGRect, preferEdge: Bool = false) {
        guard !characterNode.isHidden else { return }
        let screenFrame = activeScreenFrame
        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : screenFrame.width
        guard screenWidth > 200 else { return }
        guard cocoaRect.intersects(screenFrame) else { return }

        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let spaceBaseX = CGFloat(activeDesktopIndex) * screenWidth
        let currentLocalX = CGFloat(characterNode.position.x) - spaceBaseX
        let petScreenX = screenFrame.minX + currentLocalX
        let halfBody = max(56.0 * scaleFactor, 58.0)

        let rectMinX = cocoaRect.minX
        let rectMaxX = cocoaRect.maxX
        let overlapsHorizontally = (petScreenX + halfBody) > (rectMinX - 8)
            && (petScreenX - halfBody) < (rectMaxX + 8)
        guard overlapsHorizontally else { return }

        let safeMargin = max(68.0 * scaleFactor, 64.0)
        let minAllowedScreenX = screenFrame.minX + safeMargin
        let maxAllowedScreenX = screenFrame.maxX - safeMargin
        guard maxAllowedScreenX > minAllowedScreenX + 20 else { return }

        let rightCandidate = rectMaxX + halfBody + 14.0
        let leftCandidate = rectMinX - halfBody - 14.0
        let rightFits = rightCandidate <= maxAllowedScreenX
        let leftFits = leftCandidate >= minAllowedScreenX

        let chosenScreenX: CGFloat
        if preferEdge {
            // During active GUI work, prefer whichever clear screen corner has more room away from the window.
            let rightRoom = screenFrame.maxX - rectMaxX
            let leftRoom = rectMinX - screenFrame.minX
            if rightFits && (rightRoom >= leftRoom || !leftFits) {
                chosenScreenX = min(maxAllowedScreenX, max(rightCandidate, screenFrame.maxX - safeMargin - 20))
            } else if leftFits {
                chosenScreenX = max(minAllowedScreenX, min(leftCandidate, screenFrame.minX + safeMargin + 20))
            } else {
                chosenScreenX = (abs(petScreenX - maxAllowedScreenX) <= abs(petScreenX - minAllowedScreenX))
                    ? maxAllowedScreenX : minAllowedScreenX
            }
        } else {
            if rightFits && leftFits {
                chosenScreenX = abs(rightCandidate - petScreenX) <= abs(leftCandidate - petScreenX)
                    ? rightCandidate : leftCandidate
            } else if rightFits {
                chosenScreenX = rightCandidate
            } else if leftFits {
                chosenScreenX = leftCandidate
            } else {
                chosenScreenX = (abs(petScreenX - maxAllowedScreenX) <= abs(petScreenX - minAllowedScreenX))
                    ? maxAllowedScreenX : minAllowedScreenX
            }
        }

        let targetWorldX = spaceBaseX + (chosenScreenX - screenFrame.minX)
        guard abs(targetWorldX - CGFloat(characterNode.position.x)) > 16.0 else { return }
        if isSitting {
            standUp()
        }
        autonomousWallSitOnArrival = false
        autonomousTargetWindowID = nil
        isStepAsideMoveActive = true
        stepAsideProtectedUntil = CACurrentMediaTime() + 2.5
        autonomousDestinationX = targetWorldX
    }

    // MARK: - Autonomous Living Creature Locomotion & Perching

    /// Returns `true` when the user has not actively moved the mouse for at least `minimumIdleSeconds`,
    /// allowing the pet to roam, climb windows, or perch autonomously without fighting the cursor.
    func isUserCursorIdleForAutonomousLife(minimumIdleSeconds: TimeInterval = 4.0) -> Bool {
        let now = CACurrentMediaTime()
        if lastUserMouseMoveTime == 0 { return true }
        return (now - lastUserMouseMoveTime) >= minimumIdleSeconds
    }

    /// Climbable windows currently visible on the pet's active physical screen.
    func climbableWindowsOnActiveScreen() -> [MacPetWindow] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let currentScreenFrameVal = self.activeScreenFrame
        return visibleWindowsSnapshot().filter { window in
            guard window.pid != myPID else { return false }
            guard isScreenFrame(screenFrameForWindow(window), sameAs: currentScreenFrameVal) else { return false }
            return windowTopAllowsClimbing(window)
        }
    }

    /// Autonomously strolls to an interesting vantage point on the current desktop or window top.
    @discardableResult
    func roamAutonomously() -> Bool {
        guard isAvailableForAutonomousAction || isSitting || isWallSitting else { return false }
        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : activeScreenFrame.width
        guard screenWidth > 200 else { return false }

        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let spaceBaseX = CGFloat(activeDesktopIndex) * screenWidth
        let currentX = characterNode.position.x

        if isOnWindowTop, let window = currentSupportWindow {
            let winWorldX = windowWorldX(window)
            let safeBuffer = min(38.0 * scaleFactor, window.frame.w * 0.25)
            let minPerchX = winWorldX + safeBuffer
            let maxPerchX = winWorldX + window.frame.w - safeBuffer
            guard maxPerchX - minPerchX > 80 else {
                return hopDownFromWindowAutonomously()
            }
            let midX = (minPerchX + maxPerchX) * 0.5
            let targetPerchX = currentX < midX
                ? CGFloat.random(in: midX...maxPerchX)
                : CGFloat.random(in: minPerchX...midX)
            autonomousWallSitOnArrival = false
            autonomousTargetWindowID = nil
            autonomousDestinationX = targetPerchX
            return true
        }

        let margin = max(85.0 * scaleFactor, 90.0)
        let minX = spaceBaseX + margin
        let maxX = spaceBaseX + screenWidth - margin
        guard maxX > minX + 120 else { return false }

        var chosenX = CGFloat.random(in: minX...maxX)
        for _ in 0..<6 {
            let candidate = CGFloat.random(in: minX...maxX)
            if abs(candidate - currentX) >= min(220.0, (maxX - minX) * 0.35) {
                chosenX = candidate
                break
            }
        }

        autonomousWallSitOnArrival = false
        autonomousTargetWindowID = nil
        isObeyingMove = false
        autonomousDestinationX = chosenX
        return true
    }

    /// Autonomously walks to a climbable window on the active screen, climbs up its side edge,
    /// and perches (or wall-sits with legs dangling) on the window's top titlebar ledge.
    @discardableResult
    func climbAndPerchOnWindowAutonomously(wallSitAfterClimb: Bool = true) -> Bool {
        guard !characterNode.isHidden,
              !isVoiceChatActive,
              !isAttentionPending,
              !isReadingAttention,
              !isClimbing,
              !isClimbingRope,
              !isFalling,
              !isKicking else {
            return false
        }
        if isDancing { stopDance() }
        stopAllMouseBehaviors()
        isObeyingMove = false

        if isOnWindowTop {
            if wallSitAfterClimb && !isWallSitting && !isPlayingWallSitTransition {
                triggerWallSit()
                return true
            }
            return roamAutonomously()
        }

        let candidates = climbableWindowsOnActiveScreen()
        guard let targetWindow = candidates.first else {
            return roamAutonomously()
        }

        let winWorldX = windowWorldX(targetWindow)
        let scaleFactor = CGFloat(max(0.05, characterNode.scale.x))
        let currentX = characterNode.position.x
        let leftEdgeX = winWorldX
        let rightEdgeX = winWorldX + targetWindow.frame.w
        let inset = min(max(45.0 * scaleFactor, 50.0), targetWindow.frame.w * 0.4)

        // Aim past the nearer edge into the window body so collision detection triggers `startClimbing`.
        let aimX: CGFloat
        if abs(currentX - leftEdgeX) <= abs(currentX - rightEdgeX) {
            aimX = leftEdgeX + inset
        } else {
            aimX = rightEdgeX - inset
        }

        autonomousTargetWindowID = targetWindow.id
        autonomousWallSitOnArrival = wallSitAfterClimb
        autonomousDestinationX = aimX
        isObeyingMove = true
        return true
    }

    /// Autonomously hops down from a window top ledge back onto the desktop floor.
    @discardableResult
    func hopDownFromWindowAutonomously() -> Bool {
        guard isOnWindowTop, let window = currentSupportWindow, !isFalling, !isClimbing else {
            return false
        }
        let winWorldX = windowWorldX(window)
        let currentX = characterNode.position.x
        let leftDist = abs(currentX - winWorldX)
        let rightDist = abs(currentX - (winWorldX + window.frame.w))
        let offEdgeX = leftDist <= rightDist
            ? (winWorldX - 45.0)
            : (winWorldX + window.frame.w + 45.0)

        autonomousTargetWindowID = nil
        autonomousWallSitOnArrival = false
        autonomousDestinationX = offEdgeX
        return true
    }

    func startAttentionReading() {
        guard !isReadingAttention,
              !isEndingAttentionReading,
              !isVoiceChatActive,
              !isPetDropInProgress,
              !isDancing,
              !isClimbing,
              !isClimbingRope,
              !isFalling,
              !isJumping,
              !isPlayingSitDown,
              !isStandingUp,
              !isPlayingWallSitTransition else { return }

        if isSitting || isPlayingSitDown || isWallSitting || isPlayingWallSitTransition {
            _ = requestGracefulStandUp()
            return
        }

        isReadingAttention = true
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        currentHorizontalSpeed = 0
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        desiredYawAngle = 0

        bringPhoneToHandsAnimation?.start { [weak self] in
            guard let self, self.isReadingAttention else { return }
            guard !self.isWalking,
                  !self.isRunning,
                  !self.isSlowRunning,
                  !self.isJumping,
                  !self.isClimbing,
                  !self.isClimbingRope,
                  !self.isFalling else {
                return
            }
            self.textingAnimation?.performStyle2(blendInDuration: 0.24)
        }
    }

    func stopAttentionReading() {
        guard isReadingAttention else { return }
        isReadingAttention = false
        isEndingAttentionReading = true
        textingAnimation?.stop()
        bringPhoneToPocketAnimation?.start { [weak self] in
            guard let self, !self.isReadingAttention, !self.isVoiceChatActive else { return }
            self.bringPhoneToPocketAnimation?.stop()
            self.bringPhoneToHandsAnimation?.stop()
            self.textingAnimation?.stop()
            self.isEndingAttentionReading = false
            if !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isClimbing && !self.isClimbingRope && !self.isFalling {
                self.playIdleBreathing(blendInDuration: 0.28)
            }
        }
    }
    
    func startVoiceChatAnimation() {
        guard !isVoiceChatActive else { return }
        if isReadingAttention || isEndingAttentionReading {
            isReadingAttention = false
            isEndingAttentionReading = false
            bringPhoneToPocketAnimation?.stop()
            bringPhoneToHandsAnimation?.stop()
            textingAnimation?.stop()
        }
        isVoiceChatActive = true
        
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        currentHorizontalSpeed = 0
        desiredYawAngle = 0
        
        // Stop movement if any
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        
        // Stop Climbing/Jumping/Falling
        if isClimbing { 
            climbingAnimation?.stop()
            climbingRopeAnimation?.stop()
            isClimbing = false
            isAligningToClimbEdge = false
            isPullingUpOverLedge = false
            pullUpAnchorHandIndex = nil
            isClimbingRope = false
            startFalling()
        }
        
        if isJumping {
            jumpOverAnimation?.stop()
            isJumping = false
            activeJumpBoundaryX = nil
            startFalling()
        }
        
        if isSafetyJumping {
            isSafetyJumping = false
            startFalling()
        }

        if isWalkingToSit {
            isWalkingToSit = false
            scriptedSitCornerX = nil
        }
        if requestGracefulStandUp(speedMultiplier: 1.45) {
            pendingVoicePhoneAfterStandUp = true
            return
        }
        
        bringPhoneToHandsAnimation?.start { [weak self] in
            guard let self, self.isVoiceChatActive else { return }
            if !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isJumping && !self.isClimbing && !self.isClimbingRope && !self.isFalling {
                self.textingAnimation?.performRandom(blendInDuration: 0.26)
            }
        }
    }
    
    func stopVoiceChatAnimation() {
        guard isVoiceChatActive else { return }
        
        bringPhoneToPocketAnimation?.start { [weak self] in
            guard let self = self else { return }
            self.bringPhoneToPocketAnimation?.stop()
            self.bringPhoneToHandsAnimation?.stop()
            self.textingAnimation?.stop()
            self.textingWhileWalkingAnimation?.stop()
            self.isVoiceChatActive = false
            
            if self.isWalking {
                self.walkingAnimation?.stop()
                self.isWalking = false
            }
            if !self.isWalking && !self.isRunning && !self.isSlowRunning && !self.isClimbing && !self.isClimbingRope && !self.isFalling {
                self.playIdleBreathing(blendInDuration: 0.28)
            }
        }
    }
    
    func performTextingAnimation() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.performTextingAnimation()
            }
            return
        }
        if characterNode.isHidden {
            showForAttention()
        }
        // If moving, we use textingWhileWalkingAnimation (handled in update loop)
        // Do NOT play stationary texting animation on top of it.
        if isWalking || isRunning || isSlowRunning || isJumping || isClimbing || isClimbingRope || isFalling || isPetDropInProgress || isDancing {
            return
        }
        if isSitting || isWallSitting || isPlayingSitDown || isPlayingWallSitTransition {
            _ = requestGracefulStandUp()
            return
        }
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        desiredYawAngle = 0
        lastActivityTime = CACurrentMediaTime()
        textingAnimation?.performRandom()

        textingIdleReturnWorkItem?.cancel()
        textingIdleReturnWorkItem = nil
        if !isVoiceChatActive && !isReadingAttention {
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      !self.isVoiceChatActive,
                      !self.isReadingAttention,
                      !self.isWalking, !self.isRunning, !self.isSlowRunning,
                      !self.isJumping, !self.isClimbing, !self.isClimbingRope,
                      !self.isFalling, !self.isDancing, !self.isPerformingMouseBehavior else {
                    return
                }
                self.textingAnimation?.stop()
                self.playIdleBreathing(blendInDuration: 0.28)
            }
            textingIdleReturnWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        }
    }

    /// Idempotent summon: reveals the pet if hidden, or brings/waves if already visible — NEVER hides a visible pet.
    func summonVisible() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                self?.summonVisible()
            }
            return
        }
        if characterNode.isHidden {
            characterNode.isHidden = false
            startPetDropAnimation()
        } else if !isPetDropInProgress {
            let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : activeScreenFrame.width
            if screenWidth > 0 {
                let margin = min(90.0, screenWidth * 0.2)
                let minX = CGFloat(activeDesktopIndex) * screenWidth + margin
                let maxX = CGFloat(activeDesktopIndex + 1) * screenWidth - margin
                let x = CGFloat(characterNode.position.x)
                if x < minX || x > maxX {
                    characterNode.position.x = CGFloat(activeDesktopIndex) * screenWidth + screenWidth * 0.5
                }
            }
            if !isWalking && !isRunning && !isSlowRunning && !isClimbing && !isClimbingRope && !isFalling && !isDancing {
                playOneHandWave()
            }
        }
    }
    
    // MARK: - Pet Drop (summon from menu: drop from center top, then stand)
    
    /// Toggle or summon: if pet is hidden, show and play drop; if visible and not dropping, hide. Called from "Pet" menu.
    func startPetDrop() {
        guard !isKicking else { return }
        if characterNode.isHidden {
            // Enable: show pet and play drop-from-top
            characterNode.isHidden = false
            startPetDropAnimation()
        } else if !isPetDropInProgress {
            // Disable: hide pet and stop all mixer work cleanly
            characterNode.isHidden = true
            stopAllIdleAnimations()
            stopAllMouseBehaviors()
            LandingImpactAnimation.shared.stop()
            if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
            if isRunning { fastRunAnimation?.stop(); isRunning = false }
            if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
            if isJumping { jumpOverAnimation?.stop(); isJumping = false }
            if isClimbing {
                climbingAnimation?.stop()
                isClimbing = false
                isAligningToClimbEdge = false
                isPullingUpOverLedge = false
                pullUpAnchorHandIndex = nil
            }
            if isClimbingRope {
                climbingRopeAnimation?.stop()
                    isClimbingRope = false
            }
            isFalling = false
            currentHorizontalSpeed = 0
            desiredYawAngle = nil
            animationMixer.stopAllImmediately()
        }
    }

    /// Attention delivery may reveal a hidden pet, but unlike the menu action it
    /// never toggles a visible pet off.
    func showForAttention() {
        guard characterNode.isHidden else { return }
        characterNode.isHidden = false
        startPetDropAnimation()
    }
    
    /// Drops the character from the top of the screen onto the floor,
    /// triggering the landing impact GIF and landing audio once on arrival.
    func startInitialPetDrop(atX: CGFloat? = nil) {
        startPetDropAnimation(atX: atX)
    }

    private func startPetDropAnimation(atX: CGFloat? = nil) {
        guard !isPetDropInProgress else { return }
        
        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : activeScreenFrame.width
        let screenHeight = currentScreenSize.height > 0 ? currentScreenSize.height : activeScreenFrame.height
        let dropX = atX ?? (CGFloat(activeDesktopIndex) * screenWidth + screenWidth / 2)
        let topY = screenHeight + 80
        
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
        if isClimbing { climbingAnimation?.stop(); isClimbing = false; isAligningToClimbEdge = false; isPullingUpOverLedge = false; pullUpAnchorHandIndex = nil }
        if isClimbingRope { climbingRopeAnimation?.stop(); isClimbingRope = false }
        isFalling = false
        verticalVelocity = 0
        currentHorizontalSpeed = 0
        desiredYawAngle = nil
        isOnWindowTop = false
        currentSupportWindow = nil
        lastSupportWindowFrame = nil
        if isVoiceChatActive { stopVoiceChatAnimation() }
        
        characterNode.position = SCNVector3(dropX, topY, 0)
        characterNode.eulerAngles.y = 0
        
        petDropStartY = topY
        petDropElapsed = 0
        petDropIsFallingPhase = true
        isPetDropInProgress = true
        
        let impactSpeed = Double(max(0.1, PetConfig.landingImpactSpeedMultiplier))
        let speed = (1.0 / sqrt(Double(max(0.05, characterNode.scale.x)))) * impactSpeed
        animationMixer.transition(
            to: petDropFallingClipID,
            blendDuration: 0.0,
            rate: speed,
            startTime: 0
        )
        
        LandingImpactAnimation.shared.startFallingAudio(fallDuration: PetConfig.petDropFallDuration)
    }

    // MARK: - Landing Impact Animation

    private var lastLandingImpactTime: TimeInterval = 0

    /// Triggers the 2D ground impact animation once behind the character and centered at its landing point.
    func triggerLandingImpact(playAudio: Bool = true) {
        guard !characterNode.isHidden else { return }
        let now = CACurrentMediaTime()
        guard now - lastLandingImpactTime > 0.3 else { return }
        lastLandingImpactTime = now

        let charX = characterNode.position.x
        let charY = characterNode.position.y
        let charZ = characterNode.position.z
        let scale = CGFloat(max(0.05, characterNode.scale.x))

        LandingImpactAnimation.shared.play(
            at: SCNVector3(charX, charY, charZ),
            in: scene,
            characterScale: scale,
            playSound: playAudio
        )
    }

    // MARK: - Window Kick

    /// Runs up to a window and kicks it away. Ignored while another kick is still going on.
    func kick(_ window: KickableWindow) {
        guard !characterNode.isHidden, !isKicking, !isPetDropInProgress else { return }
        kickLock.withLock { requestedKick = window }
    }

    /// Puts a window that is still in the air back at once, for example when the app quits.
    func returnKickedWindow() {
        targetWindow?.cancel()
        wreckage.forEach { $0.cancel() }
    }

    /// The part of the world a window on the pet's screen covers, with y pointing up.
    private func worldFrame(of window: KickableWindow) -> CGRect {
        let screen = activeScreenFrame
        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
        return CGRect(
            x: window.frame.minX - screen.minX + left,
            y: primaryScreenHeight - window.frame.maxY - screen.minY,
            width: window.frame.width,
            height: window.frame.height
        )
    }

    /// Runs one frame of the kick. Returns false when the pet is not kicking.
    private func updateKick(deltaTime: CGFloat, time: TimeInterval, scaleFactor: CGFloat) -> Bool {
        if let window = kickLock.withLock({ let window = requestedKick; requestedKick = nil; return window }) {
            prepareKick(window, scaleFactor: scaleFactor)
        }
        wantedLean = 0
        wantedCrouch = 0
        wantedSpread = 0
        ropeWork = nil
        updateDroppedRope(deltaTime: deltaTime, scaleFactor: scaleFactor)
        guard isKicking else { return false }
        if characterNode.isHidden {
            finishKick()
            return false
        }
        lastActivityTime = time
        kickTime += deltaTime

        switch kickPhase {
        case .none:
            return false
        case .squatting, .stomping:
            advanceStomp(scaleFactor: scaleFactor)
        case .falling:
            advanceFall(scaleFactor: scaleFactor)
        case .landing:
            recoverFromFall(scaleFactor: scaleFactor)
        case .turning:
            // Come to a stop and turn round first. Nobody runs sideways.
            kickVelocity.dx *= exp(-9 * deltaTime)
            characterNode.position.x += kickVelocity.dx * deltaTime
            clampCharacterWorldX()
            desiredYawAngle = kickRunDirection * .pi / 2
            if isFacingRun { startRunning(scaleFactor: scaleFactor) }
        case .backingUp:
            guard let plan = kickPlan, let start = plan.runUpStart else { finishKick(); return false }
            if run(to: start, arrivingAt: 40, deltaTime: deltaTime, scaleFactor: scaleFactor) {
                turn(plan.direction, distance: abs(plan.launch.x - start), then: .runningUp)
            }
        case .runningUp:
            runToWindow(deltaTime: deltaTime, scaleFactor: scaleFactor)
        case .kicking:
            guard let plan = kickPlan else { finishKick(); return false }
            let position = plan.position(at: min(kickTime, plan.timeToContact), scale: scaleFactor)
            characterNode.position = SCNVector3(position.x, position.y, 0)
            playKick(plan, at: kickTime)
            if !hasSwung, plan.timeToContact - kickTime < 0.17 {
                hasSwung = true
                KickSounds.shared.whoosh()
            }
            if kickTime >= plan.timeToContact { land(plan, scaleFactor: scaleFactor) }
        case .followingThrough:
            followThrough(scaleFactor: scaleFactor)
        case .twirling, .throwingHook, .reelingIn, .pulling:
            pull(scaleFactor: scaleFactor)
        case .stumbling:
            stumble(deltaTime: deltaTime, scaleFactor: scaleFactor)
        case .watching:
            // Take in what just happened before moving on.
            let hasSettled = wreckage.last?.isMoving != true
            if kickTime > 2.6 || (hasSettled && kickTime > 1) {
                finishKick()
                return false
            }
        }
        kickReach = nil
        if let plan = kickPlan, kickPhase == .kicking || kickPhase == .followingThrough && kickTime < 0.03 {
            // Guide the sole onto its mark at the very end of the kick.
            let toGo = kickPhase == .kicking ? plan.timeToContact - kickTime : 0, share = 1 - min(max(toGo, 0) / 0.1, 1)
            kickReach = (plan.contact, plan.clip.kicksWithRightFoot, share * share * share)
        }
        if let window = wreckage.last ?? targetWindow { gazeTarget = window.isMoving ? window.center : kickPlan?.contact ?? pullPlan?.hook ?? window.center }
        return true
    }

    private func prepareKick(_ window: KickableWindow, scaleFactor: CGFloat) {
        let perch = isOnWindowTop ? currentSupportWindow : nil
        // Go on at the speed the pet already has.
        let speed = isWalking || isRunning || isSlowRunning ? currentHorizontalSpeed * heading : 0
        currentHorizontalSpeed = 0
        resetStateForScriptedDanceAtGround()
        isStandingUp = false
        positionBeforeSitToStand = nil
        isSafetyJumping = false
        autonomousDestinationX = nil
        autonomousTargetWindowID = nil
        isObeyingMove = false
        clearMouseHistory()
        kickVelocity = CGVector(dx: speed, dy: 0)
        kickTime = 0
        kickPlan = nil
        pullPlan = nil
        kickSupport = nil
        gazeTarget = nil
        stepLength = 1
        KickSounds.shared.prepare()
        hasSwung = false

        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
        targetWindow = FlyingWindow(
            window: window, frame: worldFrame(of: window), scene: scene, scale: scaleFactor,
            screen: CGRect(x: left, y: 0, width: currentScreenSize.width, height: currentScreenSize.height),
            effects: kickEffects
        )
        if let perch, perch.id == window.id {
            startStomp(scaleFactor: scaleFactor)
        } else if perch != nil, let plan = makeKickPlan(isOnFloor: false, scaleFactor: scaleFactor) {
            kickPlan = plan
            targetWindow?.expectKick(at: plan.contact)
            startKick(plan)
        } else if characterNode.position.y > 1 {
            // Hop down in front of the window first.
            let direction: CGFloat = (targetWindow?.frame.midX ?? 0) >= characterNode.position.x ? 1 : -1
            startFall(velocity: CGVector(dx: direction * 100 * scaleFactor, dy: 105 * scaleFactor), direction: direction, onto: nil, scaleFactor: scaleFactor)
        } else {
            startRunUp(scaleFactor: scaleFactor)
        }
    }

    private func makeKickPlan(isOnFloor: Bool, scaleFactor: CGFloat) -> KickPlan? {
        guard let target = targetWindow else { return nil }
        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
        return KickPlan.make(
            window: target.frame,
            pet: CGPoint(x: characterNode.position.x, y: characterNode.position.y),
            isOnFloor: isOnFloor,
            arena: KickPlan.Arena(minX: left, maxX: left + currentScreenSize.width),
            scale: scaleFactor,
            variation: kickVariation,
            facing: sin(characterNode.eulerAngles.y)
        )
    }

    // MARK: Stomping

    /// The window is right under the pet, so there is no need to climb down first: jump on it until it breaks.
    private func startStomp(scaleFactor: CGFloat) {
        guard let target = targetWindow else { finishKick(); return }
        characterNode.position.x = min(max(characterNode.position.x, target.frame.minX + 30), target.frame.maxX - 30)
        characterNode.position.y = target.frame.maxY
        stompSpot = CGPoint(x: characterNode.position.x, y: target.frame.maxY)
        stomp = Stomp(room: (currentScreenSize.height - target.frame.maxY) / scaleFactor - 178)
        target.expectStomp(at: CGPoint(x: stompSpot.x, y: stompSpot.y - 4))
        kickPhase = .squatting
        kickTime = 0
        // Seen from the side, a jump is easier to read.
        desiredYawAngle = (sin(characterNode.eulerAngles.y) < -0.3 ? -1 : 1) * 1.1
        animationMixer.transition(to: Stomp.clipID, blendDuration: 0.2, startTime: Double(Stomp.start))
    }

    private func advanceStomp(scaleFactor: CGFloat) {
        guard let stomp, let target = targetWindow else { finishKick(); return }
        gazeTarget = stompSpot
        if kickPhase == .squatting {
            // Deep down, to jump as high as possible.
            wantedCrouch = 13 * sin(min(kickTime / stomp.windUp, 1) * .pi)
            guard kickTime >= stomp.windUp else { return }
            kickTime -= stomp.windUp
            kickPhase = .stomping
            kickStartHips = hipsWithoutSink
        }
        let time = min(kickTime, stomp.airTime), share = time / stomp.airTime
        isOffTheGround = true
        characterNode.position.y = stompSpot.y + stomp.rise(at: time) * scaleFactor
        airborneHips = kickStartHips + (89 - kickStartHips) * min(share * 3, 1)
        if let now = animationMixer.currentTime(of: Stomp.clipID) {
            animationMixer.setRate(Double(min(max((stomp.clipTime(at: time) - CGFloat(now)) / max(frameDelta, 0.004), 0), 3)), for: Stomp.clipID)
        }
        guard kickTime >= stomp.airTime else { return }

        // The window takes most of the blow. The pet breaks through and comes down in front of it.
        target.stomp(at: CGPoint(x: stompSpot.x, y: stompSpot.y - 4), speed: stomp.speed * 0.8 * scaleFactor)
        releaseTarget()
        KickSounds.shared.kick()
        KickSounds.shared.landing(force: 1)
        absorb(speed: stomp.speed * 0.6, since: 0)
        self.stomp = nil
        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width, roll = 340 * scaleFactor
        let nearSide: CGFloat = stompSpot.x < target.frame.midX ? -1 : 1
        let direction = [nearSide, -nearSide].first { stompSpot.x + $0 * roll > left + 60 && stompSpot.x + $0 * roll < left + currentScreenSize.width - 60 } ?? -nearSide
        let below = surfaceBelowPet(excluding: kickedWindowIDs).window
        startFall(
            velocity: CGVector(dx: direction * 70 * scaleFactor, dy: -stomp.speed * 0.35 * scaleFactor), direction: direction,
            onto: below, scaleFactor: scaleFactor
        )
    }

    // MARK: Running up

    private func startRunUp(scaleFactor: CGFloat) {
        characterNode.position.y = 0
        isOffTheGround = false
        airborneHips = nil
        kickPlan = makeKickPlan(isOnFloor: true, scaleFactor: scaleFactor)
        if let kickPlan {
            targetWindow?.expectKick(at: kickPlan.contact)
        } else if let target = targetWindow {
            // Out of reach for any jump, so bring it down with a rope instead.
            let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
            let plan = PullPlan.make(
                window: target.frame, petX: characterNode.position.x,
                arena: KickPlan.Arena(minX: left, maxX: left + currentScreenSize.width), scale: scaleFactor,
                facing: sin(characterNode.eulerAngles.y)
            )
            pullPlan = plan
            target.expectHook(at: plan.hook)
        }
        let x = CGFloat(characterNode.position.x)
        if let start = kickPlan?.runUpStart {
            turn(start >= x ? 1 : -1, distance: abs(start - x), then: .backingUp)
        } else if let kickPlan {
            // Always towards the window, also when the kick starts right here.
            turn(kickPlan.direction, distance: abs(kickPlan.launch.x - x), then: .runningUp)
        } else if let pullPlan {
            turn(abs(pullPlan.readyX - x) < 2 ? pullPlan.direction : pullPlan.readyX > x ? 1 : -1, distance: abs(pullPlan.readyX - x), then: .runningUp)
        }
    }

    /// True once the pet faces the way it is going to run. For a short run it has to be turned all the way, because
    /// there is no time left to do it on the way.
    private var isFacingRun: Bool {
        sin(characterNode.eulerAngles.y) * kickRunDirection > (kickRunDistance > 140 ? 0.6 : 0.99)
    }

    /// Turns on the spot if needed, and then starts to run.
    private func turn(_ direction: CGFloat, distance: CGFloat, then phase: KickPhase) {
        kickRunDirection = direction
        kickRunDistance = distance
        phaseAfterTurn = phase
        stepLength = 1
        if isFacingRun {
            startRunning(scaleFactor: characterNode.scale.x)
        } else {
            kickPhase = .turning
            if !isIdleBreathing { playIdleBreathing(blendInDuration: 0.25) }
        }
    }

    private func startRunning(scaleFactor: CGFloat) {
        kickPhase = phaseAfterTurn
        isIdleBreathing = false
    }

    private func runToWindow(deltaTime: CGFloat, scaleFactor: CGFloat) {
        if let plan = kickPlan {
            if run(to: plan.launch.x, arrivingAt: plan.approachSpeed, stride: plan.clip.stride, deltaTime: deltaTime, scaleFactor: scaleFactor) { startKick(plan) }
            return
        }
        guard let plan = pullPlan else { finishKick(); return }
        if run(to: plan.readyX, arrivingAt: 40, deltaTime: deltaTime, scaleFactor: scaleFactor) {
            kickPhase = .twirling
            kickTime = 0
            kickVelocity = .zero
            stepLength = 1
            desiredYawAngle = plan.direction * .pi / 2
            animationMixer.transition(to: hookReadyClipID, blendDuration: 0.22, rate: 0.4, startTime: 0)
        }
    }

    /// Runs along the floor, speeding up and slowing down the way a person does. Returns true on arrival.
    /// `stride` is where in the stride the pet has to be by then.
    private func run(to targetX: CGFloat, arrivingAt endSpeed: CGFloat, stride: CGFloat? = nil, deltaTime: CGFloat, scaleFactor: CGFloat) -> Bool {
        let left = targetX - characterNode.position.x
        let direction: CGFloat = abs(left) < 1 ? kickRunDirection : left > 0 ? 1 : -1
        let distance = abs(left) / scaleFactor, end = endSpeed / scaleFactor
        desiredYawAngle = direction * .pi / 2
        let before = max(kickVelocity.dx * direction, 0) / scaleFactor
        let facing = min(max((sin(characterNode.eulerAngles.y) * direction - 0.1) / 0.7, 0), 1)
        let pace = Pace.eager, top = PetConfig.runSpeed
        let speed = pace.speed(after: deltaTime, from: before, top: top * facing, distance: distance, endSpeed: end)
        kickVelocity.dx = speed * direction * scaleFactor
        wantedLean = lean(from: before, to: speed)

        var start = Footwork.rightFootFirst, hurry: CGFloat = 1
        if let stride {
            // Set off with the foot that makes it come out right, and fine-tune on the way.
            let coming = pace.strides(distance: distance, from: speed, top: top, endSpeed: end, gait: isStepping ? gait : nil)
            if let strideNow {
                hurry = Footwork.correction(stride: strideNow, goal: stride, coming: coming)
            } else {
                start = Footwork.start(goal: stride, coming: coming)
            }
        }
        showGait(at: speed, pace: pace, startingAt: start, hurry: hurry)
        if stride != nil {
            // The last step reaches out in front to stop the body.
            let toGo = distance / max(speed, 1), reach = 1 - min(toGo / 0.24, 1)
            stepLength += (1 - stepLength) * reach * reach * (3 - 2 * reach)
        }

        if speed * deltaTime >= distance || abs(left) < 1.5 {
            characterNode.position.x = targetX
            arrivedEarlyBy = max(deltaTime - distance / max(speed, 1), 0)
            return true
        }
        characterNode.position.x += kickVelocity.dx * deltaTime
        return false
    }

    // MARK: Kicking

    private func startKick(_ plan: KickPlan) {
        kickPhase = .kicking
        // The run usually ends part of the way through a frame. Losing the rest would show as a hitch.
        kickTime = arrivedEarlyBy
        arrivedEarlyBy = 0
        stepLength = 1
        isOffTheGround = plan.style == .leap
        // Never the same kick twice in a row when more than one fits.
        kickVariation += Int.random(in: 1...2)
        kickStartHips = hipsWithoutSink
        desiredYawAngle = plan.direction * .pi / 2
        animationMixer.transition(to: plan.clip.id, blendDuration: plan.style == .planted ? 0.16 : 0.12, startTime: Double(max(plan.clipTime(at: 0), 0)))
        guard plan.style != .leap else { return }
        characterNode.position.x = plan.position(at: kickTime, scale: characterNode.scale.x).x
        playKick(plan, at: kickTime)
    }

    /// Keeps the clip, and in a jump the height of the body, exactly where the plan has them.
    private func playKick(_ plan: KickPlan, at time: CGFloat) {
        if let now = animationMixer.currentTime(of: plan.clip.id) {
            let rate = (plan.clipTime(at: time) - CGFloat(now)) / max(frameDelta, 0.004)
            animationMixer.setRate(Double(min(max(rate, 0), 4)), for: plan.clip.id)
        }
        guard case .flying(let jump) = plan.style else { return }
        if time < jump.landing {
            isOffTheGround = time > KickJump.takeOff * 0.8
            // The run ends with the hips a little above or below standing height.
            let left = max(1 - time / KickJump.takeOff, 0)
            airborneHips = jump.hips(at: time) + (kickStartHips - KickJump.hipsStanding) * left * left
        } else if airborneHips != nil {
            airborneHips = nil
            isOffTheGround = false
            absorb(speed: jump.landingSpeed - 130, since: time - jump.landing)
            KickSounds.shared.landing(force: 0.55)
            kickEffects.dust(at: CGPoint(x: characterNode.position.x, y: 0), strength: 0.45)
        }
    }

    /// The sole meets the window.
    private func land(_ plan: KickPlan, scaleFactor: CGFloat) {
        #if DEBUG
        kickMark = plan.contact
        print("KICK used \(plan.clip.id)")
        #endif
        kickPhase = .followingThrough
        kickTime = 0
        #if DEBUG
        FrameLog.shared.mark("foot lands", at: CACurrentMediaTime())
        #endif
        targetWindow?.kick(at: plan.contact, direction: plan.direction)
        releaseTarget()
        KickSounds.shared.kick()
        // The window takes some of the speed with it, so the steps that follow are shorter.
        stepLength = plan.clip.followThrough
        if plan.style == .leap {
            // In the air there is nothing to push against, so the pet bounces back a little.
            let falling = plan.launchVelocity.dy - KickPlan.gravity(scale: scaleFactor) * plan.timeToContact
            startFall(
                velocity: CGVector(dx: -plan.direction * 40 * scaleFactor, dy: falling), direction: plan.direction,
                onto: surfaceBelowPet(excluding: kickedWindowIDs).window, scaleFactor: scaleFactor
            )
        }
    }

    private func followThrough(scaleFactor: CGFloat) {
        guard let plan = kickPlan else { finishKick(); return }
        let time = plan.timeToContact + kickTime
        let position = plan.position(at: time, scale: scaleFactor)
        characterNode.position = SCNVector3(position.x, position.y, 0)
        clampCharacterWorldX()
        playKick(plan, at: time)
        // Let the leg come down and the weight settle before doing anything else.
        if plan.clipTime(at: time) > plan.clip.end { watch(on: nil) }
    }

    /// Stands still for a moment and looks at the damage.
    private func watch(on support: MacPetWindow?) {
        kickPhase = .watching
        kickTime = 0
        kickSupport = support
        kickVelocity = .zero
        isOffTheGround = false
        airborneHips = nil
        stepLength = 1
        if let direction = kickPlan?.direction ?? pullPlan?.direction ?? wreckage.last.map({ $0.center.x > characterNode.position.x ? 1 : -1 }) {
            desiredYawAngle = direction * 1.22
        }
        playIdleBreathing(blendInDuration: 0.38)
    }

    private func finishKick() {
        kickPhase = .none
        kickPlan = nil
        pullPlan = nil
        fall = nil
        stomp = nil
        kickReach = nil
        rope?.remove()
        rope = nil
        ropeWork = nil
        ropeLength = 0
        gazeTarget = nil
        airborneHips = nil
        isOffTheGround = false
        stepLength = 1
        // Only left over when something interrupted the kick: put the window back.
        targetWindow?.cancel()
        targetWindow = nil
        if let window = kickSupport {
            isOnWindowTop = true
            currentSupportWindow = window
            lastSupportWindowFrame = window.frame
        }
        kickSupport = nil
    }

    // MARK: Falling and landing

    /// Lets the knees take up a landing at `speed`, in centimetres per second, that happened `since` seconds ago.
    private func absorb(speed: CGFloat, since: CGFloat) {
        let speed = min(max(speed, 0), 700)
        bodySink.velocity += speed
        bodySink.value += speed * since
    }

    /// Falls under gravity from here, onto `support` or the floor.
    private func startFall(velocity: CGVector, direction: CGFloat, onto support: MacPetWindow?, scaleFactor: CGFloat) {
        let start = CGPoint(x: characterNode.position.x, y: characterNode.position.y)
        let ground = support.map { windowTopSceneY($0) } ?? 0
        let duration = LandingMove.fallTime(drop: start.y - ground, upwardSpeed: velocity.dy, gravity: KickPlan.gravity(scale: scaleFactor))
        // Roll after a big drop, if there is room for it.
        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
        let end = start.x + velocity.dx * duration + direction * (LandingMove.roll.travel.distances.last ?? 0) * scaleFactor
        let hasRoom = support == nil && end > left + 60 && end < left + currentScreenSize.width - 60
        let isHigh = start.y - ground > 110 * scaleFactor
        fall = Fall(
            start: start, velocity: velocity, ground: ground, support: support, duration: duration,
            move: isHigh && hasRoom ? .roll : .crouch, direction: direction, hipsAtStart: hipsWithoutSink
        )
        kickPhase = .falling
        kickTime = 0
        isOffTheGround = true
        desiredYawAngle = direction * .pi / 2
    }

    private func advanceFall(scaleFactor: CGFloat) {
        guard var fall else { finishKick(); return }
        let gravity = KickPlan.gravity(scale: scaleFactor), t = min(kickTime, fall.duration), left = fall.duration - t
        characterNode.position.x = fall.start.x + fall.velocity.dx * t
        characterNode.position.y = fall.start.y + fall.velocity.dy * t - gravity * t * t / 2
        clampCharacterWorldX()
        let share = t / max(fall.duration, 0.01)
        airborneHips = fall.hipsAtStart + (fall.move.hips - fall.hipsAtStart) * share * share * (3 - 2 * share)
        // The landing clip starts in the air, and has to reach the ground together with the pet.
        if !fall.isMoving, left <= fall.move.touchdown / 0.55 {
            fall.isMoving = true
            self.fall = fall
            let rate = min(fall.move.touchdown / max(left, 0.05), 1)
            animationMixer.transition(
                to: fall.move.id, blendDuration: min(0.24, left), rate: Double(rate),
                startTime: Double(max(fall.move.touchdown - left * rate, 0))
            )
        }
        guard kickTime >= fall.duration else { return }

        characterNode.position.y = fall.ground
        isOffTheGround = false
        airborneHips = nil
        animationMixer.setRate(1, for: fall.move.id)
        let speed = gravity * fall.duration - fall.velocity.dy
        absorb(speed: speed / scaleFactor - fall.move.sinkSpeed, since: kickTime - fall.duration)
        kickEffects.dust(at: CGPoint(x: characterNode.position.x, y: fall.ground), strength: min(speed / 1100, 0.9))
        KickSounds.shared.landing(force: speed / 1100)
        kickPhase = .landing
        kickTime = 0
        self.fall?.touchdownX = characterNode.position.x
    }

    /// Follows the landing move until the pet is on its feet, then goes on with the kick.
    private func recoverFromFall(scaleFactor: CGFloat) {
        guard let fall else { finishKick(); return }
        let time = fall.move.touchdown + kickTime
        characterNode.position.x = fall.touchdownX + fall.direction * fall.move.travel.distance(at: time) * scaleFactor
        if let support = fall.support {
            let left = windowWorldX(support)
            characterNode.position.x = min(max(characterNode.position.x, left + 24), left + support.frame.w - 24)
        }
        clampCharacterWorldX()
        guard time > fall.move.end else { return }
        let speed = fall.move.travel.speed(at: time)
        self.fall = nil
        if targetWindow == nil {
            watch(on: fall.support)
        } else {
            kickVelocity = CGVector(dx: fall.direction * max(speed, 0) * scaleFactor, dy: 0)
            startRunUp(scaleFactor: scaleFactor)
        }
    }

    // MARK: Pulling

    /// Throws a hook, then hauls the window down with both feet on the ground.
    private func pull(scaleFactor: CGFloat) {
        guard let plan = pullPlan, let window = targetWindow else { finishKick(); return }
        let direction = plan.direction
        // Angles count from the direction the pet faces, so everything is mirrored on the other side.
        func spin(_ degrees: CGFloat, radius: CGFloat) -> (angle: CGFloat, radius: CGFloat) {
            let angle = degrees * .pi / 180
            return (direction > 0 ? angle : .pi - angle, radius * scaleFactor)
        }
        let hand = ropeHands?.front ?? CGPoint(x: characterNode.position.x, y: 120 * scaleFactor)
        func distance(to point: CGPoint) -> CGFloat { hypot(point.x - hand.x, point.y - hand.y) }

        switch kickPhase {
        case .twirling:
            // Swing the hook in a circle to build up speed.
            let t = min(kickTime / 0.7, 1), turned = -90 + 600 * pow(t, 1.3)
            wantedCrouch = 4
            ropeWork = RopeWork(hook: plan.hook, spin: spin(turned, radius: 14 + 28 * min(t * 3, 1)), tail: 0, coil: 1, grip: min(kickTime / 0.2, 1))
            guard t >= 1 else { return }
            kickPhase = .throwingHook
            kickTime = 0
            hookFlight = nil
            throwStartX = characterNode.position.x
            animationMixer.transition(to: hookThrowClipID, blendDuration: 0.2, startTime: Double(HookThrow.start))

        case .throwingHook:
            // Lunge forward and let go on the way up.
            let swing = HookThrow.release - HookThrow.start, rest = HookThrow.end - HookThrow.release
            // After letting go, the arm stays up and the body comes to rest while the hook is in the air.
            let clip = kickTime < swing ? HookThrow.start + kickTime : HookThrow.release + rest * (1 - exp(-(kickTime - swing) / rest))
            characterNode.position.x = throwStartX + direction * HookThrow.travel.distance(at: clip) * scaleFactor
            if let now = animationMixer.currentTime(of: hookThrowClipID) {
                animationMixer.setRate(Double(min(max((clip - CGFloat(now)) / max(frameDelta, 0.004), 0), 3)), for: hookThrowClipID)
            }
            if hookFlight == nil, kickTime < swing {
                ropeWork = RopeWork(
                    hook: plan.hook, spin: spin(510 + 270 * kickTime / swing, radius: 42 + 10 * kickTime / swing), tail: 0, coil: 1,
                    grip: max(1 - kickTime / 0.12, 0)
                )
                return
            }
            let flight = hookFlight ?? Throw(from: ropeHook, to: plan.hook, gravity: KickPlan.gravity(scale: scaleFactor))
            if hookFlight == nil { KickSounds.shared.whoosh() }
            hookFlight = flight
            let time = min(kickTime - swing, flight.duration)
            // The rope runs out behind the hook with some slack.
            let hook = flight.position(at: time)
            ropeLength = max(distance(to: hook) * 1.04 + 10 * scaleFactor, ropeLength)
            ropeWork = RopeWork(hook: hook, length: ropeLength, tail: 0, coil: 1 - time / flight.duration)
            guard kickTime - swing >= flight.duration else { return }
            window.catchHook(at: plan.hook)
            KickSounds.shared.hook()
            kickPhase = .reelingIn
            kickTime = 0
            animationMixer.transition(to: reelInClipID, blendDuration: 0.3, rate: 1.8, startTime: 3)

        case .reelingIn:
            // Hand over hand until the rope is tight.
            let t = min(kickTime / 0.75, 1), tight = distance(to: plan.hook)
            ropeLength = max(ropeLength + (tight - ropeLength) * min(t * t * 0.35, 1), tight)
            wantedSpread = 46
            wantedCrouch = 3 + 4 * t
            ropeWork = RopeWork(hook: plan.hook, length: ropeLength, tail: 90 * t * scaleFactor, grip: min(kickTime / 0.3, 1))
            guard kickTime > 0.85 else { return }
            kickPhase = .pulling
            kickTime = 0
            heavesDone = 0

        default:
            heave(plan, window: window, scaleFactor: scaleFactor)
        }
    }

    /// Three heaves, each harder than the last, with the weight thrown back every time.
    private func heave(_ plan: PullPlan, window: FlyingWindow, scaleFactor: CGFloat) {
        let heaves = 3, heaveTime: CGFloat = 0.66
        let index = min(Int(kickTime / heaveTime), heaves - 1), within = min((kickTime - CGFloat(index) * heaveTime) / heaveTime, 1)
        // Throw the weight back quickly, hold, then ease off to take a new grip.
        let effort = within < 0.3 ? sin(within / 0.3 * .pi / 2) : within < 0.62 ? 1 : 1 - 0.8 * (within - 0.62) / 0.38
        let hold = min(kickTime / 0.2, 1), force = 0.8 + 0.1 * CGFloat(index)
        animationMixer.setRate(0.15, for: reelInClipID)
        wantedLean = -(0.1 + 0.27 * effort * force) * hold
        wantedCrouch = 7 + 13 * effort * force
        wantedSpread = 46
        if index >= heavesDone, within > 0.06 {
            heavesDone += 1
            window.weaken(at: plan.hook, by: 0.3 + 0.16 * CGFloat(index))
            kickEffects.dust(at: CGPoint(x: characterNode.position.x + plan.direction * 24 * scaleFactor, y: 0), strength: 0.3)
        }

        let strain = CGFloat(index) * 0.27 + effort * (0.3 + 0.08 * CGFloat(index)) + 0.02 * sin(kickTime * 46) * effort
        window.strain(strain, direction: plan.direction)
        let hook = window.moved(plan.hook), hand = ropeHands?.front ?? hook
        ropeLength = hypot(hook.x - hand.x, hook.y - hand.y) * 0.997
        ropeWork = RopeWork(hook: hook, length: ropeLength, tail: 115 * scaleFactor, grip: 1, holdsStill: hold)
        guard index == heaves - 1, within > 0.34 else { return }

        window.tearLoose(at: hook, towards: hand)
        releaseTarget()
        KickSounds.shared.crash(force: 0.35)
        // The rope goes slack all at once, so the pet loses its balance backwards.
        kickPhase = .stumbling
        kickTime = 0
        kickVelocity = CGVector(dx: -plan.direction * 165 * scaleFactor, dy: 0)
        playIdleBreathing(blendInDuration: 0.5)
    }

    /// Takes a few steps back to find its balance, and drops the rope.
    private func stumble(deltaTime: CGFloat, scaleFactor: CGFloat) {
        guard let plan = pullPlan, let window = wreckage.last else { watch(on: nil); return }
        kickVelocity.dx *= exp(-4.5 * deltaTime)
        characterNode.position.x += kickVelocity.dx * deltaTime
        clampCharacterWorldX()
        let left = max(1 - kickTime / 0.5, 0)
        wantedLean = -0.24 * left
        wantedCrouch = 12 * left
        if rope != nil {
            ropeWork = RopeWork(hook: window.moved(plan.hook), length: ropeLength, tail: 115 * scaleFactor, grip: max(1 - kickTime / 0.16, 0), holdsStill: 1)
            if kickTime > 0.16, let rope {
                droppedRope?.rope.remove()
                droppedRope = (rope, window, plan.hook, 1)
                self.rope = nil
                ropeWork = nil
            }
        }
        if kickTime > 0.75 { watch(on: nil) }
    }

    private func updateDroppedRope(deltaTime: CGFloat, scaleFactor: CGFloat) {
        guard var dropped = droppedRope else { return }
        if dropped.window.isLeaving { dropped.opacity -= deltaTime / 0.5 }
        guard dropped.opacity > 0 else {
            dropped.rope.remove()
            droppedRope = nil
            return
        }
        dropped.rope.fade(dropped.opacity)
        dropped.rope.update(
            hands: nil, hookAt: dropped.window.moved(dropped.hook), length: nil, tailLength: 115 * scaleFactor, coilLeft: 0,
            gravity: KickPlan.gravity(scale: scaleFactor), depth: 6, deltaTime: deltaTime
        )
        droppedRope = dropped
    }

    /// Puts the hands on the rope and draws it, once the pose for this frame is known.
    private func handleRope(scaleFactor: CGFloat) {
        guard var work = ropeWork, let arms, let plan = pullPlan, cachedClimbHands.count == 2, let hips = cachedHipsNode else {
            ropeHands = nil
            return
        }
        let left = cachedClimbHands[0], right = cachedClimbHands[1], down = simd_float3(0, -1, 0)
        let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        /// Moves the palm of a hand to `target`. The wrist is what the arm can move, so keep the distance to it.
        func move(_ arm: Limb, _ palm: SCNNode, to target: simd_float3, share: CGFloat) {
            let now = palm.presentation.simdWorldPosition, wrist = arm.endPosition
            arm.reach(wrist + (target - now) * Float(share), turn: still, fold: down)
        }
        var hands: (front: simd_float3, back: simd_float3)
        if let spin = work.spin {
            let middle = hips.presentation.simdWorldPosition, reach = Float(scaleFactor), z = right.presentation.simdWorldPosition.z
            let around = simd_float3(Float(cos(spin.angle)), Float(sin(spin.angle)), 0)
            let target = simd_float3(middle.x + Float(plan.direction) * 27 * reach, middle.y + 12 * reach, z) - around * 5 * reach
            move(arms.right, right, to: target, share: work.grip)
            let palm = right.presentation.simdWorldPosition
            hands = (palm, left.presentation.simdWorldPosition)
            work.hook = CGPoint(x: CGFloat(palm.x) + cos(spin.angle) * spin.radius, y: CGFloat(palm.y) + sin(spin.angle) * spin.radius)
            work.length = spin.radius
        } else {
            // The rope runs from the hook to the chest, and the hands stay on it wherever the arms want to go.
            let chest = (bodyParts.last?.bone ?? hips).presentation.simdWorldPosition, unit = Float(scaleFactor)
            let anchor = simd_float3(chest.x + Float(plan.direction) * 9 * unit, chest.y - 10 * unit, chest.z)
            let along = simd_normalize(simd_float3(Float(work.hook.x), Float(work.hook.y), anchor.z) - anchor)
            for (arm, palm, place) in [(arms.left, left, Float(43)), (arms.right, right, Float(24))] where work.grip > 0.01 {
                let now = palm.presentation.simdWorldPosition
                let own = min(max(simd_dot(now - anchor, along), 12 * unit), 48 * unit)
                let spot = own + (place * unit - own) * Float(work.holdsStill)
                var target = anchor + along * spot
                target.z += (now.z - anchor.z) * 0.25
                move(arm, palm, to: target, share: work.grip)
            }
            let l = left.presentation.simdWorldPosition, r = right.presentation.simdWorldPosition
            // While the hook flies, the rope runs out of the hand that threw it.
            hands = work.grip < 0.01 || simd_dot(r - anchor, along) > simd_dot(l - anchor, along) ? (r, l) : (l, r)
        }
        func flat(_ point: simd_float3) -> CGPoint { CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)) }
        ropeHands = (flat(hands.front), flat(hands.back))
        ropeHook = work.hook
        if rope == nil { rope = Rope(kit: kickEffects.ropeKit, scene: scene, hand: flat(hands.back), hookAt: work.hook, tailLength: work.tail, scale: scaleFactor) }
        rope?.update(
            hands: (flat(hands.front), flat(hands.back)), hookAt: work.hook, length: work.length, tailLength: work.tail, coilLeft: work.coil,
            gravity: KickPlan.gravity(scale: scaleFactor), depth: CGFloat(hands.front.z), deltaTime: frameDelta
        )
    }

    /// The window is loose, so it no longer depends on what the pet does.
    private func releaseTarget() {
        guard let window = targetWindow else { return }
        wreckage.append(window)
        targetWindow = nil
    }

    private var kickedWindowIDs: Set<Int> {
        Set(wreckage.map(\.id) + [targetWindow?.id].compactMap { $0 })
    }

    /// The highest window top under the pet that is not hidden behind another window, or the floor.
    private func surfaceBelowPet(excluding excludedIDs: Set<Int>) -> (y: CGFloat, window: MacPetWindow?) {
        let x = CGFloat(characterNode.position.x), y = CGFloat(characterNode.position.y)
        let myPID = ProcessInfo.processInfo.processIdentifier
        let screen = activeScreenFrame
        let left = CGFloat(activeDesktopIndex) * currentScreenSize.width
        let order = (targetWindow ?? wreckage.last)?.window.windowsFrontToBack ?? []
        var best: (y: CGFloat, window: MacPetWindow?) = (0, nil)
        for window in visibleWindowsSnapshot() where window.pid != myPID && !excludedIDs.contains(window.id) && windowTopAllowsClimbing(window) {
            let minX = windowWorldX(window), top = windowTopSceneY(window)
            guard x >= minX, x <= minX + window.frame.w, top <= y + 6, top > best.y else { continue }
            let landing = CGPoint(x: screen.minX + x - left, y: window.frame.y + 4)
            let front = order.first { !excludedIDs.contains($0.id) && $0.frame.contains(landing) }
            if front == nil || front?.id == window.id { best = (top, window) }
        }
        return best
    }

    #if DEBUG
    private func soleOffset(from point: CGPoint) -> CGVector? {
        let side = kickPlan?.clip.kicksWithRightFoot == false ? "Left" : "Right"
        guard let ankle = characterNode.childNode(withName: "mixamorig_\(side)Foot", recursively: true)?.presentation.worldPosition,
              let toe = characterNode.childNode(withName: "mixamorig_\(side)Toe_End", recursively: true)?.presentation.worldPosition else { return nil }
        return CGVector(dx: (ankle.x + toe.x) / 2 - point.x, dy: (ankle.y + toe.y) / 2 - point.y)
    }
    #endif

    // MARK: - Dance Pack Animations

    /// Stops locomotion/support states so a scripted dance can run from the floor.
    private func resetStateForScriptedDanceAtGround() {
        isObeyingSit = false
        if isWallSitting || isPlayingWallSitTransition {
            wallSitAnimation?.stop()
            characterNode.removeAction(forKey: "wallSitYOffset")
            characterNode.removeAction(forKey: "wallSitIdleYOffset")
            characterNode.removeAction(forKey: "wallSitStandUpYOffset")
            characterNode.removeAction(forKey: "wallSitRotation")
            isWallSitting = false
            isPlayingWallSitTransition = false
        }
        if isSitting || isWalkingToSit || isPlayingSitDown {
            sitStandAnimation?.stop()
            isWalkingToSit = false
            isPlayingSitDown = false
            scriptedSitCornerX = nil
            isSitting = false
            isStandingUp = false
            positionBeforeSitToStand = nil
        }
        stopDance()
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        if isWalking { walkingAnimation?.stop(); textingWhileWalkingAnimation?.stop(); isWalking = false }
        if isRunning { fastRunAnimation?.stop(); isRunning = false }
        if isSlowRunning { slowRunAnimation?.stop(); isSlowRunning = false }
        if isJumping { jumpOverAnimation?.stop(); isJumping = false; activeJumpBoundaryX = nil }
        if isClimbing { climbingAnimation?.stop(); isClimbing = false; isAligningToClimbEdge = false; isPullingUpOverLedge = false; pullUpAnchorHandIndex = nil }
        if isClimbingRope { climbingRopeAnimation?.stop(); isClimbingRope = false }
        isFalling = false
        verticalVelocity = 0
        isOnWindowTop = false
        currentSupportWindow = nil
        lastSupportWindowFrame = nil
        if isVoiceChatActive { stopVoiceChatAnimation() }
    }

    /// Places the pet on the ground at its current horizontal position (clamped to safe screen margins)
    /// and plays one dance sequence.
    func playDanceSequenceCenteredOnActiveDesktop(files: [String]) {
        guard !characterNode.isHidden else { return }
        if isPetDropInProgress || isKicking { return }

        let screenWidth = currentScreenSize.width > 0 ? currentScreenSize.width : activeScreenFrame.width
        let spaceMinX = CGFloat(activeDesktopIndex) * screenWidth + 90.0
        let spaceMaxX = CGFloat(activeDesktopIndex + 1) * screenWidth - 90.0
        let safeX = min(max(characterNode.position.x, spaceMinX), max(spaceMaxX, spaceMinX))

        resetStateForScriptedDanceAtGround()
        characterNode.position = SCNVector3(safeX, 0, 0)
        desiredYawAngle = 0
        lastActivityTime = CACurrentMediaTime()

        playDanceSequence(files: files)
    }

    /// Play a list of animation files one after another in sequence with background preloading
    /// (zero main-thread XML parse stalls) and seamless quintic crossfades between moves.
    func playDanceSequence(files: [String]) {
        stopDance(resumeIdle: false)
        stopAllIdleAnimations()
        stopAllMouseBehaviors()
        danceGeneration &+= 1
        let generation = danceGeneration
        isDancing = true
        desiredYawAngle = 0
        playNextInSequence(files: files, index: 0, generation: generation)
    }

    private func preloadDanceTemplates(file: String) {
        dancePreloadLock.lock()
        let alreadyCached = preloadedDanceTemplates[file] != nil
        dancePreloadLock.unlock()
        guard !alreadyCached else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let templates = AnimationHelper.loadAnimationTemplates(from: file)
            guard let self, !templates.isEmpty else { return }
            self.dancePreloadLock.lock()
            self.preloadedDanceTemplates[file] = templates
            self.dancePreloadLock.unlock()
        }
    }

    private func playNextInSequence(files: [String], index: Int, generation: UInt64) {
        guard isDancing, generation == danceGeneration, index < files.count else {
            if generation == danceGeneration {
                stopDance()
            }
            return
        }

        let file = files[index]
        // Preload the *next* dance clip asynchronously so the transition has zero parse latency.
        if index + 1 < files.count {
            preloadDanceTemplates(file: files[index + 1])
        }

        dancePreloadLock.lock()
        let cached = preloadedDanceTemplates.removeValue(forKey: file)
        dancePreloadLock.unlock()

        if let templates = cached {
            activateDanceClip(file: file, templates: templates, files: files, index: index, generation: generation)
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let templates = AnimationHelper.loadAnimationTemplates(from: file)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isDancing, self.danceGeneration == generation else { return }
                    self.activateDanceClip(file: file, templates: templates, files: files, index: index, generation: generation)
                }
            }
        }
    }

    private func activateDanceClip(
        file: String,
        templates: [AnimationHelper.AnimationTemplate],
        files: [String],
        index: Int,
        generation: UInt64
    ) {
        guard isDancing, generation == danceGeneration else { return }
        guard !templates.isEmpty else {
            playNextInSequence(files: files, index: index + 1, generation: generation)
            return
        }

        let previousClipID = activeDanceClipID
        let clipID = "dance_\(generation)_\(index)"
        let config = PetAnimationMixer.ClipConfig(
            isLooping: false,
            groundingMode: .antiPenetrationOnly,
            stabilizeHipsXZ: false
        )
        let players = animationMixer.registerTemplates(id: clipID, templates: templates, config: config)
        guard !players.isEmpty else {
            playNextInSequence(files: files, index: index + 1, generation: generation)
            return
        }

        currentDanceFile = file
        activeDanceClipID = clipID
        activeDancePlayers = players

        let blend: TimeInterval = 0.30
        animationMixer.transition(
            to: clipID,
            blendDuration: blend,
            rate: 1.0,
            startTime: 0,
            completionLeadOut: blend
        ) { [weak self] in
            guard let self, self.isDancing, self.danceGeneration == generation else { return }
            self.playNextInSequence(files: files, index: index + 1, generation: generation)
        }

        if !previousClipID.isEmpty {
            animationMixer.scheduleUnregister(id: previousClipID)
        }
    }

    /// Play a single dance animation (one-shot, then return to idle).
    func playDance(file: String) {
        playDanceSequence(files: [file])
    }

    func stopDance(resumeIdle: Bool = true) {
        danceGeneration &+= 1
        let previousClipID = activeDanceClipID
        if !previousClipID.isEmpty {
            animationMixer.cancelCompletion(for: previousClipID)
            animationMixer.scheduleUnregister(id: previousClipID)
        }
        dancePreloadLock.lock()
        preloadedDanceTemplates.removeAll()
        dancePreloadLock.unlock()

        activeDancePlayers = []
        activeDanceClipID = ""
        isDancing = false
        currentDanceFile = ""
        lastActivityTime = CACurrentMediaTime()
        if resumeIdle && !isWalking && !isRunning && !isSlowRunning && !isClimbing && !isClimbingRope && !isFalling {
            playIdleBreathing(blendInDuration: 0.30)
        }
    }
}
