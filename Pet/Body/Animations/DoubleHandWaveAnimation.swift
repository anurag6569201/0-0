import SceneKit

struct DoubleHandWaveAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "double_hand_wave"
    let doubleWavePlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> DoubleHandWaveAnimation {
        let players = mixer.registerClip(
            id: "double_hand_wave",
            fileName: PetConfig.doubleHandWaveAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return DoubleHandWaveAnimation(characterNode: characterNode, mixer: mixer, doubleWavePlayers: players)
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
