import SceneKit

struct WalkingAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let clipID: String
    let walkingPlayers: [SCNAnimationPlayer]
    let isFrontFacing: Bool
    let contactSpeed: CGFloat

    static func setup(
        for characterNode: SCNNode,
        mixer: PetAnimationMixer,
        animationFile: String = PetConfig.walkingAnimationFile,
        isFrontFacing: Bool = false
    ) -> WalkingAnimation {
        let isTextingWalk = animationFile == PetConfig.textingWhileWalkingAnimationFile
        let clipID = isTextingWalk ? "texting_while_walking" : "normal_walking"
        let contactSpeed = isTextingWalk ? SurfaceContactGeometry.textingWalkSpeed : SurfaceContactGeometry.walkSpeed
        let gait = GaitPhaseMetadata(
            strideCycles: isTextingWalk ? 3.0 : 1.0,
            leftFootPeakPhase: isTextingWalk ? 0.182 : 0.207,
            contactClipSpeed: contactSpeed
        )
        let players = mixer.registerClip(
            id: clipID,
            fileName: animationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .full,
                stabilizeHipsXZ: true,
                gait: gait
            )
        )
        return WalkingAnimation(
            characterNode: characterNode,
            mixer: mixer,
            clipID: clipID,
            walkingPlayers: players,
            isFrontFacing: isFrontFacing,
            contactSpeed: contactSpeed
        )
    }

    func playAction() -> SCNAction {
        SCNAction.run { _ in self.start() }
    }

    func stopAction() -> SCNAction {
        SCNAction.run { _ in self.stop() }
    }

    func start(blendInDuration: TimeInterval = 0.20) {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let speedMult = CGFloat(PetSettings.shared.movementSpeedMultiplier)
        let rate = playbackRate(for: contactSpeed * scale * speedMult)
        mixer.transition(
            to: clipID,
            blendDuration: blendInDuration,
            rate: Double(rate),
            preservePhaseIfActive: true
        )
    }

    func matchTravelSpeed(_ travelSpeed: CGFloat) {
        mixer.setRate(Double(playbackRate(for: travelSpeed)), for: clipID)
    }

    private func playbackRate(for travelSpeed: CGFloat) -> CGFloat {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let rate = SurfaceContactGeometry.playbackRate(
            travelSpeed: max(0, travelSpeed),
            clipSpeed: contactSpeed,
            scale: scale
        )
        return max(0.08, min(3.5, rate))
    }

    func stop(blendOutDuration: TimeInterval = 0.20) {
        mixer.cancelCompletion(for: clipID)
    }

    func moveAction(from start: SCNVector3, to end: SCNVector3, speed: CGFloat) -> SCNAction {
        let setupOrientation = SCNAction.run { node in
            node.position = start
            if self.isFrontFacing {
                node.eulerAngles.y = 0
            } else if end.x < start.x {
                node.eulerAngles.y = -.pi / 2
            } else {
                node.eulerAngles.y = .pi / 2
            }
        }
        let distance = CGFloat(hypot(end.x - start.x, end.y - start.y))
        let duration = distance / max(speed, 1.0)
        let move = SCNAction.move(to: end, duration: TimeInterval(duration))
        return SCNAction.sequence([setupOrientation, move])
    }

    func run(from start: SCNVector3, to end: SCNVector3, speed: CGFloat = PetConfig.walkSpeed, completion: (() -> Void)? = nil) {
        let sequence = SCNAction.sequence([
            playAction(),
            moveAction(from: start, to: end, speed: speed),
            stopAction(),
            SCNAction.run { _ in completion?() }
        ])
        characterNode.runAction(sequence)
    }
}
