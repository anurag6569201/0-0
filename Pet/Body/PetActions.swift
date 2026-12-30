import Foundation
import CoreGraphics
import QuartzCore

// MARK: - PetActions
///
/// Single entry point for all actions and animations the pet can do.
/// Use this file for app logic that needs to trigger pet behaviors.
///
/// **Movement** (walk, run, jump) is driven automatically by the main update loop
/// based on cursor/desktop position — there is no direct "play walk" API.
///
/// **Sit / Stand** is also automatic: after prolonged inactivity (~45s) the pet
/// walks to the left corner and sits; when the cursor moves again, it stands up.
///
enum PetActions {
    private static var controller: PetController { PetController.shared }

    /// True only when a background mind action will not interrupt active pet behavior.
    static var isAvailableForAutonomousAction: Bool {
        controller.isAvailableForAutonomousAction
    }

    static var isVisible: Bool { controller.isVisible }

    // MARK: - Idle animations

    /// Start idle breathing (default idle pose).
    static func playIdleBreathing() {
        controller.playIdleBreathing()
    }

    /// Play look-around animation.
    static func playLookAround() {
        controller.playLookAround()
    }

    /// Play arm stretch animation.
    static func playArmStretch() {
        controller.playArmStretch()
    }

    /// Play neck stretch animation.
    static func playNeckStretch() {
        controller.playNeckStretch()
    }

    /// Play yawn animation.
    static func playYawn() {
        controller.playYawn()
    }

    // MARK: - Sit / Stand (idle)

    /// Whether the pet is currently in the sitting pose (after automatic sit-idle).
    static var isSitting: Bool { controller.isSitting }

    /// Whether the pet is currently playing the stand-up animation (sit → stand).
    static var isStandingUp: Bool { controller.isStandingUp }
    
    /// Whether the pet is currently wall sitting on a window.
    static var isWallSitting: Bool { controller.isWallSitting }

    /// If the pet is sitting, start the stand-up animation. No-op if not sitting or already standing up.
    static func standUp() {
        controller.standUp()
    }

    /// Trigger walk-to-corner and sit (same as automatic sit after 45s idle). No-op if already sitting, walking to sit, climbing, or falling.
    static func goSit() {
        controller.goSit()
    }
    
    /// Explicitly trigger the wall sit animation if on a window.
    static func startWallSit() {
        controller.triggerWallSit()
    }
    
    /// Explicitly stand up from a wall sit.
    static func standUpFromWallSit() {
        controller.triggerWallSitToStand()
    }

    // MARK: - Desktop / mouse utilities
    
    /// Clear stored mouse movement history (e.g. after display/layout changes).
    static func clearMouseHistory() {
        controller.clearMouseHistory()
    }
    
    /// Set the active desktop index used for positioning the pet during multi-desktop layouts.
    static func setActiveDesktopIndex(_ index: Int) {
        controller.activeDesktopIndex = index
    }

    // MARK: - Mouse / reaction animations

    /// Play surprise reaction (e.g. sudden movement near pet).
    static func playSurprise() {
        controller.playSurprise()
    }

    /// Play angry reaction.
    static func playAngry() {
        controller.playAngry()
    }

    /// Play double hand wave.
    static func playDoubleHandWave() {
        controller.playDoubleHandWave()
    }

    /// Play one hand wave.
    static func playOneHandWave() {
        controller.playOneHandWave()
    }

    /// Play pointing gesture.
    static func playPointing() {
        controller.playPointing()
    }

    /// Notify pet of a mouse click at a position (may trigger pointing if near pet).
    static func handleMouseClick(at position: CGPoint, time: TimeInterval = CACurrentMediaTime()) {
        controller.handleMouseClick(at: position, time: time)
    }

    // MARK: - Pet (summon)

    /// Bring the character to center top and play free-fall drop, then standing. Called from "Pet" menu.
    static func summonPet() {
        controller.startPetDrop()
    }

    /// Play landing impact animation explicitly.
    static func playLandingImpact() {
        controller.triggerLandingImpact()
    }

    // MARK: - Direct Animation Access (Movement & Chatting styles)

    /// Start walking animation explicitly.
    static func playWalk() { controller.playWalkAnimation() }
    static func stopWalk() { controller.stopWalkAnimation() }

    /// Start fast run animation explicitly.
    static func playFastRun() { controller.playFastRunAnimation() }
    static func stopFastRun() { controller.stopFastRunAnimation() }
    
    /// Start slow run animation explicitly.
    static func playSlowRun() { controller.playSlowRunAnimation() }
    static func stopSlowRun() { controller.stopSlowRunAnimation() }

    /// Play jump over animation explicitly.
    static func playJumpOver() { controller.playJumpOverAnimation() }
    static func stopJumpOver() { controller.stopJumpOverAnimation() }
    
    /// Play texting while walking animation explicitly.
    static func playTextingWhileWalking() { controller.playTextingWhileWalkingAnimation() }
    static func stopTextingWhileWalking() { controller.stopTextingWhileWalkingAnimation() }

