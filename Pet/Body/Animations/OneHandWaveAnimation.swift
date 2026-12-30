import SceneKit

struct OneHandWaveAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "one_hand_wave"
    let oneWavePlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> OneHandWaveAnimation {
        let players = mixer.registerClip(
            id: "one_hand_wave",
            fileName: PetConfig.oneHandWaveAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return OneHandWaveAnimation(characterNode: characterNode, mixer: mixer, oneWavePlayers: players)
    }

    @discardableResult
    func start(
        blendInDuration: TimeInterval = 0.28,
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
