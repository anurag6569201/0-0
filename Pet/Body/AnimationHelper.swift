import SceneKit

enum AnimationHelper {
    struct AnimationTemplate {
        let nodeName: String
        let key: String
        let animation: SCNAnimation
    }

    /// Parses a DAE file and extracts lightweight copied `SCNAnimation` templates without touching
    /// the live `SCNScene`. Safe to call on a background queue to avoid main-thread hitches.
    static func loadAnimationTemplates(from fileName: String) -> [AnimationTemplate] {
        guard let animationScene = loadAnimationScene(from: fileName) else {
            print("[AnimationHelper] Could not load: \(fileName)")
            return []
        }

        var templates: [AnimationTemplate] = []
        func collectRecursive(from sourceNode: SCNNode) {
            for key in sourceNode.animationKeys {
                if let player = sourceNode.animationPlayer(forKey: key),
                   let copied = player.animation.copy() as? SCNAnimation {
                    templates.append(
                        AnimationTemplate(
                            nodeName: sourceNode.name ?? "",
                            key: key,
                            animation: copied
                        )
                    )
                }
            }
            for child in sourceNode.childNodes {
                collectRecursive(from: child)
            }
        }
        collectRecursive(from: animationScene.rootNode)
        return templates
    }

    /// Loads a `.dae` animation scene from `Assets.scnassets` (handling spaces in filenames).
    nonisolated static func loadAnimationScene(from fileName: String) -> SCNScene? {
        SCNScene(named: "Assets.scnassets/\(fileName)") ?? loadSceneFromBundle(fileName)
    }

    /// Loads and attaches `SCNAnimationPlayer`s configured for `PetAnimationMixer`
    /// (`speed = 0`, `blendFactor = 0`, `repeatCount = .infinity`, zero SceneKit internal fade).
    static func loadMixerPlayers(from fileName: String, to targetRoot: SCNNode, slotKeyPrefix: String) -> [SCNAnimationPlayer] {
        guard let animationScene = loadAnimationScene(from: fileName) else {
            print("[AnimationHelper] Could not load: \(fileName)")
            return []
        }
        return attachMixerPlayers(from: animationScene, to: targetRoot, slotKeyPrefix: slotKeyPrefix)
    }

    /// Attaches mixer-configured `SCNAnimationPlayer`s from an already-loaded `SCNScene`.
    static func attachMixerPlayers(from animationScene: SCNScene, to targetRoot: SCNNode, slotKeyPrefix: String) -> [SCNAnimationPlayer] {
        var players: [SCNAnimationPlayer] = []
        func addAnimationsRecursive(from sourceNode: SCNNode) {
            for key in sourceNode.animationKeys {
                if let player = sourceNode.animationPlayer(forKey: key) {
                    let rawName = sourceNode.name ?? ""
                    let normalizedName = rawName.replacingOccurrences(of: "mixamorig1_", with: "mixamorig_")
                    let targetNode = targetRoot.childNode(withName: rawName, recursively: true)
                        ?? targetRoot.childNode(withName: normalizedName, recursively: true)
                        ?? targetRoot
                    let animCopy = (player.animation.copy() as? SCNAnimation) ?? player.animation
                    animCopy.repeatCount = .infinity
                    animCopy.isRemovedOnCompletion = false
                    animCopy.usesSceneTimeBase = false
                    animCopy.blendInDuration = 0
                    animCopy.blendOutDuration = 0
                    let newPlayer = SCNAnimationPlayer(animation: animCopy)
                    newPlayer.speed = 0.0
                    newPlayer.blendFactor = 0.0
                    newPlayer.stop()
                    targetNode.addAnimationPlayer(newPlayer, forKey: "\(slotKeyPrefix)_\(key)")
                    players.append(newPlayer)
                }
            }
            for child in sourceNode.childNodes {
                addAnimationsRecursive(from: child)
            }
        }
        addAnimationsRecursive(from: animationScene.rootNode)
        return players
    }

