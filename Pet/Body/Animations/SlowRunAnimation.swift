import SceneKit

struct SlowRunAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "slow_run"
    let runningPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> SlowRunAnimation {
        let players = mixer.registerClip(
            id: "slow_run",
            fileName: PetConfig.slowRunAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .antiPenetrationOnly,
                stabilizeHipsXZ: true,
                gait: GaitPhaseMetadata(
                    strideCycles: 1.0,
                    leftFootPeakPhase: 0.231,
                    contactClipSpeed: SurfaceContactGeometry.slowRunSpeed
                )
            )
        )
        return SlowRunAnimation(characterNode: characterNode, mixer: mixer, runningPlayers: players)
    }

    func start(blendInDuration: TimeInterval = 0.22) {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
        let rate = playbackRate(for: PetConfig.slowRunSpeed * scale * speedMult)
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: Double(rate),
            preservePhaseIfActive: true
        )
    }

    func matchTravelSpeed(_ travelSpeed: CGFloat) {
        mixer.setRate(Double(playbackRate(for: travelSpeed)), for: clipID)
    }

    private func playbackRate(for travelSpeed: CGFloat) -> CGFloat {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let rate = SurfaceContactGeometry.playbackRate(
            travelSpeed: max(0, travelSpeed),
            clipSpeed: SurfaceContactGeometry.slowRunSpeed,
            scale: scale
        )
        return max(0.08, min(3.5, rate))
    }

    func stop(blendOutDuration: TimeInterval = 0.20) {
        mixer.cancelCompletion(for: clipID)
    }
}
