import SceneKit

struct BringPhoneToHandsAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "bring_phone_to_hands"
    let players: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> BringPhoneToHandsAnimation {
        let players = mixer.registerClip(
            id: "bring_phone_to_hands",
            fileName: PetConfig.bringPhoneToHandsAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return BringPhoneToHandsAnimation(characterNode: characterNode, mixer: mixer, players: players)
    }

    func start(blendInDuration: TimeInterval = 0.24, completion: (() -> Void)? = nil) {
        let baseSpeed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let speed = baseSpeed * Double(PetConfig.phoneBringingSpeedMultiplier)
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            startTime: 0,
            completionLeadOut: 0.12,
            onComplete: completion
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: clipID)
    }
}
