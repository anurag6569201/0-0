import SceneKit

struct PetConfig {
    // MARK: - Character Settings
    /// Ch29 is ~80% as tall as Akai; 1.75 keeps similar on-screen size to the old 1.4 default.
    static let defaultCharacterScale: CGFloat = 1.75
    /// How big whoever is on stage is, next to the first character.
    static var figureSize: CGFloat = 1
    static var characterScale: SCNVector3 {
        let scale = defaultCharacterScale * figureSize
        return SCNVector3(scale, scale, scale)
    }
    /// Full mesh height in model centimeters (Ch29).
    static let characterHeight: CGFloat = 160.0
    /// mixamorig_Neck bind Y in model centimeters (Ch29). Used if the joint is missing.
    static let neckHeight: CGFloat = 130.0
    /// AABB used for window overlap / climb-top tests, in unscaled model units.
    static let collisionWidth: CGFloat = 32.0
    static let collisionHeight: CGFloat = 64.0
    /// Sit-to-stand clip hip Z travel after retarget onto Ch29.
    static let wallSitStandUpLocalZSlide: CGFloat = 46.1
    
    // MARK: - Animation Speeds & Durations
    /// Base clip contact speeds match measured Ch29 sole-contact speeds so feet do not slide.
    /// Linear scaling with characterScale ensures natural human step cadence (no slow-motion at larger sizes).
    static let walkSpeed: CGFloat = 148.0
    static let runSpeed: CGFloat = 523.0
    static let slowRunSpeed: CGFloat = 330.0

    static let fallDuration: TimeInterval = 0.05
    static let standUpDuration: TimeInterval = 0.3
    static let overlapDuration: TimeInterval = 0.2
    static let transitionDuration: CGFloat = 0.3
    static let jumpSpeed: CGFloat = 360.0 // Matches jump clip travel
    static let jumpPrepareDistance: CGFloat = 150.0 // Distance from edge to start/land jumping
    
    // MARK: - Climbing Physics & Speeds
    /// Base climbing speed in points per second (before scale factor).
    static var climbSpeed: CGFloat = 64.0
    static var climbSpeedMin: CGFloat = 48.0 // Minimum speed when exhausted
    static var climbSpeedMax: CGFloat = 80.0 // Maximum speed when fresh
    static var climbAcceleration: CGFloat = 10.0 // Speed increase per second
    static var climbDeceleration: CGFloat = 15.0 // Speed decrease per second
    static var ropeClimbSpeed: CGFloat = 47.0 // Rope cycle travel on Ch29
    
    // MARK: - Stamina System
    static var enableClimbingStamina: Bool = true
    static var maxStamina: Float = 100.0 // Maximum stamina
    static var staminaDrainRate: Float = 5.0 // Stamina drain per second while climbing
    static var staminaRecoveryRate: Float = 15.0 // Stamina recovery per second when resting
    static var tiredThreshold: Float = 30.0 // Below this, character is visibly tired
    
    // MARK: - Grip & Slip Mechanics
    static var enableClimbingSlips: Bool = true
    static var baseSlipChance: Float = 0.02 // 2% chance per second of slipping
    static var slipDistance: CGFloat = 15.0 // How far to slide when slipping
    static var slipRecoveryTime: TimeInterval = 0.3 // Time to recover from slip
    static var microAdjustmentRange: CGFloat = 3.0 // Range for small grip adjustments
    
    // MARK: - Rest Mechanics
    static var enableClimbingRests: Bool = true
    static var restChancePerSecond: Float = 0.1 // Base chance to rest per second when tired
    static var restDurationMin: TimeInterval = 0.5 // Minimum rest duration
    static var restDurationMax: TimeInterval = 1.5 // Maximum rest duration
    static var restStaminaThreshold: Float = 50.0 // Below this, character may rest
    
    // MARK: - Lateral Sway Mechanics
    static var enableClimbingSway: Bool = true
    static var climbSwayAmplitude: CGFloat = 0.5
    static var climbSwayFrequency: Double = 0.3
    
    // MARK: - Height-Based Behavior
    static var shortClimbHeight: CGFloat = 200.0 // Short climbs (fast and confident)
    static var tallClimbHeight: CGFloat = 600.0 // Tall climbs (cautious and tiring)
    
