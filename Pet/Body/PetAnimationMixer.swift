import Foundation
import SceneKit

/// Controls how `CharacterView` / `PetController` grounds the skeleton's feet onto the
/// current floor or window-top surface during a clip.
enum ClipGroundingMode: Equatable {
    /// Pixel-perfect sole-to-surface grounding: prevents both sinking and small floating gaps.
    case full
    /// Prevents foot soles from penetrating below the surface while preserving airborne run bounce.
    case antiPenetrationOnly
    /// Disables surface grounding (climbing, rope climbing, falling, wall-sitting, aerial jumps/flips).
    case none
}

/// Optional stride-cycle alignment metadata for locomotion clips so walk/jog/sprint crossfades
/// stay leg-phase-locked and never scissor legs during speed transitions.
struct GaitPhaseMetadata: Equatable {
    /// Number of full left+right stride cycles inside one clip duration (e.g. 1 for walk/run, 3 for texting-walk).
    let strideCycles: Double
    /// Normalized phase within a single stride cycle [0, 1) where the left foot reaches max forward reach.
    let leftFootPeakPhase: Double
    /// Measured sole-contact travel speed in unscaled model cm/s at 1.0x playback speed.
    let contactClipSpeed: CGFloat
}

/// Centralized, thread-safe, frame-deterministic SceneKit skeletal animation mixer.
///
/// Why this exists:
/// 1. SceneKit evaluates multiple `SCNAnimationPlayer`s on a joint sequentially in insertion order.
///    Fading out an old clip while fading in a new clip causes 25%–50% collapse into the static bind pose
///    (T-pose/distortion) and causes later-inserted clips to override earlier ones.
///    This mixer eliminates bind-pose bleed completely via exact telescoping blend factors:
///      `b_1 = 1.0`, `b_j = W_j / sum(W_1...W_j)` across active clips sorted by node insertion order.
/// 2. Mutating `SCNAnimationPlayer.speed` while playing in SceneKit computes `(now - beginTime) * speed`,
///    which teleports limbs backward or forward whenever speed changes (climbing curves, gait ramps,
///    idle breathing energy). This mixer drives every active player with `speed = 0` and integrates
///    `timeOffset += dt * rate` incrementally every frame — 100% continuous, zero phase jumps, exact
///    reverse playback, and exact frame-locked completions with automatic cancellation on interruption.
final class PetAnimationMixer {
    struct ClipConfig {
        let isLooping: Bool
        let groundingMode: ClipGroundingMode
        /// When true, stray horizontal Hips root-motion offsets (relative to bind pose) are neutralized
        /// in `visualNode` so in-place gestures (like `doublehand-wave`, `sit-to-stand`, `after-falling`)
        /// never jump sideways on start or end.
        let stabilizeHipsXZ: Bool
        /// Optional stride phase alignment for locomotion phase locking.
        let gait: GaitPhaseMetadata?

        init(
            isLooping: Bool,
            groundingMode: ClipGroundingMode = .full,
            stabilizeHipsXZ: Bool = true,
            gait: GaitPhaseMetadata? = nil
        ) {
            self.isLooping = isLooping
            self.groundingMode = groundingMode
            self.stabilizeHipsXZ = stabilizeHipsXZ
            self.gait = gait
        }
    }

    private final class RegisteredClip {
        let id: String
        let slotIndex: Int
        let players: [SCNAnimationPlayer]
        let attachmentPairs: [(node: SCNNode, key: String)]
        let duration: Double
        let config: ClipConfig

        init(
            id: String,
            slotIndex: Int,
            players: [SCNAnimationPlayer],
            attachmentPairs: [(node: SCNNode, key: String)],
            duration: Double,
            config: ClipConfig
        ) {
            self.id = id
            self.slotIndex = slotIndex
            self.players = players
            self.attachmentPairs = attachmentPairs
            self.duration = max(duration, 0.001)
            self.config = config
        }
    }