    static func loadAnimations(from fileName: String, to targetRoot: SCNNode, repeatCount: Float = .infinity) -> [SCNAnimationPlayer] {
        // Try named lookup first; fall back to Bundle URL (handles spaces in paths)
        guard let animationScene = loadAnimationScene(from: fileName) else {
            print("[AnimationHelper] Could not load: \(fileName)")
            return []
        }

        var players: [SCNAnimationPlayer] = []
        func addAnimationsRecursive(from sourceNode: SCNNode) {
            for key in sourceNode.animationKeys {
                if let player = sourceNode.animationPlayer(forKey: key) {
                    let rawName = sourceNode.name ?? ""
                    let normalizedName = rawName.replacingOccurrences(of: "mixamorig1_", with: "mixamorig_")
                    let targetNode = targetRoot.childNode(withName: rawName, recursively: true)
                        ?? targetRoot.childNode(withName: normalizedName, recursively: true)
                        ?? targetRoot
                    let newPlayer = SCNAnimationPlayer(animation: player.animation)
                    newPlayer.animation.repeatCount = CGFloat(repeatCount)
                    newPlayer.animation.isRemovedOnCompletion = false
                    newPlayer.stop()
                    targetNode.addAnimationPlayer(newPlayer, forKey: "\(fileName)_\(key)")
                    players.append(newPlayer)
                }
            }
            for child in sourceNode.childNodes {
                addAnimationsRecursive(from: child)
            }
        }
        addAnimationsRecursive(from: animationScene.rootNode)
        return players
    }

    /// Uniformly plays an array of animation players with speed and smooth crossfade blend-in duration
    static func play(players: [SCNAnimationPlayer], speed: CGFloat = 1.0, blendInDuration: TimeInterval = PetConfig.transitionDuration) {
        players.forEach {
            $0.animation.blendInDuration = blendInDuration
            $0.speed = speed
            $0.play()
        }
    }

    /// Uniformly stops an array of animation players with smooth blend-out duration
    static func stop(players: [SCNAnimationPlayer], blendOutDuration: TimeInterval = PetConfig.transitionDuration) {
        players.forEach {
            $0.stop(withBlendOutDuration: blendOutDuration)
        }
    }

    /// Runtime of the longest player after its speed multiplier is applied.
    /// Mixamo exports one player per animated joint, so the controller must use
    /// the longest one instead of guessing a clip duration.
    static func effectiveDuration(of players: [SCNAnimationPlayer]) -> TimeInterval {
        players.reduce(0) { duration, player in
            let speed = max(abs(Double(player.speed)), 0.01)
            return max(duration, TimeInterval(player.animation.duration) / speed)
        }
    }

    /// Stops and removes all dynamically attached animation players whose key starts with `prefix`.
    static func removeAnimations(matchingPrefix prefix: String, from targetRoot: SCNNode, blendOutDuration: TimeInterval = 0.2) {
        guard !prefix.isEmpty else { return }
        func stripRecursive(_ node: SCNNode) {
            for key in node.animationKeys where key.hasPrefix(prefix) {
                node.animationPlayer(forKey: key)?.stop(withBlendOutDuration: blendOutDuration)
                node.removeAnimation(forKey: key, blendOutDuration: blendOutDuration)
            }
            for child in node.childNodes {
                stripRecursive(child)
            }
        }
        stripRecursive(targetRoot)
    }

    /// URL-based loader for paths that contain spaces or other special characters.
    private nonisolated static func loadSceneFromBundle(_ fileName: String) -> SCNScene? {
        let pathComponents = fileName.components(separatedBy: "/")
        guard let lastComponent = pathComponents.last else { return nil }

        let dotParts = lastComponent.components(separatedBy: ".")
        let ext = dotParts.count > 1 ? dotParts.last! : ""
        let name = dotParts.dropLast().joined(separator: ".")
        let subdir = "Assets.scnassets/" + pathComponents.dropLast().joined(separator: "/")

        guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdir) else {
            return nil
        }
        return try? SCNScene(url: url, options: nil)
    }
}