    // MARK: - Fall Physics
    static let fallSpeed: CGFloat = 400.0 // Initial fall speed or legacy constant
    static let gravity: CGFloat = 1500.0 // Acceleration downwards (points/s²)
    static let maxFallSpeed: CGFloat = 2000.0 // Terminal velocity
    
    // MARK: - Positions
    static func startPos(for size: CGSize) -> SCNVector3 {
        return SCNVector3(size.width + 100, size.height + 200, 0)
    }
    
    static func groundPos(for size: CGSize) -> SCNVector3 {
        return SCNVector3(size.width - 200, 0, 0)
    }
    
    static func finalPos(for size: CGSize) -> SCNVector3 {
        return SCNVector3(50, 0, 0)
    }
    
    // MARK: - Asset Paths
    nonisolated static let characterModel = "Assets.scnassets/character.dae"
    /// `diffuse.png` without the shadows painted between the legs, now that there is real light.
    nonisolated static let diffuseTexture = "diffuse-clean.png"
    nonisolated static let originalDiffuseTexture = "diffuse.png"
    nonisolated static let specularTexture = "specular.png"
    /// `normal.png` without the prints on the clothes, which not every outfit has.
    nonisolated static let normalTexture = "normal-clean.png"
    /// The opposite of `glossiness.png`.
    nonisolated static let roughnessTexture = "roughness.png"
    /// Which garment each part of the texture belongs to.
    nonisolated static let garmentMap = "garments.dat"
    nonisolated static let assetsDirectory = "Assets.scnassets"
    static let walkingAnimationFile = "running/normal-walking.dae"
    static let fastRunAnimationFile = "running/fast-run.dae"
    static let slowRunAnimationFile = "running/slow-run.dae"
    static let lookAroundAnimationFile = "idle-state/look-around.dae"
    static let idleBreathingAnimationFile = "idle-state/standard-idle-2.dae"
    static let armStretchAnimationFile = "idle-state/arm-stretching.dae"
    static let neckStretchAnimationFile = "idle-state/neck-stretching.dae"
    static let yawnAnimationFile = "idle-state/Yawn.dae"
    static let idleLookingAnimationFile = "idle-state/idle-looking.dae"
    static let neutralIdleAnimationFile = "idle-state/neutral-idle.dae"
    static let boredIdleAnimationFile = "idle-state/bored.dae"
    static let thinkingIdleAnimationFile = "idle-state/thinking.dae"
    static let jumpOverAnimationFile = "transition/jump-over.dae"
    
    // Wall Sit Idle Animation Files
    static let wallSitTransitionAnimationFile = "wall-sit/stand-to-sit-in-wall.dae"
    static let wallSitIdleAnimationFile = "wall-sit/enjoying-while-sitting-in-wall.dae"
    static let wallSitToStandAnimationFile = "wall-sit/sit-to-stand-in-wall.dae"
    
    // Climbing Animation Files
    static var climbingStartAnimationFile = "climbing/climbing-start-in-place.dae"
    static var climbingMidAnimationFile = "climbing/climbing-mid-in-place.dae"
    static var climbingEndAnimationFile = "climbing/climbing-end-in-place.dae"
    static let rollAnimationFile = "kick/falling-to-roll.dae"
    static let jumpLandingAnimationFile = "kick/jump-landing.dae"
    static let reelInAnimationFile = "kick/pulling-rope.dae"
    static let stompAnimationFile = "dance/Free Test Pack/jump.dae"
    static let hookThrowAnimationFile = "dance/Free Test Pack/back flip to uppercut.dae"
    static var climbingRopeModel = "climbing/climbing-rope.dae"
    
    // Mouse Behavior Animation Files
    static let angryEmotionAnimationFile = "mouse_behavior/angry-emotion.dae"
    static let doubleHandWaveAnimationFile = "mouse_behavior/doublehand-wave.dae"
    static let oneHandWaveAnimationFile = "mouse_behavior/onehand-wave.dae"
    static let pointingGestureAnimationFile = "mouse_behavior/pointing-gesture.dae"
    static let surpriseAnimationFile = "mouse_behavior/surprise.dae"
    static let thoughtfulHeadNodAnimationFile = "mouse_behavior/thoughtful-head-nod.dae"
    