    private final class ActiveEntry {
        let clip: RegisteredClip
        var currentTime: Double
        var rate: Double
        /// Current effective linear blend weight [0, 1] before cross-clip normalization.
        var weight: Double
        /// Starting weight of the current fade ramp.
        var fadeStartWeight: Double
        /// Target weight of the current fade ramp (1.0 when active, 0.0 when fading out).
        var fadeTargetWeight: Double
        /// Elapsed seconds in the current fade ramp.
        var fadeElapsed: Double
        /// Duration of the current fade ramp.
        var fadeDuration: Double
        /// Whether this entry is the currently targeted primary clip.
        var isPrimary: Bool
        /// Whether the underlying SceneKit players have had `.play()` called.
        var playersStarted: Bool = false
        /// Optional one-shot time window limit (in clip seconds) for early finish on very long clips.
        var stopAtClipTime: Double?
        /// Lead time (in wall seconds) before end to trigger completion for seamless crossfades.
        var completionLeadOut: Double = 0
        /// Fires once when a one-shot clip finishes; cleared if interrupted or cancelled.
        var onComplete: (() -> Void)?
        var completionFired: Bool = false
        /// True if this clip should stay frozen at its end pose instead of stopping when finished.
        var holdLastFrame: Bool = true
        /// Monotonic token to prevent stale completion callbacks.
        let token: UInt64

        init(
            clip: RegisteredClip,
            startTime: Double,
            rate: Double,
            initialWeight: Double,
            targetWeight: Double,
            fadeDuration: Double,
            isPrimary: Bool,
            token: UInt64
        ) {
            self.clip = clip
            self.currentTime = startTime
            self.rate = rate
            self.weight = initialWeight
            self.fadeStartWeight = initialWeight
            self.fadeTargetWeight = targetWeight
            self.fadeElapsed = 0
            self.fadeDuration = max(0, fadeDuration)
            self.isPrimary = isPrimary
            self.token = token
        }
    }

    private let lock = NSLock()
    private weak var targetRoot: SCNNode?
    private var nextSlotIndex: Int = 0
    private var nextToken: UInt64 = 1
    private var clips: [String: RegisteredClip] = [:]
    private var activeEntries: [String: ActiveEntry] = [:]
    private var pendingUnregisterIDs: Set<String> = []
    private var currentPrimaryID: String?
    /// Shared locomotion stride phase [0, 1) maintained across gait transitions.
    private var sharedGaitPhase: Double = 0
    private var hasSharedGaitPhase: Bool = false

    /// Blended grounding/stabilization weights updated every frame by `step(deltaTime:)`.
    struct BlendedPostureProfile {
        let fullGroundWeight: CGFloat
        let antiPenetrationWeight: CGFloat
        let hipsXZStabilizationWeight: CGFloat
    }

    private(set) var postureProfile = BlendedPostureProfile(
        fullGroundWeight: 1.0,
        antiPenetrationWeight: 0.0,
        hipsXZStabilizationWeight: 1.0
    )

    init(targetRoot: SCNNode) {
        self.targetRoot = targetRoot
    }

    // MARK: - Registration

    @discardableResult
    func registerClip(
        id: String,
        fileName: String,
        config: ClipConfig
    ) -> [SCNAnimationPlayer] {
        guard let root = targetRoot else { return [] }
        let templates = AnimationHelper.loadAnimationTemplates(from: fileName)
        return registerTemplates(id: id, templates: templates, config: config, into: root)
    }

    @discardableResult
    func registerTemplates(
        id: String,
        templates: [AnimationHelper.AnimationTemplate],
        config: ClipConfig
    ) -> [SCNAnimationPlayer] {
        guard let root = targetRoot else { return [] }
        return registerTemplates(id: id, templates: templates, config: config, into: root)
    }

