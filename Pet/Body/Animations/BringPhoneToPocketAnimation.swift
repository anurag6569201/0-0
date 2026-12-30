import SceneKit

struct BringPhoneToPocketAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "bring_phone_to_pocket"
    let players: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> BringPhoneToPocketAnimation {
        let players = mixer.registerClip(
            id: "bring_phone_to_pocket",
            fileName: PetConfig.bringPhoneToPocketAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return BringPhoneToPocketAnimation(characterNode: characterNode, mixer: mixer, players: players)
    }

    func start(blendInDuration: TimeInterval = 0.24, completion: (() -> Void)? = nil) {
        let baseSpeed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let speed = baseSpeed * Double(PetConfig.phonePocketSpeedMultiplier)
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            startTime: 0,
            completionLeadOut: 0.14,
            onComplete: completion
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: clipID)
    }
}