    /// Play specific texting styles (requires voice chat to be active).
    static func playTextingStyle1() { controller.playTextingStyle1() }
    static func playTextingStyle2() { controller.playTextingStyle2() }
    static func playTextingStyle3() { controller.playTextingStyle3() }

    // MARK: - Roaming

    /// True when the pet is currently perched on top of a window.
    static var isOnWindowTop: Bool { controller.isOnWindowTop }

    /// True when the user's cursor has been stationary long enough for autonomous roaming/climbing.
    static func isUserCursorIdleForAutonomousLife(minimumIdleSeconds: TimeInterval = 4.0) -> Bool {
        controller.isUserCursorIdleForAutonomousLife(minimumIdleSeconds: minimumIdleSeconds)
    }

    /// Autonomously stroll to a new spot on the active desktop or window ledge.
    @discardableResult
    static func roamAutonomously() -> Bool {
        controller.roamAutonomously()
    }

    /// Autonomously walk to a visible window, climb up its side, and perch/wall-sit on the top ledge.
    @discardableResult
    static func climbAndPerchOnWindowAutonomously(wallSitAfterClimb: Bool = true) -> Bool {
        controller.climbAndPerchOnWindowAutonomously(wallSitAfterClimb: wallSitAfterClimb)
    }

    /// Autonomously hop down from a window top ledge back to the desktop floor.
    @discardableResult
    static func hopDownFromWindowAutonomously() -> Bool {
        controller.hopDownFromWindowAutonomously()
    }

    // MARK: - Climbing

    /// Start climbing a window (e.g. when pet walks into a window).
    static func startClimbing(window: MacPetWindow, facingRight: Bool, completion: @escaping () -> Void) {
        controller.startClimbing(window: window, facingRight: facingRight, completion: completion)
    }

    /// Stop climbing and get off the window.
    static func stopClimbing(completion: @escaping () -> Void) {
        controller.stopClimbing(completion: completion)
    }

    /// Start rope-style climb on a window (e.g. from below).
    static func startRopeClimbing(window: MacPetWindow, targetY: CGFloat) {
        controller.startRopeClimbing(window: window, targetY: targetY)
    }

    /// Stop rope climbing.
    static func stopRopeClimbing() {
        controller.stopRopeClimbing()
    }

    // MARK: - Physics / world

    /// Start falling (e.g. after leaving a ledge or stopping climb).
    static func startFalling() {
        controller.startFalling()
    }

    /// Check for an overhead window and start climbing if appropriate.
    static func checkForOverheadWindow() {
        controller.checkForOverheadWindow()
    }

    // MARK: - Layout / view

    /// Update spotlight position (e.g. when view size changes).
    static func updateSpotlightPosition(width: CGFloat, height: CGFloat) {
        controller.updateSpotlightPosition(width: width, height: height)
    }

    /// Move the character by a given X offset (e.g. for multi-desktop layout).
    static func offsetCharacterX(by delta: CGFloat) {
        controller.offsetCharacterX(by: delta)
    }

    /// Refresh the native visible-spaces cache.
    static func refreshVisibleSpaces() {
        controller.refreshVisibleSpaces()
    }

    /// Refresh the native visible-windows cache.
    static func refreshVisibleWindows() {
        controller.refreshVisibleWindows()
    }

    // MARK: - Dance Packs

    private static func danceFile(_ pack: String, _ name: String) -> String {
        "dance/\(pack)/\(name).dae"
    }

    /// Full Breakdance Pack sequence (matches the pack's clip order from Mixamo).
    static let breakdanceSequence: [String] = {
        let p = "Breakdance Pack"
        return [
            danceFile(p, "brooklyn uprock"),
            danceFile(p, "crossleg freeze"),
            danceFile(p, "breakdance ending 1"),
            danceFile(p, "breakdance ending 2"),
            danceFile(p, "breakdance ending 3"),
            danceFile(p, "breakdance footwork 2"),
            danceFile(p, "breakdance footwork 3"),
            danceFile(p, "breakdance footwork to idle"),
            danceFile(p, "breakdance freezes"),
            danceFile(p, "flair"),
            danceFile(p, "flair (2)"),
            danceFile(p, "flair (3)"),
            danceFile(p, "breakdance footwork 1"),
            danceFile(p, "breakdance footwork to freeze"),
            danceFile(p, "breakdance footwork to idle (2)"),
            danceFile(p, "breakdance freeze var 1"),
            danceFile(p, "breakdance freeze var 2"),
            danceFile(p, "breakdance freeze var 3"),
            danceFile(p, "breakdance freeze var 4"),
            danceFile(p, "breakdance 1990"),
            danceFile(p, "breakdance 1990 (2)"),
            danceFile(p, "breakdance 1990 (3)"),
            danceFile(p, "breakdance ready"),
            danceFile(p, "breakdance ready (2)"),
            danceFile(p, "breakdance ready (3)"),
            danceFile(p, "breakdance swipes"),
            danceFile(p, "breakdance uprock"),
            danceFile(p, "breakdance uprock (2)"),
            danceFile(p, "breakdance uprock to ground"),
            danceFile(p, "breakdance uprock to ground (2)"),
            danceFile(p, "breakdance uprock var 1 end"),
            danceFile(p, "breakdance uprock var 1"),
            danceFile(p, "breakdance uprock var 1 start"),
            danceFile(p, "breakdance uprock var 2"),
        ]
    }()

