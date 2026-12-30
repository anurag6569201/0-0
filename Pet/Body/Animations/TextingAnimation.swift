import SceneKit

struct TextingAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let style1ClipID = "texting_style_1"
    let style2ClipID = "texting_style_2"
    let style3ClipID = "texting_style_3"
    let style1Players: [SCNAnimationPlayer]
    let style2Players: [SCNAnimationPlayer]
    let style3Players: [SCNAnimationPlayer]

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> TextingAnimation {
        let cfg = PetAnimationMixer.ClipConfig(isLooping: true, groundingMode: .full, stabilizeHipsXZ: true)
        let s1 = mixer.registerClip(id: "texting_style_1", fileName: PetConfig.textingStyle1AnimationFile, config: cfg)
        let s2 = mixer.registerClip(id: "texting_style_2", fileName: PetConfig.textingStyle2AnimationFile, config: cfg)
        let s3 = mixer.registerClip(id: "texting_style_3", fileName: PetConfig.textingStyle3AnimationFile, config: cfg)
        return TextingAnimation(
            characterNode: characterNode,
            mixer: mixer,
            style1Players: s1,
            style2Players: s2,
            style3Players: s3
        )
    }

    func performRandom(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        let ids = [style1ClipID, style2ClipID, style3ClipID]
        let chosen = ids.randomElement() ?? style1ClipID
        play(clipID: chosen, blendInDuration: blendInDuration)
    }

    func performStyle1(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        play(clipID: style1ClipID, blendInDuration: blendInDuration)
    }

    func performStyle2(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        play(clipID: style2ClipID, blendInDuration: blendInDuration)
    }

    func performStyle3(blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        play(clipID: style3ClipID, blendInDuration: blendInDuration)
    }

    private func play(clipID: String, blendInDuration: TimeInterval) {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: speed,
            startTime: 0
        )
    }

    func stop(blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        mixer.cancelCompletion(for: style1ClipID)
        mixer.cancelCompletion(for: style2ClipID)
        mixer.cancelCompletion(for: style3ClipID)
    }
}
