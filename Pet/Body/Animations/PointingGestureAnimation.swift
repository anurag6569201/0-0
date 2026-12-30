import SceneKit

struct PointingGestureAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "pointing_gesture"
    let pointingPlayers: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> PointingGestureAnimation {
        let players = mixer.registerClip(
            id: "pointing_gesture",
            fileName: PetConfig.pointingGestureAnimationFile,
            config: PetAnimationMixer.ClipConfig(isLooping: false, groundingMode: .full, stabilizeHipsXZ: true)
        )
        return PointingGestureAnimation(characterNode: characterNode, mixer: mixer, pointingPlayers: players)
    }

    @discardableResult
    func start(
        blendInDuration: TimeInterval = 0.24,
        completionLeadOut: TimeInterval = 0.28,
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
