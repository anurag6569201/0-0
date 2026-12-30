import SceneKit

struct ClimbingRopeAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID = "climb_rope"
    let ropePlayers: [SCNAnimationPlayer]

    private var currentSpeedMultiplier: Double = 1.5

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> ClimbingRopeAnimation {
        let rope = mixer.registerClip(
            id: "climb_rope",
            fileName: PetConfig.climbingRopeModel,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .none,
                stabilizeHipsXZ: false
            )
        )
        return ClimbingRopeAnimation(characterNode: characterNode, mixer: mixer, ropePlayers: rope)
    }

    func startClimb(overlap: TimeInterval = 0.22) {
        mixer.transition(
            to: clipID,
            blendDuration: overlap,
            rate: currentSpeedMultiplier,
            preservePhaseIfActive: true
        )
    }

    func stopClimb(fadeDuration: TimeInterval = 0.20) {
        mixer.cancelCompletion(for: clipID)
    }

    mutating func updateSpeed(_ speed: Float) {
        currentSpeedMultiplier = Double(max(0.1, min(4.0, speed)))
        mixer.setRate(currentSpeedMultiplier, for: clipID)
    }

    func stop() {
        stopClimb()
    }
}
