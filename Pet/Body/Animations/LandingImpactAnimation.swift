import SceneKit
import AppKit
import ImageIO
import AVFoundation

final class LandingImpactAnimation {
    static let shared = LandingImpactAnimation()

    private var frames: [CGImage] = []
    private var frameDelays: [TimeInterval] = []
    private var isLoaded = false
    private weak var activeNode: SCNNode?
    /// Only used on `audioQueue`. Starting audio can block for half a second while the hardware wakes
    /// up, so it must never happen on the render loop.
    private var audioPlayer: AVAudioPlayer?
    private let audioQueue = DispatchQueue(label: "pet.audio", qos: .userInteractive)

    private init() {
        loadFrames()
        loadAudio()
    }

    /// Preloads and decodes frames from the landing impact GIF.
    func loadFrames() {
        guard !isLoaded else { return }

        let fileName = PetConfig.landingImpactAnimationFile
        var fileURL: URL?

        let nameWithoutExt = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        let subDir = "Assets.scnassets/" + (nameWithoutExt as NSString).deletingLastPathComponent
        let baseName = (nameWithoutExt as NSString).lastPathComponent

        // 1. Check inside Assets.scnassets/falling in bundle
        if let url = Bundle.main.url(forResource: baseName, withExtension: ext, subdirectory: subDir) {
            fileURL = url
        } else if let resURL = Bundle.main.resourceURL?.appendingPathComponent("Assets.scnassets/\(fileName)"),
                  FileManager.default.fileExists(atPath: resURL.path) {
            fileURL = resURL
        } else if let url = Bundle.main.url(forResource: baseName, withExtension: ext) {
            fileURL = url
        }

        guard let url = fileURL,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            print("[LandingImpactAnimation] Warning: Could not locate GIF file: \(fileName)")
            return
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            print("[LandingImpactAnimation] Warning: No frames found in GIF at \(url.path)")
            return
        }

        var decodedFrames: [CGImage] = []
        var decodedDelays: [TimeInterval] = []