    // Chatting Animation Files
    static let bringPhoneToHandsAnimationFile = "chatting/bring-phone-to-hands.dae"
    static let bringPhoneToPocketAnimationFile = "chatting/bring-phone-to-pocket.dae"
    static let textingStyle1AnimationFile = "chatting/texting-style-1.dae"
    static let textingStyle2AnimationFile = "chatting/texting-style-2.dae"
    static let textingStyle3AnimationFile = "chatting/texting-style-3.dae"
    static let textingWhileWalkingAnimationFile = "chatting/texting-while-walking.dae"
    /// Playback speed multiplier for bringing the phone out to hands (2.0 = 2x speed).
    static let phoneBringingSpeedMultiplier: CGFloat = 2.0
    /// Playback speed multiplier for putting the phone back in pocket.
    static let phonePocketSpeedMultiplier: CGFloat = 2.0

    // Notification & Attention Auto-Minimization Settings
    /// Seconds before an expanded notification card automatically minimizes into a compact thought bubble.
    static let notificationAutoMinimizeDelay: TimeInterval = 5.5
    /// Seconds to wait before minimizing after the cursor leaves the expanded notification hover zone.
    static let notificationHoverExitMinimizeDelay: TimeInterval = 3.5
    
    // Sit / Stand (stable states)
    static let standingUpDownAnimationFile = "stable-states/standing-up-down.dae"
    /// Sitting pose used when character has reached the sit position (hold while seated).
    static let sitPositionAnimationFile = "stable-states/sit-position.dae"

    // Pet drop (summon: fall from top center, then stand)
    static let fallingFlatFreeAnimationFile = "falling/falling-flat-free.dae"
    static let afterFallingStandingAnimationFile = "falling/after-falling-standing.dae"
    
    // Landing Impact Animation Settings
    static let landingImpactAnimationFile = "falling/landing-impact.gif"
    static let landingImpactAudioFile = "falling/landing-impact.wav"
    static let landingImpactBaseSize: CGFloat = 100.0
    static let landingImpactFrameDuration: TimeInterval = 0.05
    static let landingImpactZOffset: CGFloat = 0.0
    static let landingImpactYOffset: CGFloat = -30.0
    /// Playback speed multiplier for landing impact visual effects, audio, and descent (2.0 = 2x speed).
    /// After impact, recovery and standing play at normal speed (1.0x).
    static let landingImpactSpeedMultiplier: Double = 2.0
    /// Timestamp (in seconds) within the landing impact audio file where the actual impact strike begins.
    static let landingImpactAudioStrikeOffset: TimeInterval = 0.844
    /// Unscaled base fall duration from top of the screen to ground at 1.0x speed.
    static let petDropBaseFallDuration: TimeInterval = 0.844
    /// Effective fall duration scaled by landingImpactSpeedMultiplier.
    static var petDropFallDuration: TimeInterval {
        petDropBaseFallDuration / max(0.1, landingImpactSpeedMultiplier)
    }
    
    // MARK: - Idle Animation Settings
    static let idleTimeout: TimeInterval = 5.0
    static let rotationTransitionDuration: TimeInterval = 0.5
    
    // Connected idle stories gradually become calmer as inactivity builds.
    static let relaxedIdleAfter: TimeInterval = 15.0
    static let drowsyIdleAfter: TimeInterval = 30.0
    static let attentiveStoryInterval: ClosedRange<TimeInterval> = 8.0...14.0
    static let relaxedStoryInterval: ClosedRange<TimeInterval> = 6.0...10.0
    static let drowsyStoryInterval: ClosedRange<TimeInterval> = 4.0...7.0
    static let idleStoryBlendDuration: TimeInterval = 0.35
    
    // Long Idle Settings (Stretch/Yawn)
    static let longIdleTimeout: TimeInterval = 30.0
    
    // Wall Sit Idle Timeout
    static let wallSitTimeout: TimeInterval = 10.0
    static let wallSitYOffset: CGFloat = -42.2 // Drop the sit pose onto the window edge (retuned for Ch29 hips)
    static let wallSitIdleYOffset: CGFloat = -72.5 // Extra drop so the idle loop's higher hips still sit on the edge
    
    
    // Sit Idle Settings (walk to corner and sit after prolonged inactivity)
    static let sitIdleTimeout: TimeInterval = 45.0
    /// Measured unscaled model cm from character root to the outermost back-of-head silhouette
    /// in `sit-position.dae` (33.5 cm), so multiplying by `characterScale` leans her head flush
    /// against the left edge of the desktop (`0.0 px` gap, zero clipping) at every scale.
    static let sitDistanceFromLeftEdge: CGFloat = 33.5
    
