import SceneKit

struct JumpOverAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "jump_over"
    let jumpOverPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> JumpOverAnimation {
        let players = mixer.registerClip(
            id: "jump_over",
            fileName: PetConfig.jumpOverAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .none,
                stabilizeHipsXZ: false
            )
        )
        return JumpOverAnimation(characterNode: characterNode, mixer: mixer, jumpOverPlayers: players)
    }

    func playAction() -> SCNAction {
        SCNAction.run { _ in self.start() }
    }

    func stopAction() -> SCNAction {
        SCNAction.run { _ in self.stop() }
    }

    func start(blendInDuration: TimeInterval = 0.16) {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
        let rate = playbackRate(for: PetConfig.jumpSpeed * scale * speedMult)
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: Double(rate)
        )
    }

    func matchTravelSpeed(_ travelSpeed: CGFloat) {
        mixer.setRate(Double(playbackRate(for: travelSpeed)), for: clipID)
    }

    private func playbackRate(for travelSpeed: CGFloat) -> CGFloat {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let rate = SurfaceContactGeometry.playbackRate(
            travelSpeed: max(0, travelSpeed),
            clipSpeed: PetConfig.jumpSpeed,
            scale: scale
        )
        return max(0.08, min(3.5, rate))
    }

    func stop(immediate: Bool = false) {
        mixer.cancelCompletion(for: clipID)
    }
}