    private func registerTemplates(
        id: String,
        templates: [AnimationHelper.AnimationTemplate],
        config: ClipConfig,
        into root: SCNNode
    ) -> [SCNAnimationPlayer] {
        guard !templates.isEmpty else { return [] }

        lock.lock()
        // If re-registering an existing dynamic ID, remove old players cleanly first.
        if let existing = clips.removeValue(forKey: id) {
            activeEntries.removeValue(forKey: id)
            detachPlayersLocked(existing)
        }
        pendingUnregisterIDs.remove(id)
        let slotIndex = nextSlotIndex
        nextSlotIndex += 1
        lock.unlock()

        var players: [SCNAnimationPlayer] = []
        var pairs: [(SCNNode, String)] = []
        players.reserveCapacity(templates.count)
        pairs.reserveCapacity(templates.count)
        var maxDuration: Double = 0

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for template in templates {
            let normalizedName = template.nodeName.replacingOccurrences(of: "mixamorig1_", with: "mixamorig_")
            let targetNode = root.childNode(withName: template.nodeName, recursively: true)
                ?? root.childNode(withName: normalizedName, recursively: true)
                ?? root

            guard let anim = template.animation.copy() as? SCNAnimation else { continue }
            anim.repeatCount = config.isLooping ? .infinity : 1
            anim.isRemovedOnCompletion = false
            anim.usesSceneTimeBase = false
            anim.blendInDuration = 0
            anim.blendOutDuration = 0
            anim.timeOffset = 0
            maxDuration = max(maxDuration, Double(anim.duration))

            let player = SCNAnimationPlayer(animation: anim)
            player.speed = 0
            player.blendFactor = 0
            player.stop()

            let playerKey = "mixer_\(slotIndex)_\(id)_\(template.key)"
            targetNode.addAnimationPlayer(player, forKey: playerKey)
            players.append(player)
            pairs.append((targetNode, playerKey))
        }
        SCNTransaction.commit()

        let registered = RegisteredClip(
            id: id,
            slotIndex: slotIndex,
            players: players,
            attachmentPairs: pairs,
            duration: max(maxDuration, 0.001),
            config: config
        )

        lock.lock()
        clips[id] = registered
        lock.unlock()
        return players
    }

    /// Marks a dynamically loaded clip (e.g. a dance clip) for detachment once it has finished fading out.
    func scheduleUnregister(id: String) {
        lock.lock()
        if let entry = activeEntries[id], entry.weight > 0.001 {
            pendingUnregisterIDs.insert(id)
        } else if let clip = clips.removeValue(forKey: id) {
            activeEntries.removeValue(forKey: id)
            detachPlayersLocked(clip)
        }
        lock.unlock()
    }

