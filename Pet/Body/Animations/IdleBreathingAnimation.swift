import SceneKit

struct IdleBreathingAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "idle_breathing"
    let idleBreathingPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> IdleBreathingAnimation {
        let players = mixer.registerClip(
            id: "idle_breathing",
            fileName: PetConfig.idleBreathingAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .full,
                stabilizeHipsXZ: true
            )
        )
        return IdleBreathingAnimation(characterNode: characterNode, mixer: mixer, idleBreathingPlayers: players)
    }

    func start(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            preservePhaseIfActive: true
        )
    }

    func setEnergyRate(_ rate: Double) {
        mixer.setRate(max(0.1, rate), for: clipID)
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: clipID)
    }
}