    /// Full Capoeira Pack sequence (matches the pack's clip order from Mixamo).
    static let capoeiraSequence: [String] = {
        let p = "Capoeira Pack"
        return [
            danceFile(p, "capoeira"),
            danceFile(p, "capoeira (2)"),
            danceFile(p, "capoeira (3)"),
            danceFile(p, "armada to esquiva"),
            danceFile(p, "armada"),
            danceFile(p, "au"),
            danceFile(p, "au to role"),
            danceFile(p, "bencao"),
            danceFile(p, "chapa 2"),
            danceFile(p, "chapa giratoria 2"),
            danceFile(p, "chapa-giratoria"),
            danceFile(p, "chapaeu de couro"),
            danceFile(p, "esquiva 3"),
            danceFile(p, "esquiva 5"),
            danceFile(p, "ginga backward"),
            danceFile(p, "ginga forward"),
            danceFile(p, "ginga sideways 1"),
            danceFile(p, "ginga sideways 2"),
            danceFile(p, "ginga variation 1"),
            danceFile(p, "ginga variation 2"),
            danceFile(p, "ginga variation 3"),
            danceFile(p, "macaco side"),
            danceFile(p, "martelo 2"),
            danceFile(p, "martelo 3"),
            danceFile(p, "martelo do chau sem mao"),
            danceFile(p, "meia lua de compasso back"),
            danceFile(p, "meia lua de compasso"),
            danceFile(p, "meia lua de frente"),
            danceFile(p, "pontera"),
            danceFile(p, "queshada 1"),
            danceFile(p, "rasteira 2"),
            danceFile(p, "ginga sideways to au"),
            danceFile(p, "queshada 2"),
            danceFile(p, "rasteira 1"),
            danceFile(p, "esquiva 1"),
            danceFile(p, "esquiva 2"),
            danceFile(p, "esquiva 4"),
            danceFile(p, "martelo do chau"),
            danceFile(p, "troca 1"),
        ]
    }()

    /// Full Free Test Pack sequence (matches Mixamo motions order).
    static let freeTestSequence: [String] = {
        let p = "Free Test Pack"
        return [
            danceFile(p, "samba dancing"),
            danceFile(p, "back flip to uppercut"),
            danceFile(p, "skinning test"),
            danceFile(p, "left strafe walking"),
            danceFile(p, "right strafe walking"),
            danceFile(p, "idle"),
            danceFile(p, "jump"),
            danceFile(p, "walking"),
            danceFile(p, "right turn 90"),
            danceFile(p, "left turn 90"),
            danceFile(p, "gangnam style"),
        ]
    }()

    /// Play the full Breakdance Pack in sequence.
    static func playBreakdancePack() { controller.playDanceSequence(files: breakdanceSequence) }

    /// Play the full Capoeira Pack in sequence.
    static func playCapoeiraPack() { controller.playDanceSequence(files: capoeiraSequence) }

    /// Play the full Free Test Pack in sequence.
    static func playFreeTestPack() { controller.playDanceSequence(files: freeTestSequence) }

    /// Upright, self-contained dance clips that start and finish standing cleanly.
    static let standaloneDanceClips: [String] = [
        danceFile("Breakdance Pack", "brooklyn uprock"),
        danceFile("Breakdance Pack", "breakdance uprock"),
        danceFile("Breakdance Pack", "breakdance uprock (2)"),
        danceFile("Breakdance Pack", "breakdance uprock var 2"),
        danceFile("Capoeira Pack", "capoeira"),
        danceFile("Capoeira Pack", "ginga forward"),
        danceFile("Capoeira Pack", "ginga sideways 1"),
        danceFile("Capoeira Pack", "ginga variation 1"),
        danceFile("Free Test Pack", "samba dancing"),
        danceFile("Free Test Pack", "gangnam style"),
    ]

    /// One random short upright dance clip played in place on the active desktop.
    static func playRandomDancePackCenteredOnActiveDesktop() {
        guard let clip = standaloneDanceClips.randomElement() else { return }
        controller.playDanceSequenceCenteredOnActiveDesktop(files: [clip])
    }

    /// Play a single dance animation from a pack by name.
    static func playDance(pack: String, animation: String) {
        controller.playDance(file: danceFile(pack, animation))
    }

    /// Stop the currently playing dance and return to idle.
    static func stopDance() {
        controller.stopDance()
    }

    // MARK: - Lifecycle

    /// Configure the pet with initial screen size. Call once when the view is ready.
    static func configure(with size: CGSize) {
        controller.configure(with: size)
    }

    /// Main update tick. Call every frame with current time and screen size.
    static func update(atTime time: TimeInterval, screenSize: CGSize) {
        controller.update(atTime: time, screenSize: screenSize)
    }
}