        for i in 0..<count {
            guard let rawImage = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let frame = cleanCheckerboardIfNeeded(rawImage)
            decodedFrames.append(frame)

            var delay: TimeInterval = PetConfig.landingImpactFrameDuration
            if PetConfig.landingImpactFrameDuration <= 0 {
                if let properties = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
                   let gifProps = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
                    if let unclamped = gifProps[kCGImagePropertyGIFUnclampedDelayTime] as? NSNumber, unclamped.doubleValue > 0.01 {
                        delay = unclamped.doubleValue
                    } else if let clamped = gifProps[kCGImagePropertyGIFDelayTime] as? NSNumber, clamped.doubleValue > 0.01 {
                        delay = clamped.doubleValue
                    }
                }
            }
            decodedDelays.append(max(0.02, delay))
        }

        self.frames = decodedFrames
        self.frameDelays = decodedDelays
        self.isLoaded = !decodedFrames.isEmpty
        print("[LandingImpactAnimation] Loaded \(decodedFrames.count) frames from \(url.lastPathComponent)")
    }

    /// Plays the landing impact animation once behind the character, centered horizontally at the contact point.
    func play(at position: SCNVector3, in scene: SCNScene, characterScale: CGFloat, playSound: Bool = true) {
        if playSound {
            playImpactSound()
        }

        if !isLoaded {
            loadFrames()
        }
        guard !frames.isEmpty else { return }

        // Remove any existing active impact animation node
        activeNode?.removeFromParentNode()
        activeNode = nil

        let baseSize = PetConfig.landingImpactBaseSize
        let size = baseSize * characterScale
        let plane = SCNPlane(width: size, height: size)

        let material = SCNMaterial()
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.diffuse.contents = frames.first
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        plane.materials = [material]

        let node = SCNNode(geometry: plane)
        node.name = "landingImpactNode"
        node.renderingOrder = -1 // Render behind character and front geometry

        // Position:
        // - X: centered at the character's horizontal position
        // - Y: contact point + half plane height so the bottom of the plane aligns with the surface
        // - Z: placed behind the character (camera is at +400 looking toward -Z)
        let posX = position.x
        let posY = position.y + (size / 2.0) + PetConfig.landingImpactYOffset
        let posZ = position.z + PetConfig.landingImpactZOffset
        node.position = SCNVector3(posX, posY, posZ)
        node.eulerAngles = SCNVector3(0, 0, 0)

        // Build animation action sequence to play once through all frames at landingImpactSpeedMultiplier
        let speed = max(0.1, PetConfig.landingImpactSpeedMultiplier)
        var actions: [SCNAction] = []
        for (index, frame) in frames.enumerated() {
            actions.append(SCNAction.run { [weak material] _ in
                material?.diffuse.contents = frame
            })
            let baseDelay = (index < frameDelays.count) ? frameDelays[index] : PetConfig.landingImpactFrameDuration
            let scaledDelay = max(0.01, baseDelay / speed)
            actions.append(SCNAction.wait(duration: scaledDelay))
        }
        actions.append(SCNAction.removeFromParentNode())

        activeNode = node
        scene.rootNode.addChildNode(node)
        node.runAction(SCNAction.sequence(actions))
    }

    /// Starts playing the descent whoosh leading up to the impact transient.
    func startFallingAudio(fallDuration: TimeInterval) {
        guard KickSounds.isOn else { return }
        #if DEBUG
        guard !KickSounds.isSilent else { return }
        #endif
        let whooshDuration = PetConfig.landingImpactAudioStrikeOffset / max(0.1, PetConfig.landingImpactSpeedMultiplier)
        let wait = max(0, fallDuration - whooshDuration)
        audioQueue.asyncAfter(deadline: .now() + wait) {
            self.startFallingAudioNow(fallDuration: min(fallDuration, whooshDuration))
        }
    }

    private func startFallingAudioNow(fallDuration: TimeInterval) {
        if audioPlayer == nil {
            loadAudio()
        }
        guard let player = audioPlayer else { return }

        let speed = max(0.1, PetConfig.landingImpactSpeedMultiplier)
        player.enableRate = true
        player.rate = Float(speed)

        let strikeOffset = PetConfig.landingImpactAudioStrikeOffset
        let trackAdvance = fallDuration * speed
        let startOffset = max(0.0, strikeOffset - trackAdvance)
        player.volume = 1
        player.numberOfLoops = 0
        player.currentTime = startOffset
        player.prepareToPlay()
        player.rate = Float(speed)
        player.play()
    }

    /// Plays the landing sound effect via pre-warmed AVAudioPlayer.
    /// If descent whoosh is already playing, lets it flow naturally into the impact strike
    /// (re-synchronizing if significant drift occurs). If not already playing, immediately jumps
    /// to the impact strike transient so there is zero delay at character contact.
    func playImpactSound() {
        guard KickSounds.isOn else { return }
        #if DEBUG
        guard !KickSounds.isSilent else { return }
        #endif
        audioQueue.async { self.playImpactSoundNow() }
    }

    private func playImpactSoundNow() {
        if audioPlayer == nil {
            loadAudio()
        }

        guard let player = audioPlayer else { return }

        let speed = Float(max(0.1, PetConfig.landingImpactSpeedMultiplier))
        player.enableRate = true
        player.rate = speed

        let strikeOffset = PetConfig.landingImpactAudioStrikeOffset
        if player.volume == 0 {
            // Already running silently: jump to the strike and turn it up.
            player.currentTime = strikeOffset
            player.numberOfLoops = 0
            player.volume = 1
            return
        }
        if player.isPlaying {
            let diff = player.currentTime - strikeOffset
            // If audio drifted by more than 60ms behind or 100ms ahead in track time, snap to the strike offset
            if diff < -0.06 || diff > 0.10 {
                player.currentTime = strikeOffset
            }
        } else {
            player.currentTime = strikeOffset
            player.prepareToPlay()
            player.rate = speed
            player.play()
        }
    }

    /// Preloads and warms the landing sound effect in advance so playback is instant with zero stutter.
    func loadAudio() {
        guard audioPlayer == nil else { return }
        guard let url = resolveAudioURL() else {
            print("[LandingImpactAnimation] Warning: Could not locate audio file: \(PetConfig.landingImpactAudioFile)")
            return
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.enableRate = true
            player.rate = Float(max(0.1, PetConfig.landingImpactSpeedMultiplier))
            player.prepareToPlay()
            self.audioPlayer = player
            print("[LandingImpactAnimation] Preloaded audio from \(url.lastPathComponent) (rate: \(player.rate))")
        } catch {
            print("[LandingImpactAnimation] Error preloading audio: \(error)")
        }
    }

    private func resolveAudioURL() -> URL? {
        let fileName = PetConfig.landingImpactAudioFile
        let nameWithoutExt = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        let subDir = "Assets.scnassets/" + (nameWithoutExt as NSString).deletingLastPathComponent
        let baseName = (nameWithoutExt as NSString).lastPathComponent

        // Check preferred extension, then fallback to .wav / .mp3
        let candidateFiles: [(String, String, String)] = [
            (baseName, ext, subDir),
            ("landing-impact", "wav", "Assets.scnassets/falling"),
            ("landing-impact", "mp3", "Assets.scnassets/falling")
        ]

        for (base, extensionStr, sub) in candidateFiles {
            if let url = Bundle.main.url(forResource: base, withExtension: extensionStr, subdirectory: sub) {
                return url
            }
            if let resURL = Bundle.main.resourceURL?.appendingPathComponent("\(sub)/\(base).\(extensionStr)"),
               FileManager.default.fileExists(atPath: resURL.path) {
                return resURL
            }
            if let url = Bundle.main.url(forResource: base, withExtension: extensionStr) {
                return url
            }
        }

        return nil
    }

    /// Stops and removes any active landing impact animation node immediately and stops audio.
    func stop() {
        activeNode?.removeFromParentNode()
        activeNode = nil
        audioQueue.async {
            self.audioPlayer?.stop()
            self.audioPlayer?.currentTime = 0
            self.audioPlayer?.volume = 1
            self.audioPlayer?.numberOfLoops = 0
        }
    }

    /// Removes light checkerboard background if present (e.g. from editor exports without transparency).
    private func cleanCheckerboardIfNeeded(_ image: CGImage) -> CGImage {
        let w = image.width
        let h = image.height
        guard w > 0 && h > 0 else { return image }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(
            data: &raw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Check if image already has transparent pixels
        var transparentCount = 0
        let totalPixels = w * h
        for i in stride(from: 3, to: raw.count, by: 4) {
            if raw[i] < 10 {
                transparentCount += 1
            }
        }
        if Double(transparentCount) / Double(totalPixels) > 0.05 {
            return image
        }

        // Clean light checkerboard pattern (r, g, b >= 238)
        var outRaw = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let r = raw[i]
            let g = raw[i+1]
            let b = raw[i+2]
            let isCheckerboard = (r >= 238 && g >= 238 && b >= 238)
            if !isCheckerboard {
                outRaw[i] = r
                outRaw[i+1] = g
                outRaw[i+2] = b
                let avg = (Double(r) + Double(g) + Double(b)) / 3.0
                let darkness = max(0.0, 240.0 - avg)
                let alpha = min(255.0, darkness * 2.0 + 30.0)
                outRaw[i+3] = UInt8(Int(alpha))
            } else {
                outRaw[i+3] = 0
            }
        }

        guard let outCtx = CGContext(
            data: &outRaw,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let cleanedImage = outCtx.makeImage() else {
            return image
        }
        return cleanedImage
    }
}
