import SceneKit

struct ArmStretchAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "arm_stretch"
    let armStretchPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> ArmStretchAnimation {
        let players = mixer.registerClip(
            id: "arm_stretch",
            fileName: PetConfig.armStretchAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return ArmStretchAnimation(characterNode: characterNode, mixer: mixer, armStretchPlayers: players)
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
