import SceneKit

struct NeckStretchAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "neck_stretch"
    let neckStretchPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> NeckStretchAnimation {
        let players = mixer.registerClip(
            id: "neck_stretch",
            fileName: PetConfig.neckStretchAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return NeckStretchAnimation(characterNode: characterNode, mixer: mixer, neckStretchPlayers: players)
    }

    @discardableResult
    func start(
        blendInDuration: TimeInterval = PetConfig.idleStoryBlendDuration,
        completionLeadOut: TimeInterval = PetConfig.idleStoryBlendDuration,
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

    var duration: TimeInterval {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        return mixer.duration(of: clipID) / max(speed, 0.01)
    }
}