    // Random Scratch Settings
    static let scratchCheckInterval: TimeInterval = 5.0
    static let scratchChance: Double = 0.05 // 5% ₹chance per check
    
    // MARK: - Mouse Behavior Settings
    // Proximity detection (in screen points)
    static let mouseProximityNear: CGFloat = 250.0 // For waves and pointing
    static let mouseProximityClose: CGFloat = 200.0 // For surprise
    
    // Velocity tracking (points per second)
    static let mouseVelocityRapid: CGFloat = 800.0 // For angry emotion
    static let mouseVelocitySudden: CGFloat = 1500.0 // For surprise (sudden jumps)
    
    // Cooldown timers (seconds) - prevent spam
    static let angryEmotionCooldown: TimeInterval = 8.0
    static let doubleWaveCooldown: TimeInterval = 10.0
    static let oneHandWaveCooldown: TimeInterval = 5.0
    static let pointingCooldown: TimeInterval = 3.0
    static let surpriseCooldown: TimeInterval = 6.0
    static let acknowledgementCooldown: TimeInterval = 2.0
    static let doubleClickInterval: TimeInterval = 0.35
    
    // Hover detection
    static let hoverDuration: TimeInterval = 20.0 // How long mouse must hover for one hand wave
    
    // Mouse history tracking
    static let mouseHistorySize: Int = 10 // Number of recent positions to track
    
    // MARK: - Mouse Following Settings
    static let mouseDeadZoneRadius: CGFloat = 20.0 // Minimum distance before pet starts moving

    // =========================================================================
    // MARK: - Climbing Start & Top (Pull-Up) Positioning Configurations
    // =========================================================================

    // MARK: - Climb Start Positioning
    /// Horizontal reach from character origin to hand grip contact plane (unscaled model points).
    /// Calibrated to `climbing-mid-in-place.dae` measured gripping hand plane (34.0 cm) so hands rest
    /// pixel-perfectly on the vertical window edge without clipping inside.
    static var climbingAlignmentOffset: CGFloat = 34.0
    /// Alias for climbingAlignmentOffset for convenient access.
    static var climbStartHorizontalOffset: CGFloat {
        get { climbingAlignmentOffset }
        set { climbingAlignmentOffset = newValue }
    }
    /// Vertical offset at start of climb (points, before scale).
    static var climbStartYOffset: CGFloat = 0.0
    /// Whether to play the initial mounting/grab animation before entering the climb loop.
    static var enableClimbStartAnimation: Bool = false
    /// Playback speed multiplier for climb start animation.
    static var climbStartPlaybackSpeed: CGFloat = 1.0
    /// Overlap blend duration (seconds) when transitioning from start animation to climb loop.
    static var climbStartOverlap: TimeInterval = 0.2

    // MARK: - Climb Top (Pull-Up & Ledge Landing) Positioning
    /// Vertical offset below window top to end climb loop and start pull-up (unscaled model points).
    /// Matches `ClimbMotionGeometry.measuredLift` (156.54 cm) so the pull-up hands meet the exact window
    /// top sill at p = 0.30 and shoes step directly onto the titlebar at p = 0.50 without sinking or snapping.
    static var climbingPullUpOffset: CGFloat = 156.5
    /// Horizontal inward landing depth onto the window top title bar (unscaled model points).
    /// Matches `ClimbMotionGeometry.measuredForward` (130.5 cm) minus grip offset (34.0 cm) = 96.5 cm.
    static var climbingTopLandingDepth: CGFloat = 96.0
    /// Vertical footing offset on the window top title bar (unscaled model points).
    /// Positive shifts pet higher above the window top; negative sinks lower into the title bar.
    static var climbingTopLandingYOffset: CGFloat = 0.0
    /// Playback speed multiplier for pull-up animation.
    static var climbingPullUpSpeed: CGFloat = 1.35
    /// Blend-in duration (seconds) when transitioning from climb loop into pull-up.
    static var climbingPullUpBlendDuration: TimeInterval = 0.14
    /// Facing angle (radians) when pet finishes pull-up and stands on top of window.
    /// 0.0 = front-facing (towards screen/user).
    static var climbingWindowTopFacingAngle: CGFloat = 0.0

    static let climbingLoopStopShort: CGFloat = 0.0
    /// Wall/rope climb only if window top (SceneKit Y, origin bottom) is strictly below this fraction of screen height.
    static let climbWindowTopMaxSceneYFraction: CGFloat = 0.8

}
