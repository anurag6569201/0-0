import SceneKit

final class ClimbingAnimation {
    let characterNode: SCNNode
    let mixer: PetAnimationMixer

    let startClipID = "climb_start"
    let midClipID = "climb_mid"
    let endClipID = "climb_end"

    let startPlayers: [SCNAnimationPlayer]
    let midPlayers: [SCNAnimationPlayer]
    let endPlayers: [SCNAnimationPlayer]

    private var currentSpeedMultiplier: Double = 1.0
    private var scheduledWorkItem: DispatchWorkItem?

    init(
        characterNode: SCNNode,
        mixer: PetAnimationMixer,
        startPlayers: [SCNAnimationPlayer],
        midPlayers: [SCNAnimationPlayer],
        endPlayers: [SCNAnimationPlayer]
    ) {
        self.characterNode = characterNode
        self.mixer = mixer
        self.startPlayers = startPlayers
        self.midPlayers = midPlayers
        self.endPlayers = endPlayers
    }

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> ClimbingAnimation {
        let start = mixer.registerClip(
            id: "climb_start",
            fileName: PetConfig.climbingStartAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .none,
                stabilizeHipsXZ: false
            )
        )
        let mid = mixer.registerClip(
            id: "climb_mid",
            fileName: PetConfig.climbingMidAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .none,
                stabilizeHipsXZ: false
            )
        )
        let end = mixer.registerClip(
            id: "climb_end",
            fileName: PetConfig.climbingEndAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .none,
                stabilizeHipsXZ: false
            )
        )
        return ClimbingAnimation(
            characterNode: characterNode,
            mixer: mixer,
            startPlayers: start,
            midPlayers: mid,
            endPlayers: end
        )
    }

    // MARK: - Basic Animation Control

    func startClimb(
        overlap: TimeInterval = PetConfig.climbStartOverlap,
        playbackSpeed: CGFloat = PetConfig.climbStartPlaybackSpeed,
        completion: @escaping () -> Void
    ) {
        cancelPendingTimers()
        guard !startPlayers.isEmpty else {
            completion()
            return
        }
        mixer.transition(
            to: startClipID,
            blendDuration: 0.18,
            rate: Double(max(0.1, playbackSpeed)),
            startTime: 0,
            completionLeadOut: overlap,
            onComplete: completion
        )
    }

    func startLoop(blendInDuration: TimeInterval = 0.16) {
        cancelPendingTimers()
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        let initialTravel = PetConfig.climbSpeed * sqrt(scale)
        let rate = SurfaceContactGeometry.playbackRate(
            travelSpeed: initialTravel,
            clipSpeed: SurfaceContactGeometry.wallClimbClipSpeed,
            scale: scale
        )
        currentSpeedMultiplier = Double(max(0.05, min(2.5, rate)))
        mixer.transition(
            to: midClipID,
            blendDuration: blendInDuration,
            rate: currentSpeedMultiplier,
            startTime: 0
        )
    }

    func stopLoop(fadeDuration: TimeInterval = 0.12) {
        cancelPendingTimers()
        mixer.cancelCompletion(for: midClipID)
    }

    /// Exact normalized stroke progress [0, 1) of the active climbing loop clip.
    var midStrokeProgress: Double {
        mixer.normalizedProgress(of: midClipID) ?? 0
    }

    /// Exact normalized progress [0, 1] of the pull-up clip for 1:1 `ClimbMotionGeometry` locking.
    var pullUpProgress: Double {
        mixer.normalizedProgress(of: endClipID) ?? 0
    }

    @discardableResult
    func endClimb(
        blendInDuration: TimeInterval = PetConfig.climbingPullUpBlendDuration,
        completion: @escaping () -> Void
    ) -> TimeInterval {
        cancelPendingTimers()
        let pullUpRate = Double(max(0.1, PetConfig.climbingPullUpSpeed))
        return mixer.transition(
            to: endClipID,
            blendDuration: blendInDuration,
            rate: pullUpRate,
            startTime: 0,
            completionLeadOut: 0,
            onComplete: completion
        )
    }

    // MARK: - Enhanced Physics-Based Control (Phase-Continuous!)

    /// Matches clip playback smoothly to vertical travel without snapping phase.
    func updateClimbSpeed(travelSpeed: CGFloat) {
        let scale = CGFloat(max(0.05, PetConfig.characterScale.x))
        if abs(travelSpeed) < 0.001 {
            currentSpeedMultiplier = 0
        } else {
            let rate = SurfaceContactGeometry.playbackRate(
                travelSpeed: abs(travelSpeed),
                clipSpeed: SurfaceContactGeometry.wallClimbClipSpeed,
                scale: scale
            )
            let signed = travelSpeed < 0 ? -rate : rate
            currentSpeedMultiplier = Double(max(-2.5, min(2.5, signed)))
        }
        mixer.setRate(currentSpeedMultiplier, for: midClipID)
    }

    func playSlipRecovery(completion: @escaping () -> Void) {
        cancelPendingTimers()
        mixer.setRate(1.5, for: midClipID)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledWorkItem = nil
            self.mixer.setRate(self.currentSpeedMultiplier, for: self.midClipID)
            completion()
        }
        scheduledWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + PetConfig.slipRecoveryTime, execute: work)
    }

    func playRest(duration: TimeInterval, completion: @escaping () -> Void) {
        cancelPendingTimers()
        mixer.setRate(0.15, for: midClipID)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduledWorkItem = nil
            self.mixer.setRate(self.currentSpeedMultiplier, for: self.midClipID)
            completion()
        }
        scheduledWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func setTiredState(isTired: Bool) {
        let factor = isTired ? 0.72 : 1.0
        mixer.setRate(currentSpeedMultiplier * factor, for: midClipID)
    }

    func playReaching(completion: @escaping () -> Void) {
        mixer.setRate(currentSpeedMultiplier * 0.65, for: midClipID)
        completion()
    }

    func playPullUp(completion: @escaping () -> Void) {
        endClimb(completion: completion)
    }

    private func cancelPendingTimers() {
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
    }

    func stopAll() {
        cancelPendingTimers()
        mixer.cancelCompletion(for: startClipID)
        mixer.cancelCompletion(for: midClipID)
        mixer.cancelCompletion(for: endClipID)
    }

    func stop() {
        stopAll()
    }
}
