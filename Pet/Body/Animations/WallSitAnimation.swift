import SceneKit

final class WallSitAnimation {
    enum Phase {
        case inactive
        case sittingDown
        case blendingToIdle(elapsed: TimeInterval, duration: TimeInterval)
        case sittingIdle
        case standingUp(elapsed: TimeInterval, crossfadeDuration: TimeInterval, totalDuration: TimeInterval)
    }

    let characterNode: SCNNode
    let mixer: PetAnimationMixer
    let transitionClipID = "wall_sit_transition"
    let idleClipID = "wall_sit_idle"
    let standUpClipID = "wall_sit_standup"

    let transitionPlayers: [SCNAnimationPlayer]
    let idlePlayers: [SCNAnimationPlayer]
    let standUpPlayers: [SCNAnimationPlayer]

    private(set) var phase: Phase = .inactive
    private let phaseLock = NSLock()

    var transitionDuration: TimeInterval {
        let d = mixer.duration(of: transitionClipID)
        return d > 0 ? d : 2.23
    }

    var standUpDuration: TimeInterval {
        let d = mixer.duration(of: standUpClipID)
        return d > 0 ? d : 2.27
    }

    init(
        characterNode: SCNNode,
        mixer: PetAnimationMixer,
        transitionPlayers: [SCNAnimationPlayer],
        idlePlayers: [SCNAnimationPlayer],
        standUpPlayers: [SCNAnimationPlayer]
    ) {
        self.characterNode = characterNode
        self.mixer = mixer
        self.transitionPlayers = transitionPlayers
        self.idlePlayers = idlePlayers
        self.standUpPlayers = standUpPlayers
    }

    static func setup(for characterNode: SCNNode, mixer: PetAnimationMixer) -> WallSitAnimation {
        let transitionPlayers = mixer.registerClip(
            id: "wall_sit_transition",
            fileName: PetConfig.wallSitTransitionAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .none,
                stabilizeHipsXZ: true
            )
        )
        let idlePlayers = mixer.registerClip(
            id: "wall_sit_idle",
            fileName: PetConfig.wallSitIdleAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: true,
                groundingMode: .none,
                stabilizeHipsXZ: true
            )
        )
        let standUpPlayers = mixer.registerClip(
            id: "wall_sit_standup",
            fileName: PetConfig.wallSitToStandAnimationFile,
            config: PetAnimationMixer.ClipConfig(
                isLooping: false,
                groundingMode: .none,
                stabilizeHipsXZ: true
            )
        )
        return WallSitAnimation(
            characterNode: characterNode,
            mixer: mixer,
            transitionPlayers: transitionPlayers,
            idlePlayers: idlePlayers,
            standUpPlayers: standUpPlayers
        )
    }

    func startWallSit(completion: (() -> Void)? = nil) {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let overlapDuration: TimeInterval = 0.30

        setPhase(.sittingDown)
        mixer.transition(
            to: transitionClipID,
            blendDuration: 0.28,
            rate: speed,
            startTime: 0.0,
            completionLeadOut: overlapDuration
        ) { [weak self] in
            guard let self else { return }
            self.setPhase(.blendingToIdle(elapsed: 0, duration: overlapDuration))
            self.mixer.transition(
                to: self.idleClipID,
                blendDuration: overlapDuration,
                rate: speed,
                startTime: 0.0
            )
            completion?()
        }
    }

    func startSitToStand(completion: (() -> Void)? = nil) {
        let speed = 1.0 / sqrt(Double(max(0.05, PetConfig.characterScale.x)))
        let crossfadeDuration: TimeInterval = 0.28
        let totalDuration = max(0.35, standUpDuration / max(speed, 0.1))

        setPhase(.standingUp(elapsed: 0, crossfadeDuration: crossfadeDuration, totalDuration: totalDuration))
        mixer.transition(
            to: standUpClipID,
            blendDuration: crossfadeDuration,
            rate: speed,
            startTime: 0.0,
            completionLeadOut: 0.22
        ) { [weak self] in
            self?.setPhase(.inactive)
            completion?()
        }
    }

    /// Computes the exact frame-synchronized vertical offset below the window top title bar,
    /// replacing drifting `SCNAction`s and eliminating sideways root-motion slides.
    func updateVerticalOffset(deltaTime: TimeInterval, scaleFactor: CGFloat) -> CGFloat? {
        phaseLock.lock()
        let current = phase
        phaseLock.unlock()

        let sitY = PetConfig.wallSitYOffset * scaleFactor
        let idleY = PetConfig.wallSitIdleYOffset * scaleFactor

        switch current {
        case .inactive:
            return nil

        case .sittingDown:
            let p = CGFloat(mixer.normalizedProgress(of: transitionClipID) ?? 0)
            return sitY * Self.smootherstep(p)

        case .blendingToIdle(let elapsed, let duration):
            let nextElapsed = elapsed + deltaTime
            let t = CGFloat(min(max(nextElapsed / max(duration, 0.01), 0), 1))
            if t >= 1.0 {
                setPhase(.sittingIdle)
            } else {
                setPhase(.blendingToIdle(elapsed: nextElapsed, duration: duration))
            }
            return sitY + (idleY - sitY) * Self.smootherstep(t)

        case .sittingIdle:
            return idleY

        case .standingUp(let elapsed, let crossfadeDuration, let totalDuration):
            let nextElapsed = elapsed + deltaTime
            setPhase(.standingUp(elapsed: nextElapsed, crossfadeDuration: crossfadeDuration, totalDuration: totalDuration))
            if nextElapsed <= crossfadeDuration {
                let t = CGFloat(min(max(nextElapsed / max(crossfadeDuration, 0.01), 0), 1))
                return idleY + (sitY - idleY) * Self.smootherstep(t)
            } else {
                let remaining = max(totalDuration - crossfadeDuration, 0.1)
                let t = CGFloat(min(max((nextElapsed - crossfadeDuration) / remaining, 0), 1))
                return sitY * (1.0 - Self.smootherstep(t))
            }
        }
    }

    func stop() {
        setPhase(.inactive)
        mixer.cancelCompletion(for: transitionClipID)
        mixer.cancelCompletion(for: idleClipID)
        mixer.cancelCompletion(for: standUpClipID)
    }

    private func setPhase(_ newPhase: Phase) {
        phaseLock.lock()
        phase = newPhase
        phaseLock.unlock()
    }

    private static func smootherstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }
}
