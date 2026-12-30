import SceneKit

struct AngryEmotionAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "angry_emotion"
    let angryPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> AngryEmotionAnimation {
        let players = mixer.registerClip(
            id: "angry_emotion",
            fileName: PetConfig.angryEmotionAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return AngryEmotionAnimation(characterNode: characterNode, mixer: mixer, angryPlayers: players)
    }

    @discardableResult
    func start(
        blendInDuration: TimeInterval = 0.28,
        completionLeadOut: TimeInterval = 0.30,
        onComplete: (() -> Void)? = nil
    ) -> TimeInterval {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        // `angry-emotion.dae` is 19.17s long; play the crisp opening expressive burst (3.4s clip time).
        return mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            startTime: 0,
            stopAtClipTime: 3.4,
            completionLeadOut: completionLeadOut,
            onComplete: onComplete
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: clipID)
    }
}
