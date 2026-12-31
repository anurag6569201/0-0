import Foundation

/// Someone the pet can be.
///
/// Every character uses Jackie's 52-bone skeleton. Those with a `body.dat` have a body of their own (`FigureBody`), and `Cast`
/// gives the bones the lengths that go with it. The others borrow Jackie's, with their own 3D body & facial bone-structure morph (`BodySculpt`), eye colour, complexion,
/// sculpted 3D gear (`WornCostume`), and wardrobe palettes.
nonisolated struct Figure: Identifiable, Equatable, Sendable {
    enum FaceMode: Int, Sendable {
        case jackie = 0      // Original rosy blush, anime dashes, violet eyeshadow
        case sporty = 1      // Warm natural cheeks, no anime dashes or violet eyeshadow
        case cleanBoy = 2    // Clean matte skin, no blush/makeup, subtle temple fade
        case warrior = 3     // Clean matte skin + crimson cheekbone war-paint stripes
        case undead = 4      // Pale undead skin + dark sunken eye-socket & cheek hollows
    }

    let id: String
    let name: String
    /// Optional target sRGB skin colour (`0xRRGGBB`). `nil` keeps Jackie's porcelain-peach skin.
    let skinTone: UInt32?
    /// Optional target sRGB iris colour (`0xRRGGBB`). `nil` keeps Jackie's golden-amber eyes.
    let eyeColor: UInt32?
    let faceMode: FaceMode

    static let jackie = Figure(id: "jackie", name: "Jackie", skinTone: nil, eyeColor: nil, faceMode: .jackie)
    static let michelle = Figure(id: "michelle", name: "Michelle", skinTone: 0xC68E6E, eyeColor: 0x22C8D8, faceMode: .sporty)
    static let aj = Figure(id: "aj", name: "Aj", skinTone: 0x8E5A40, eyeColor: 0x7A4824, faceMode: .cleanBoy)
    static let ninja = Figure(id: "ninja", name: "Ninja", skinTone: 0xD2AC92, eyeColor: 0x6AD2FF, faceMode: .cleanBoy)
    static let kachujin = Figure(id: "kachujin", name: "Kachujin", skinTone: 0xCA9E80, eyeColor: 0xE05224, faceMode: .warrior)
    static let copzombie = Figure(id: "copzombie", name: "Cop Zombie", skinTone: 0x98B89E, eyeColor: 0xC8FF2E, faceMode: .undead)

    static let all = [jackie, michelle, aj, ninja, kachujin, copzombie]
    /// Non-Jackie figures that have dedicated morph targets (`0..<5`).
    static let morphed = [michelle, aj, ninja, kachujin, copzombie].filter { !$0.hasOwnBody }

    static let bodyFile = "body.dat"
    private static let withOwnBody: Set<String> = {
        #if DEBUG
        // To compare with the dressed-up versions of Jackie.
        if CommandLine.arguments.contains("--costumes") { return [] }
        #endif
        return Set(["michelle", "aj", "ninja", "kachujin", "copzombie"].filter { id in
            let folder = Bundle.main.resourceURL?.appendingPathComponent("\(PetConfig.assetsDirectory)/characters/\(id)")
            return [bodyFile, "diffuse.png", PetConfig.garmentMap].allSatisfy { name in
                folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) } ?? false
            }
        })
    }()
    /// How big they are next to Jackie. Steps, kicks and climbing all go by `PetConfig.characterScale`, so they follow.
    var size: CGFloat {
        guard hasOwnBody else { return 1 }
        return switch id {
        case "michelle": 1.03
        case "aj": 0.9
        case "ninja": 1.03
        case "kachujin": 0.96
        case "copzombie": 1.06
        default: 1
        }
    }

    /// True for characters that come with a body and textures of their own.
    var hasOwnBody: Bool { Self.withOwnBody.contains(id) }

    var morphIndex: Int? {
        Self.morphed.firstIndex(of: self)
    }

    var diffuseFile: String { hasOwnBody ? "diffuse.png" : PetConfig.diffuseTexture }
    /// Where the files are, inside the assets. Jackie's are at the top.
    var folder: String { hasOwnBody ? "\(PetConfig.assetsDirectory)/characters/\(id)" : PetConfig.assetsDirectory }

    func file(_ name: String) -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent(folder).appendingPathComponent(name)
    }

    var isInstalled: Bool {
        file(PetConfig.garmentMap).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
}
