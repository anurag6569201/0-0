import SceneKit

struct SurpriseAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "surprise"
    let surprisePlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> SurpriseAnimation {
        let players = mixer.registerClip(
            id: "surprise",
            fileName: PetConfig.surpriseAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return SurpriseAnimation(characterNode: characterNode, mixer: mixer, surprisePlayers: players)
    }

    @discardableResult
    func start(
        blendInDuration: TimeInterval = 0.16,
        completionLeadOut: TimeInterval = 0.30,
        onComplete: (() -> Void)? = nil
    ) -> TimeInterval {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        return mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            startTime: 0,
            completionLeadOut: completionLeadOut,
            onComplete: onComplete
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: clipID)
    }
}
