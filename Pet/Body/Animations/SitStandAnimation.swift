import SceneKit

/// Stand↔sit uses two assets driven through `PetAnimationMixer`:
/// - `standing-up-down.dae`: transition (`t = 0` = SITTING, `t = duration` = STANDING).
/// - `sit-position.dae`: held seated pose (`t = 0`, `rate = 0`).
struct SitStandAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let transitionClipID = "sit_stand_transition"
    let sitPoseClipID = "sit_pose"
    let transitionPlayers: [SCNAnimationPlayer]
    let sitPosePlayers: [SCNAnimationPlayer]

    var duration: TimeInterval {
        let d = mixer.duration(of: transitionClipID)
        return d > 0 ? d : 6.066667
    }

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> SitStandAnimation {
        let transitionPlayers = mixer.registerClip(
            id: "sit_stand_transition",
            fileName: PetConfig.standingUpDownAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .antiPenetrationOnly,
                stabilizeHipsXZ: true
            )
        )
        let sitPosePlayers = mixer.registerClip(
            id: "sit_pose",
            fileName: PetConfig.sitPositionAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .none,
                stabilizeHipsXZ: true
            )
        )
        return SitStandAnimation(
            characterNode: characterNode,
            mixer: mixer,
            transitionPlayers: transitionPlayers,
            sitPosePlayers: sitPosePlayers
        )
    }

    /// Stand → Sit: plays `standing-up-down.dae` cleanly in reverse and crossfades into `sit-position.dae`.
    func startStandToSit(completion: (() -> Void)? = nil) {
        let playbackRate = 1.35
        let clipEnd = max(0, duration - 0.001)
        mixer.transition(
            to: transitionClipID,
            blendDuration: 0.28,
            rate: -playbackRate,
            startTime: clipEnd,
            completionLeadOut: 0.24
        ) {
            self.holdSitPose(blendDuration: 0.24)
            completion?()
        }
    }

    /// Sit → Stand: crossfades out of `sit-position.dae` and plays `standing-up-down.dae` forward.
    func startSitToStand(speedMultiplier: Double = 1.0, completion: (() -> Void)? = nil) {
        let playbackRate = 1.35 * max(0.5, speedMultiplier)
        mixer.transition(
            to: transitionClipID,
            blendDuration: 0.22,
            rate: playbackRate,
            startTime: 0.0,
            completionLeadOut: 0.22
        ) {
            completion?()
        }
    }

    /// Reverses an in-progress Stand → Sit smoothly back to standing from the exact current pose
    /// with zero snap and without forcing the character to finish sitting down first.
    func reverseStandToSitMidway(speedMultiplier: Double = 1.0, completion: (() -> Void)? = nil) {
        let currentT = mixer.currentTime(of: transitionClipID) ?? 0.0
        let playbackRate = 1.35 * max(0.5, speedMultiplier)
        if currentT >= max(0, duration - 0.14) {
            completion?()
            return
        }
        mixer.transition(
            to: transitionClipID,
            blendDuration: 0.12,
            rate: playbackRate,
            startTime: currentT,
            completionLeadOut: 0.22
        ) {
            completion?()
        }
    }

    /// Holds the seated pose cleanly without spamming SceneKit `.play()` every frame.
    func holdSitPose(blendDuration: TimeInterval = 0.20) {
        guard mixer.primaryClipID != sitPoseClipID else { return }
        mixer.transition(
            to: sitPoseClipID,
            blendDuration: blendDuration,
            rate: 0.0,
            startTime: 0.0
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: transitionClipID)
        mixer.cancelCompletion(for: sitPoseClipID)
    }
}