    private func detachPlayersLocked(_ clip: RegisteredClip) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for p in clip.players {
            p.blendFactor = 0
            p.stop()
        }
        for (node, key) in clip.attachmentPairs {
            node.removeAnimation(forKey: key)
        }
        SCNTransaction.commit()
    }

    // MARK: - Playback & Crossfade API

    /// Smoothly transitions to `id` while fading out every other active clip over the exact same
    /// `blendDuration`, guaranteeing zero bind-pose collapse and zero stale latched animations.
    ///
    /// - Parameters:
    ///   - id: Registered clip identifier.
    ///   - blendDuration: Crossfade duration in seconds (quintic smootherstep).
    ///   - rate: Playback speed multiplier (negative values play cleanly in reverse!).
    ///   - startTime: Optional explicit start time in clip seconds. If `nil`:
    ///       - locomotion clips phase-lock automatically to any active locomotion clip,
    ///       - reverse playback (`rate < 0`) starts at `clip.duration`,
    ///       - forward playback starts at `0` (or preserves phase if `preservePhaseIfActive` is true).
    ///   - preservePhaseIfActive: If the clip is already active/fading, keep its current phase instead of restarting.
    ///   - stopAtClipTime: Optional early-stop threshold (in clip seconds) for trimming extra-long clips.
    ///   - completionLeadOut: Fires `onComplete` this many wall-seconds before the end to enable overlapped crossfades.
    ///   - onComplete: Invoked on the main thread when a one-shot clip finishes (cancelled automatically if interrupted).
    @discardableResult
    func transition(
        to id: String,
        blendDuration: TimeInterval = 0.22,
        rate: Double = 1.0,
        startTime: Double? = nil,
        preservePhaseIfActive: Bool = false,
        stopAtClipTime: Double? = nil,
        completionLeadOut: TimeInterval = 0,
        onComplete: (() -> Void)? = nil
    ) -> Double {
        lock.lock()
        defer { lock.unlock() }

        guard let targetClip = clips[id] else { return 0 }
        let safeBlend = max(0, blendDuration)
        let incomingToken = nextToken
        nextToken &+= 1

        // Compute stride phase from any active gait clip before modifying activeEntries.
        var matchedGaitStart: Double? = nil
        if startTime == nil, let targetGait = targetClip.config.gait {
            if let primaryID = currentPrimaryID,
               let primaryEntry = activeEntries[primaryID],
               let sourceGait = primaryEntry.clip.config.gait,
               primaryID != id {
                let sourceCycleDur = primaryEntry.clip.duration / max(sourceGait.strideCycles, 1.0)
                let sourceCycleNorm = Self.positiveMod(primaryEntry.currentTime, sourceCycleDur) / sourceCycleDur
                let deltaFromPeak = Self.positiveMod(sourceCycleNorm - sourceGait.leftFootPeakPhase, 1.0)
                sharedGaitPhase = deltaFromPeak
                hasSharedGaitPhase = true
                let targetCycleNorm = Self.positiveMod(targetGait.leftFootPeakPhase + deltaFromPeak, 1.0)
                let targetCycleDur = targetClip.duration / max(targetGait.strideCycles, 1.0)
                matchedGaitStart = targetCycleNorm * targetCycleDur
            } else if hasSharedGaitPhase && activeEntries[id] == nil {
                let targetCycleNorm = Self.positiveMod(targetGait.leftFootPeakPhase + sharedGaitPhase, 1.0)
                let targetCycleDur = targetClip.duration / max(targetGait.strideCycles, 1.0)
                matchedGaitStart = targetCycleNorm * targetCycleDur
            }
        }

        // Fade out all other currently active clips over `safeBlend`, cancelling their completions.
        for (otherID, otherEntry) in activeEntries where otherID != id {
            let wasAlreadyFadingOut = otherEntry.fadeTargetWeight <= 0.0001
            let prevRemaining = max(0, otherEntry.fadeDuration - otherEntry.fadeElapsed)
            otherEntry.isPrimary = false
            otherEntry.onComplete = nil
            otherEntry.fadeStartWeight = otherEntry.weight
            otherEntry.fadeTargetWeight = 0.0
            otherEntry.fadeElapsed = 0
            if safeBlend <= 0.0001 {
                otherEntry.fadeDuration = 0
                otherEntry.weight = 0
            } else {
                // Never extend an already nearly-finished fade longer than the new transition.
                let remainingOld = wasAlreadyFadingOut ? prevRemaining : safeBlend
                otherEntry.fadeDuration = min(safeBlend, max(remainingOld, 0.02))
            }
        }

        let hasAnyOtherActive = activeEntries.values.contains { $0.clip.id != id && $0.weight > 0.001 }
        let resolvedStartTime: Double
        if let explicit = startTime {
            resolvedStartTime = clampClipTime(explicit, clip: targetClip)
        } else if preservePhaseIfActive, let existing = activeEntries[id] {
            resolvedStartTime = existing.currentTime
        } else if let gaitStart = matchedGaitStart {
            resolvedStartTime = clampClipTime(gaitStart, clip: targetClip)
        } else if rate < 0 {
            resolvedStartTime = max(0, targetClip.duration - 0.0005)
        } else {
            resolvedStartTime = 0
        }

        if let existing = activeEntries[id] {
            if let explicit = startTime {
                existing.currentTime = clampClipTime(explicit, clip: targetClip)
            } else if !preservePhaseIfActive && (!targetClip.config.isLooping || !existing.isPrimary) {
                existing.currentTime = resolvedStartTime
            }
            existing.rate = rate
            existing.isPrimary = true
            existing.stopAtClipTime = stopAtClipTime
            existing.completionLeadOut = max(0, completionLeadOut)
            existing.onComplete = onComplete
            existing.completionFired = false
            existing.fadeStartWeight = hasAnyOtherActive ? existing.weight : 1.0
            existing.fadeTargetWeight = 1.0
            existing.fadeElapsed = 0
            existing.fadeDuration = (hasAnyOtherActive && safeBlend > 0.0001) ? safeBlend : 0
            if existing.fadeDuration == 0 {
                existing.weight = 1.0
            }
        } else {
            let initialW = (hasAnyOtherActive && safeBlend > 0.0001) ? 0.0 : 1.0
            let entry = ActiveEntry(
                clip: targetClip,
                startTime: resolvedStartTime,
                rate: rate,
                initialWeight: initialW,
                targetWeight: 1.0,
                fadeDuration: (hasAnyOtherActive && safeBlend > 0.0001) ? safeBlend : 0,
                isPrimary: true,
                token: incomingToken
            )
            entry.stopAtClipTime = stopAtClipTime
            entry.completionLeadOut = max(0, completionLeadOut)
            entry.onComplete = onComplete
            activeEntries[id] = entry
        }

        currentPrimaryID = id
        let effectiveSpan: Double
        if let stopAt = stopAtClipTime {
            effectiveSpan = max(0.05, min(stopAt, targetClip.duration) - resolvedStartTime)
        } else if rate < 0 {
            effectiveSpan = max(0.05, resolvedStartTime)
        } else {
            effectiveSpan = max(0.05, targetClip.duration - resolvedStartTime)
        }
        return effectiveSpan / max(abs(rate), 0.01)
    }

    /// Updates playback speed of a specific active clip WITHOUT jumping its animation phase!
    func setRate(_ rate: Double, for id: String) {
        lock.lock()
        activeEntries[id]?.rate = rate
        lock.unlock()
    }

    /// Updates playback speed of the primary clip (if it matches `id`) smoothly.
    func setPrimaryRate(_ rate: Double) {
        lock.lock()
        if let pid = currentPrimaryID {
            activeEntries[pid]?.rate = rate
        }
        lock.unlock()
    }

    /// Cancels any pending one-shot completion callback for `id` (or all clips if `id == nil`).
    func cancelCompletion(for id: String? = nil) {
        lock.lock()
        if let id {
            activeEntries[id]?.onComplete = nil
        } else {
            for entry in activeEntries.values {
                entry.onComplete = nil
            }
        }
        lock.unlock()
    }

    /// Immediately stops every active clip (used when hiding pet or resetting).
    func stopAllImmediately() {
        lock.lock()
        let entries = Array(activeEntries.values)
        activeEntries.removeAll()
        currentPrimaryID = nil
        lock.unlock()

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for entry in entries {
            for p in entry.clip.players {
                p.blendFactor = 0
                p.stop()
            }
        }
        SCNTransaction.commit()
    }

    // MARK: - Queries

    var primaryClipID: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentPrimaryID
    }

    var hasActiveTransition: Bool {
        lock.lock()
        defer { lock.unlock() }
        if activeEntries.count > 1 { return true }
        if let pid = currentPrimaryID, let entry = activeEntries[pid] {
            return entry.weight < 0.999
        }
        return false
    }

    func duration(of id: String) -> Double {
        lock.lock()
        defer { lock.unlock() }
        return clips[id]?.duration ?? 0
    }

    func currentTime(of id: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return activeEntries[id]?.currentTime
    }

    /// Returns normalized progress [0, 1] of an active clip (or nil if not active).
    func normalizedProgress(of id: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = activeEntries[id] else { return nil }
        return min(max(entry.currentTime / max(entry.clip.duration, 0.001), 0), 1)
    }

    func isRegistered(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return clips[id] != nil
    }

    // MARK: - Per-Frame Update (Called Inside SceneKit's Render Loop)

    func step(deltaTime rawDT: TimeInterval) {
        let dt = min(max(rawDT, 0), 0.05)

        var completionsToFire: [() -> Void] = []
        var playersToApply: [(clip: RegisteredClip, time: Double, blendFactor: CGFloat, needsPlay: Bool)] = []
        var playersToStop: [RegisteredClip] = []
        var clipsToDetach: [RegisteredClip] = []
        var newProfile = postureProfile

        lock.lock()

        if !activeEntries.isEmpty {
            // 1. Advance time and fade weights for every active clip.
            // If both primary and fading-out clips have gait metadata, keep them stride-phase locked
            // during the crossfade so legs never scissor or drift apart.
            var primaryGaitDeltaFromPeak: Double? = nil
            if let pid = currentPrimaryID,
               let primary = activeEntries[pid],
               let gait = primary.clip.config.gait {
                primary.currentTime = advanceTime(entry: primary, dt: dt)
                let cycleDur = primary.clip.duration / max(gait.strideCycles, 1.0)
                let cycleNorm = Self.positiveMod(primary.currentTime, cycleDur) / cycleDur
                let delta = Self.positiveMod(cycleNorm - gait.leftFootPeakPhase, 1.0)
                primaryGaitDeltaFromPeak = delta
                sharedGaitPhase = delta
                hasSharedGaitPhase = true
            }

            var finishedIDs: [String] = []

            for (id, entry) in activeEntries {
                // Advance time (skip primary if already advanced above for gait lock)
                let alreadyAdvancedPrimary = (id == currentPrimaryID && primaryGaitDeltaFromPeak != nil)
                if !alreadyAdvancedPrimary {
                    if let lockedDelta = primaryGaitDeltaFromPeak,
                       let gait = entry.clip.config.gait {
                        let cycleDur = entry.clip.duration / max(gait.strideCycles, 1.0)
                        let targetNorm = Self.positiveMod(gait.leftFootPeakPhase + lockedDelta, 1.0)
                        entry.currentTime = clampClipTime(targetNorm * cycleDur, clip: entry.clip)
                    } else {
                        entry.currentTime = advanceTime(entry: entry, dt: dt)
                    }
                }

                // Check one-shot completion
                if !entry.clip.config.isLooping && !entry.completionFired {
                    let absRate = max(abs(entry.rate), 0.01)
                    let leadClipTime = entry.completionLeadOut * absRate
                    let reachedEnd: Bool
                    if entry.rate < 0 {
                        reachedEnd = entry.currentTime <= max(0, leadClipTime) + 0.0005
                    } else {
                        let targetEnd = min(entry.stopAtClipTime ?? entry.clip.duration, entry.clip.duration)
                        reachedEnd = entry.currentTime >= max(0, targetEnd - leadClipTime) - 0.0005
                    }
                    if reachedEnd {
                        entry.completionFired = true
                        if let cb = entry.onComplete {
                            entry.onComplete = nil
                            completionsToFire.append(cb)
                        }
                    }
                }

                // Advance fade weight with C2-continuous quintic smootherstep easing
                if entry.fadeDuration > 0.0001 {
                    entry.fadeElapsed += dt
                    let rawT = min(max(entry.fadeElapsed / entry.fadeDuration, 0), 1)
                    let eased = Self.smootherstep(rawT)
                    entry.weight = entry.fadeStartWeight + (entry.fadeTargetWeight - entry.fadeStartWeight) * eased
                    if rawT >= 1.0 {
                        entry.weight = entry.fadeTargetWeight
                        entry.fadeDuration = 0
                    }
                } else {
                    entry.weight = entry.fadeTargetWeight
                }

                if entry.fadeTargetWeight <= 0.0001 && entry.weight <= 0.0005 {
                    finishedIDs.append(id)
                }
            }

            // 2. Remove finished faded-out clips and queue their SceneKit players to stop.
            for id in finishedIDs {
                if let removed = activeEntries.removeValue(forKey: id) {
                    playersToStop.append(removed.clip)
                    if pendingUnregisterIDs.remove(id) != nil,
                       let clip = clips.removeValue(forKey: id) {
                        clipsToDetach.append(clip)
                    }
                }
            }

            // 3. Compute exact telescoping SceneKit blend factors across active clips sorted by slotIndex.
            let remaining = activeEntries.values
                .filter { $0.weight > 0.0001 }
                .sorted { $0.clip.slotIndex < $1.clip.slotIndex }

            let totalWeight = remaining.reduce(0.0) { $0 + $1.weight }
            if totalWeight > 0.0001 {
                var cumulative = 0.0
                var fullG = 0.0
                var antiPenG = 0.0
                var stabXZ = 0.0

                for (idx, entry) in remaining.enumerated() {
                    let normW = entry.weight / totalWeight
                    cumulative += normW
                    let blendFactor: Double = (idx == 0) ? 1.0 : min(max(normW / cumulative, 0.0), 1.0)
                    let needsPlay = !entry.playersStarted
                    entry.playersStarted = true

                    let safeTime = clampClipTime(entry.currentTime, clip: entry.clip)
                    playersToApply.append((
                        clip: entry.clip,
                        time: safeTime,
                        blendFactor: CGFloat(blendFactor),
                        needsPlay: needsPlay
                    ))

                    switch entry.clip.config.groundingMode {
                    case .full:
                        fullG += normW
                    case .antiPenetrationOnly:
                        antiPenG += normW
                    case .none:
                        break
                    }
                    if entry.clip.config.stabilizeHipsXZ {
                        stabXZ += normW
                    }
                }

                newProfile = BlendedPostureProfile(
                    fullGroundWeight: CGFloat(fullG),
                    antiPenetrationWeight: CGFloat(antiPenG),
                    hipsXZStabilizationWeight: CGFloat(stabXZ)
                )
            }
        }

        postureProfile = newProfile
        lock.unlock()

        // 4. Apply SceneKit player updates atomically with zero implicit CoreAnimation latency.
        if !playersToApply.isEmpty || !playersToStop.isEmpty || !clipsToDetach.isEmpty {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true

            for clip in playersToStop {
                for p in clip.players {
                    p.blendFactor = 0
                    p.stop()
                }
            }

            for item in playersToApply {
                let offset = CGFloat(item.time)
                let bf = item.blendFactor
                for p in item.clip.players {
                    p.animation.timeOffset = offset
                    p.speed = 0
                    p.blendFactor = bf
                    if item.needsPlay {
                        p.play()
                    }
                }
            }

            for clip in clipsToDetach {
                for (node, key) in clip.attachmentPairs {
                    node.removeAnimation(forKey: key)
                }
            }

            SCNTransaction.commit()
        }

        // 5. Deliver one-shot completion callbacks cleanly on the main queue.
        if !completionsToFire.isEmpty {
            if Thread.isMainThread {
                for cb in completionsToFire { cb() }
            } else {
                DispatchQueue.main.async {
                    for cb in completionsToFire { cb() }
                }
            }
        }
    }

    // MARK: - Math Helpers

    private func advanceTime(entry: ActiveEntry, dt: Double) -> Double {
        let dur = entry.clip.duration
        let next = entry.currentTime + dt * entry.rate
        if entry.clip.config.isLooping {
            return Self.positiveMod(next, dur)
        } else {
            let maxT = max(0.0, dur - 0.0005)
            return min(max(next, 0.0), maxT)
        }
    }

    private func clampClipTime(_ t: Double, clip: RegisteredClip) -> Double {
        if clip.config.isLooping {
            return Self.positiveMod(t, clip.duration)
        } else {
            return min(max(t, 0.0), max(0.0, clip.duration - 0.0005))
        }
    }

    private static func positiveMod(_ value: Double, _ period: Double) -> Double {
        guard period > 0.0001 else { return 0 }
        let m = value.truncatingRemainder(dividingBy: period)
        return m < 0 ? (m + period) : m
    }

    /// C2-continuous quintic smootherstep: zero first and second derivatives at endpoints.
    private static func smootherstep(_ x: Double) -> Double {
        let t = min(max(x, 0), 1)
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }
}
